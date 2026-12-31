-- ============================================================================
-- ADDENDANCE — Migration 0010: Independent Time In / Time Out for manual
-- entries, employee self-edit of own manual entries, editable holidays,
-- and per-field clearing in admin_edit_attendance.
--
-- 1. compute_attendance_metrics: early-departure minutes are now computable
--    from Time Out alone (previously nested inside the Time In branch).
-- 2. submit_attendance_event (MANUAL_ENTRY): Time In and Time Out are each
--    optional; at least one of them must be supplied. An employee who only
--    remembers/knows their Time Out (or only Time In) can save it directly.
-- 3. employee_edit_own_manual_attendance / employee_delete_own_manual_attendance:
--    an employee may correct or remove their OWN source='MANUAL' records.
--    Automatic clock records stay admin-only (payroll integrity); every
--    change is captured by the audit trigger + an EMPLOYEE_EDIT event row.
-- 4. admin_edit_attendance gains p_clear_time_in / p_clear_time_out flags so
--    the admin dialog can clear Time In and Time Out independently (a NULL
--    time parameter still means "keep the existing value").
-- 5. admin_update_holiday / admin_delete_holiday: holidays become editable
--    and removable, including cleanup of the attendance rows they created
--    (rows still covered by another holiday are kept).
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Metrics: early departure from Time Out alone
-- ----------------------------------------------------------------------------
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
    END IF;
  END IF;
  -- Early departure depends only on Time Out, so it is computed even when
  -- only Time Out was entered (no Time In).
  IF p_time_out IS NOT NULL THEN
    v_early := EXTRACT(EPOCH FROM (v_end - p_time_out)) / 60.0;
    early_departure_minutes := GREATEST(0, round(v_early))::integer;
  END IF;
  RETURN NEXT;
END; $$;

-- ----------------------------------------------------------------------------
-- 2. submit_attendance_event: manual entry needs Time In OR Time Out
--    (identical to migration 0007 except the MANUAL_ENTRY guard)
-- ----------------------------------------------------------------------------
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
    -- MANUAL_ENTRY: Time In and Time Out are independent — either one alone,
    -- or both together, may be entered. At least one is required.
    IF p_time_in IS NULL AND p_time_out IS NULL THEN
      RAISE EXCEPTION 'Manual entry requires Time In or Time Out'; END IF;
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

-- ----------------------------------------------------------------------------
-- 3. Allow EMPLOYEE_EDIT rows in the immutable event log
-- ----------------------------------------------------------------------------
ALTER TABLE public.attendance_events
  DROP CONSTRAINT attendance_events_event_type_check;
ALTER TABLE public.attendance_events
  ADD CONSTRAINT attendance_events_event_type_check
  CHECK (event_type IN ('TIME_IN','TIME_OUT','MANUAL_ENTRY','ADMIN_EDIT','EMPLOYEE_EDIT'));

-- ----------------------------------------------------------------------------
-- 4. Employee self-edit / self-delete of OWN manual entries only
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.employee_edit_own_manual_attendance(
  p_attendance_id uuid,
  p_time_in timestamptz DEFAULT NULL,
  p_time_out timestamptz DEFAULT NULL,
  p_notes text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_emp_id uuid := public.current_employee_id();
  v_old public.attendance;
  v_metrics record;
BEGIN
  IF v_org_id IS NULL OR v_emp_id IS NULL THEN
    RAISE EXCEPTION 'Active employee authentication required';
  END IF;
  IF p_time_in IS NULL AND p_time_out IS NULL THEN
    RAISE EXCEPTION 'Enter Time In or Time Out (at least one is required)';
  END IF;
  IF p_time_in IS NOT NULL AND p_time_out IS NOT NULL AND p_time_out <= p_time_in THEN
    RAISE EXCEPTION 'Time Out must be after Time In';
  END IF;

  SELECT * INTO v_old FROM public.attendance
   WHERE id = p_attendance_id AND organization_id = v_org_id AND employee_id = v_emp_id
   FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Record not found'; END IF;
  IF v_old.source <> 'MANUAL' THEN
    RAISE EXCEPTION 'Only your own manual entries can be edited here. Automatic clock records can only be changed by your administrator.';
  END IF;

  PERFORM set_config('app.audit_reason', 'Employee edited own manual entry', true);

  SELECT * INTO v_metrics FROM public.compute_attendance_metrics(
    v_org_id, v_emp_id, v_old.attendance_date, p_time_in, p_time_out);

  UPDATE public.attendance SET
    time_in = p_time_in,
    time_out = p_time_out,
    notes = NULLIF(trim(p_notes), ''),
    late_minutes = v_metrics.late_minutes,
    early_departure_minutes = v_metrics.early_departure_minutes,
    working_minutes = v_metrics.working_minutes,
    updated_by = auth.uid(),
    synced_at = now()
  WHERE id = p_attendance_id;

  INSERT INTO public.attendance_events (
    id, organization_id, employee_id, attendance_id, event_type,
    event_timestamp, server_timestamp, is_offline, note
  ) VALUES (
    extensions.uuid_generate_v4(), v_org_id, v_emp_id, p_attendance_id,
    'EMPLOYEE_EDIT', now(), now(), false, 'Employee edited own manual entry'
  );

  RETURN jsonb_build_object('status', 'UPDATED', 'attendance_id', p_attendance_id,
    'late_minutes', v_metrics.late_minutes,
    'early_departure_minutes', v_metrics.early_departure_minutes,
    'working_minutes', v_metrics.working_minutes);
END;
$$;

CREATE OR REPLACE FUNCTION public.employee_delete_own_manual_attendance(
  p_attendance_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_emp_id uuid := public.current_employee_id();
  v_old public.attendance;
BEGIN
  IF v_org_id IS NULL OR v_emp_id IS NULL THEN
    RAISE EXCEPTION 'Active employee authentication required';
  END IF;

  SELECT * INTO v_old FROM public.attendance
   WHERE id = p_attendance_id AND organization_id = v_org_id AND employee_id = v_emp_id
   FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Record not found'; END IF;
  IF v_old.source <> 'MANUAL' THEN
    RAISE EXCEPTION 'Only your own manual entries can be removed here. Automatic clock records can only be removed by your administrator.';
  END IF;

  PERFORM set_config('app.audit_reason', 'Employee deleted own manual entry', true);
  DELETE FROM public.attendance WHERE id = p_attendance_id;

  RETURN jsonb_build_object('status', 'DELETED', 'attendance_id', p_attendance_id);
END;
$$;

-- ----------------------------------------------------------------------------
-- 5. admin_edit_attendance: independent Time In / Time Out clearing
--    (replaces the migration-0004 signature; NULL time still = keep value)
-- ----------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.admin_edit_attendance(uuid, date, timestamptz, timestamptz, text, text, text, text);

CREATE OR REPLACE FUNCTION public.admin_edit_attendance(
  p_attendance_id uuid,
  p_attendance_date date DEFAULT NULL,
  p_time_in timestamptz DEFAULT NULL,
  p_time_out timestamptz DEFAULT NULL,
  p_status text DEFAULT NULL,
  p_source text DEFAULT NULL,
  p_notes text DEFAULT NULL,
  p_reason text DEFAULT NULL,
  p_clear_time_in boolean DEFAULT false,
  p_clear_time_out boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_old public.attendance;
  v_date date;
  v_in timestamptz;
  v_out timestamptz;
  v_metrics record;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  IF coalesce(trim(p_reason), '') = '' THEN RAISE EXCEPTION 'A modification reason is required'; END IF;
  SELECT * INTO v_old FROM public.attendance
   WHERE id = p_attendance_id AND organization_id = v_org_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Attendance record not found'; END IF;
  PERFORM set_config('app.audit_reason', p_reason, true);

  v_date := coalesce(p_attendance_date, v_old.attendance_date);
  v_in := CASE
    WHEN p_clear_time_in THEN NULL
    WHEN p_time_in IS NOT NULL THEN p_time_in
    WHEN p_status IN ('absent','leave','holiday','weekly_off') THEN NULL
    ELSE v_old.time_in END;
  v_out := CASE
    WHEN p_clear_time_out THEN NULL
    WHEN p_time_out IS NOT NULL THEN p_time_out
    WHEN p_status IN ('absent','leave','holiday','weekly_off') THEN NULL
    ELSE v_old.time_out END;
  IF v_out IS NOT NULL AND v_in IS NOT NULL AND v_out < v_in THEN
    RAISE EXCEPTION 'Time Out cannot be earlier than Time In';
  END IF;

  SELECT * INTO v_metrics FROM public.compute_attendance_metrics(v_org_id, v_old.employee_id, v_date, v_in, v_out);

  UPDATE public.attendance SET
    attendance_date = v_date,
    time_in = v_in,
    time_out = v_out,
    status = coalesce(p_status, status),
    source = coalesce(p_source, CASE WHEN p_status IN ('absent','leave','holiday','weekly_off') THEN 'ADMIN' ELSE source END),
    notes = coalesce(p_notes, notes),
    late_minutes = v_metrics.late_minutes,
    early_departure_minutes = v_metrics.early_departure_minutes,
    working_minutes = v_metrics.working_minutes,
    updated_by = auth.uid()
  WHERE id = p_attendance_id;

  INSERT INTO public.attendance_events (
    id, organization_id, employee_id, attendance_id, event_type,
    event_timestamp, server_timestamp, is_offline, note
  ) VALUES (
    extensions.uuid_generate_v4(), v_org_id, v_old.employee_id, p_attendance_id,
    'ADMIN_EDIT', now(), now(), false, p_reason
  );

  RETURN jsonb_build_object('status', 'UPDATED', 'attendance_id', p_attendance_id,
                            'late_minutes', v_metrics.late_minutes,
                            'early_departure_minutes', v_metrics.early_departure_minutes,
                            'working_minutes', v_metrics.working_minutes);
END;
$$;

-- ----------------------------------------------------------------------------
-- 6. Editable holidays: update + delete (with attendance-row cleanup)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_delete_holiday(p_holiday_id uuid)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_h public.holidays;
  v_removed integer := 0;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  SELECT * INTO v_h FROM public.holidays
   WHERE id = p_holiday_id AND organization_id = v_org_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Holiday not found'; END IF;

  PERFORM set_config('app.audit_reason', 'Admin deleted holiday ' || v_h.name, true);

  -- Remove attendance rows this holiday created, unless another holiday
  -- still covers the same employee + date.
  DELETE FROM public.attendance a
   WHERE a.organization_id = v_org_id
     AND a.attendance_date = v_h.holiday_date
     AND a.status = 'holiday'
     AND (v_h.employee_id IS NULL OR a.employee_id = v_h.employee_id)
     AND NOT EXISTS (
       SELECT 1 FROM public.holidays h2
        WHERE h2.organization_id = v_org_id
          AND h2.id <> v_h.id
          AND h2.holiday_date = v_h.holiday_date
          AND (h2.employee_id IS NULL OR h2.employee_id = a.employee_id));
  GET DIAGNOSTICS v_removed = ROW_COUNT;

  DELETE FROM public.holidays WHERE id = p_holiday_id;

  RETURN jsonb_build_object('status', 'DELETED', 'holiday_id', p_holiday_id,
                            'attendance_rows_removed', v_removed);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_update_holiday(
  p_holiday_id uuid,
  p_holiday_date date,
  p_name text,
  p_employee_id uuid DEFAULT NULL,
  p_is_paid boolean DEFAULT true
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_h public.holidays;
  v_emp record;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  IF coalesce(trim(p_name), '') = '' THEN RAISE EXCEPTION 'Holiday name is required'; END IF;
  SELECT * INTO v_h FROM public.holidays
   WHERE id = p_holiday_id AND organization_id = v_org_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Holiday not found'; END IF;
  IF p_employee_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.employees
     WHERE id = p_employee_id AND organization_id = v_org_id) THEN
    RAISE EXCEPTION 'Employee not found in this organization';
  END IF;

  PERFORM set_config('app.audit_reason', 'Admin edited holiday ' || v_h.name, true);

  -- Clean up attendance rows created under the OLD date/scope first.
  DELETE FROM public.attendance a
   WHERE a.organization_id = v_org_id
     AND a.attendance_date = v_h.holiday_date
     AND a.status = 'holiday'
     AND (v_h.employee_id IS NULL OR a.employee_id = v_h.employee_id)
     AND NOT EXISTS (
       SELECT 1 FROM public.holidays h2
        WHERE h2.organization_id = v_org_id
          AND h2.id <> v_h.id
          AND h2.holiday_date = v_h.holiday_date
          AND (h2.employee_id IS NULL OR h2.employee_id = a.employee_id));

  UPDATE public.holidays SET
    holiday_date = p_holiday_date,
    name = p_name,
    employee_id = p_employee_id,
    is_paid = p_is_paid,
    holiday_type = CASE WHEN p_employee_id IS NULL THEN 'ONE_TIME' ELSE 'EMPLOYEE_SPECIFIC' END
  WHERE id = p_holiday_id;

  -- Recreate attendance rows under the NEW date/scope (mirrors admin_mark_holiday).
  FOR v_emp IN SELECT id FROM public.employees
                WHERE organization_id = v_org_id
                  AND (p_employee_id IS NULL OR id = p_employee_id)
                  AND employment_status = 'active' LOOP
    INSERT INTO public.attendance (
      organization_id, employee_id, attendance_date, status, source, notes, updated_by
    ) VALUES (v_org_id, v_emp.id, p_holiday_date, 'holiday', 'ADMIN', p_name, auth.uid())
    ON CONFLICT (organization_id, employee_id, attendance_date)
    DO UPDATE SET status = 'holiday', time_in = NULL, time_out = NULL,
                  late_minutes = 0, early_departure_minutes = 0, working_minutes = 0,
                  source = 'ADMIN', notes = EXCLUDED.notes, updated_by = auth.uid();
  END LOOP;

  RETURN p_holiday_id;
END;
$$;

-- ----------------------------------------------------------------------------
-- 7. Grants
-- ----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  public.employee_edit_own_manual_attendance(uuid, timestamptz, timestamptz, text),
  public.employee_delete_own_manual_attendance(uuid),
  public.admin_delete_holiday(uuid),
  public.admin_update_holiday(uuid, date, text, uuid, boolean),
  public.admin_edit_attendance(uuid, date, timestamptz, timestamptz, text, text, text, text, boolean, boolean)
FROM PUBLIC;

GRANT EXECUTE ON FUNCTION
  public.employee_edit_own_manual_attendance(uuid, timestamptz, timestamptz, text),
  public.employee_delete_own_manual_attendance(uuid),
  public.admin_delete_holiday(uuid),
  public.admin_update_holiday(uuid, date, text, uuid, boolean),
  public.admin_edit_attendance(uuid, date, timestamptz, timestamptz, text, text, text, text, boolean, boolean)
TO authenticated;
