-- ============================================================================
-- ADDENDANCE — Migration 0007: Fix attendance metrics timezone math and
-- submit_attendance_event FOUND handling.
-- Bugs found by DB smoke tests (2026-12-31):
--  1. compute_attendance_metrics subtracted a timestamptz shift start from a
--     naive local timestamp, mixing session timezone (UTC) -> wrong late mins.
--  2. submit_attendance_event branched on FOUND after SELECTing metrics, so
--     an insert was misrouted to UPDATE ... WHERE id = NULL (no row created).
-- ============================================================================

CREATE OR REPLACE FUNCTION public.compute_attendance_metrics(
  p_org_id uuid, p_employee_id uuid, p_date date, p_time_in timestamptz, p_time_out timestamptz)
RETURNS TABLE (late_minutes integer, early_departure_minutes integer, working_minutes integer,
  scheduled_minutes integer, shift_start time, shift_end time, grace_period_minutes integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, extensions AS $$
DECLARE
  v_sched public.work_schedules; v_tz text;
  v_start timestamptz; v_end timestamptz;
  v_late numeric; v_early numeric; v_work numeric; v_scheduled numeric;
BEGIN
  late_minutes := 0; early_departure_minutes := 0; working_minutes := 0;
  scheduled_minutes := 0; shift_start := NULL; shift_end := NULL; grace_period_minutes := 0;
  v_sched := public.resolve_schedule(p_org_id, p_employee_id, p_date);
  IF v_sched IS NULL THEN RETURN NEXT; RETURN; END IF;
  v_tz := public.get_org_timezone(p_org_id);
  shift_start := v_sched.shift_start; shift_end := v_sched.shift_end;
  grace_period_minutes := v_sched.grace_period_minutes;
  -- timestamptz boundaries in the organization timezone; comparisons stay absolute.
  v_start := ((p_date + v_sched.shift_start)::timestamp AT TIME ZONE v_tz);
  v_end := ((p_date + v_sched.shift_end)::timestamp AT TIME ZONE v_tz);
  v_scheduled := GREATEST(0, EXTRACT(EPOCH FROM (v_end - v_start)) / 60.0);
  scheduled_minutes := round(v_scheduled)::integer;
  IF p_time_in IS NOT NULL THEN
    v_late := EXTRACT(EPOCH FROM (p_time_in - v_start)) / 60.0 - v_sched.grace_period_minutes;
    late_minutes := GREATEST(0, round(v_late))::integer;
    IF p_time_out IS NOT NULL THEN
      v_work := EXTRACT(EPOCH FROM (p_time_out - p_time_in)) / 60.0;
      working_minutes := GREATEST(0, round(v_work))::integer;
      v_early := EXTRACT(EPOCH FROM (v_end - p_time_out)) / 60.0;
      early_departure_minutes := GREATEST(0, round(v_early))::integer;
    END IF;
  END IF;
  RETURN NEXT;
END; $$;

CREATE OR REPLACE FUNCTION public.submit_attendance_event(
  p_event_id uuid, p_org_code text, p_employee_code text, p_event_type text,
  p_attendance_date date, p_time_in timestamptz DEFAULT NULL, p_time_out timestamptz DEFAULT NULL,
  p_notes text DEFAULT NULL, p_is_offline boolean DEFAULT false,
  p_device_timestamp timestamptz DEFAULT now(), p_submitted_at timestamptz DEFAULT now(),
  p_original_entry_time time DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions AS $$
DECLARE
  v_org_id uuid := public.current_org_id(); v_employee_id uuid := public.current_employee_id();
  v_org_code text; v_emp_code text; v_settings public.organization_settings;
  v_existing_event public.attendance_events; v_att public.attendance; v_metrics record;
  v_att_found boolean := false;
  v_event_attendance_id uuid; v_new_time_in timestamptz; v_new_time_out timestamptz;
BEGIN
  IF v_org_id IS NULL OR v_employee_id IS NULL THEN RAISE EXCEPTION 'Active employee authentication required'; END IF;
  IF p_event_type NOT IN ('TIME_IN','TIME_OUT','MANUAL_ENTRY') THEN RAISE EXCEPTION 'Invalid event type'; END IF;
  SELECT code INTO v_org_code FROM public.organizations WHERE id = v_org_id;
  SELECT employee_code INTO v_emp_code FROM public.employees WHERE id = v_employee_id;
  IF upper(trim(coalesce(p_org_code, ''))) <> v_org_code
     OR lower(trim(coalesce(p_employee_code, ''))) <> lower(v_emp_code) THEN
    RAISE EXCEPTION 'Organization or employee identifier mismatch';
  END IF;
  SELECT * INTO v_existing_event FROM public.attendance_events WHERE id = p_event_id;
  IF FOUND THEN
    RETURN jsonb_build_object('status', 'DUPLICATE', 'attendance_id', v_existing_event.attendance_id,
      'event_id', p_event_id, 'message', 'Event already processed');
  END IF;
  SELECT * INTO v_settings FROM public.organization_settings WHERE organization_id = v_org_id;
  IF p_event_type = 'MANUAL_ENTRY' OR p_attendance_date <> (p_device_timestamp AT TIME ZONE coalesce(v_settings.timezone, 'Asia/Karachi'))::date THEN
    IF p_attendance_date > current_date AND NOT coalesce(v_settings.allow_future_manual_entry, false) THEN
      RAISE EXCEPTION 'Future date manual entry is disabled by organization policy'; END IF;
    IF p_attendance_date < current_date - coalesce(v_settings.max_manual_entry_days_back, 30) THEN
      RAISE EXCEPTION 'Date is outside the configured % day manual-entry window', coalesce(v_settings.max_manual_entry_days_back, 30); END IF;
  END IF;
  IF p_time_out IS NOT NULL AND p_time_in IS NOT NULL AND p_time_out < p_time_in THEN
    RAISE EXCEPTION 'Time Out cannot be earlier than Time In'; END IF;
  SELECT * INTO v_att FROM public.attendance
   WHERE organization_id = v_org_id AND employee_id = v_employee_id AND attendance_date = p_attendance_date FOR UPDATE;
  v_att_found := FOUND;
  IF p_event_type = 'TIME_IN' THEN
    IF p_time_in IS NULL THEN RAISE EXCEPTION 'Time In timestamp is required'; END IF;
    IF v_att_found AND v_att.time_in IS NOT NULL AND v_att.time_in <> p_time_in THEN
      RETURN jsonb_build_object('status', 'CONFLICT', 'attendance_id', v_att.id,
        'message', 'Time In already recorded with a different timestamp; administrator resolution required'); END IF;
    IF v_att_found AND v_att.status IN ('holiday','weekly_off','leave','absent') THEN
      RETURN jsonb_build_object('status', 'CONFLICT', 'attendance_id', v_att.id,
        'message', 'Date is already marked ' || v_att.status || '; administrator resolution required'); END IF;
    v_new_time_in := p_time_in;
    v_new_time_out := CASE WHEN v_att_found THEN v_att.time_out ELSE NULL END;
  ELSIF p_event_type = 'TIME_OUT' THEN
    IF p_time_out IS NULL THEN RAISE EXCEPTION 'Time Out timestamp is required'; END IF;
    IF NOT v_att_found OR v_att.time_in IS NULL THEN RAISE EXCEPTION 'Time Out requires a recorded Time In'; END IF;
    IF v_att.time_out IS NOT NULL AND v_att.time_out <> p_time_out THEN
      RETURN jsonb_build_object('status', 'CONFLICT', 'attendance_id', v_att.id,
        'message', 'Time Out already recorded with a different timestamp; administrator resolution required'); END IF;
    v_new_time_in := v_att.time_in; v_new_time_out := p_time_out;
  ELSE
    IF p_time_in IS NULL THEN RAISE EXCEPTION 'Manual entry requires Time In'; END IF;
    IF v_att_found THEN
      RETURN jsonb_build_object('status', 'CONFLICT', 'attendance_id', v_att.id,
        'message', 'Attendance already exists for this date; manual entry cannot overwrite an existing record'); END IF;
    v_new_time_in := p_time_in; v_new_time_out := p_time_out;
  END IF;
  SELECT * INTO v_metrics FROM public.compute_attendance_metrics(v_org_id, v_employee_id, p_attendance_date, v_new_time_in, v_new_time_out);
  IF v_att_found THEN
    UPDATE public.attendance SET time_in = v_new_time_in, time_out = v_new_time_out, status = 'present',
      source = CASE WHEN p_event_type = 'MANUAL_ENTRY' THEN 'MANUAL' ELSE source END,
      notes = coalesce(p_notes, notes), late_minutes = v_metrics.late_minutes,
      early_departure_minutes = v_metrics.early_departure_minutes, working_minutes = v_metrics.working_minutes,
      is_offline_record = is_offline_record OR p_is_offline,
      device_timestamp = coalesce(device_timestamp, p_device_timestamp),
      submitted_at = coalesce(submitted_at, p_submitted_at), synced_at = now(),
      original_entry_date = coalesce(original_entry_date, p_attendance_date),
      original_entry_time = coalesce(original_entry_time, p_original_entry_time)
    WHERE id = v_att.id RETURNING id INTO v_event_attendance_id;
  ELSE
    INSERT INTO public.attendance (organization_id, employee_id, attendance_date, time_in, time_out,
      status, source, notes, late_minutes, early_departure_minutes, working_minutes, is_offline_record,
      device_timestamp, submitted_at, synced_at, original_entry_date, original_entry_time)
    VALUES (v_org_id, v_employee_id, p_attendance_date, v_new_time_in, v_new_time_out, 'present',
      CASE WHEN p_event_type = 'MANUAL_ENTRY' THEN 'MANUAL' ELSE 'AUTOMATIC' END, p_notes,
      v_metrics.late_minutes, v_metrics.early_departure_minutes, v_metrics.working_minutes,
      p_is_offline, p_device_timestamp, p_submitted_at, now(), p_attendance_date, p_original_entry_time)
    RETURNING id INTO v_event_attendance_id;
  END IF;
  INSERT INTO public.attendance_events (id, organization_id, employee_id, attendance_id, event_type,
    event_timestamp, server_timestamp, is_offline, note)
  VALUES (p_event_id, v_org_id, v_employee_id, v_event_attendance_id, p_event_type,
    p_device_timestamp, now(), p_is_offline, p_notes);
  RETURN jsonb_build_object('status', 'APPLIED', 'attendance_id', v_event_attendance_id,
    'event_id', p_event_id, 'late_minutes', v_metrics.late_minutes,
    'early_departure_minutes', v_metrics.early_departure_minutes,
    'working_minutes', v_metrics.working_minutes, 'synced_at', now());
END; $$;
