-- ============================================================================
-- 0016: Admin add/delete attendance (powers the Dashboard "Add Entry"
--       form and the All Entries table actions).
--
-- admin_add_attendance: creates (or updates, on the org+employee+date
-- unique key) one attendance row for an employee, computing metrics with
-- the same compute_attendance_metrics helper as admin_edit_attendance.
-- Clear statuses (absent/leave/holiday/weekly_off) store no times;
-- present/half_day need at least Time In or Time Out. Source = ADMIN,
-- audit-logged via attendance_events (MANUAL_ENTRY) + the audit trigger.
--
-- admin_delete_attendance: deletes one row (audit trigger records the
-- full old row with the reason). Admin-login required for both.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.admin_add_attendance(
  p_employee_id uuid,
  p_attendance_date date,
  p_time_in timestamptz DEFAULT NULL,
  p_time_out timestamptz DEFAULT NULL,
  p_status text DEFAULT 'present',
  p_notes text DEFAULT NULL,
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_emp public.employees;
  v_status text := coalesce(nullif(trim(coalesce(p_status, '')), ''), 'present');
  v_reason text := coalesce(nullif(trim(coalesce(p_reason, '')), ''),
                             nullif(trim(coalesce(p_notes, '')), ''),
                             'Administrator added attendance entry from dashboard');
  v_in timestamptz;
  v_out timestamptz;
  v_metrics record;
  v_action text;
  v_id uuid;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  IF v_status NOT IN ('present','absent','leave','holiday','weekly_off','half_day') THEN
    RAISE EXCEPTION 'Invalid attendance status: %', v_status;
  END IF;

  SELECT * INTO v_emp FROM public.employees
   WHERE id = p_employee_id AND organization_id = v_org_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found in your organization'; END IF;

  PERFORM set_config('app.audit_reason', v_reason, true);

  IF v_status IN ('absent','leave','holiday','weekly_off') THEN
    v_in := NULL;
    v_out := NULL;
  ELSE
    v_in := p_time_in;
    v_out := p_time_out;
    IF v_in IS NULL AND v_out IS NULL THEN
      RAISE EXCEPTION 'Enter Time In or Time Out (or pick Absent/Leave status)';
    END IF;
    IF v_in IS NOT NULL AND v_out IS NOT NULL AND v_out < v_in THEN
      RAISE EXCEPTION 'Time Out cannot be earlier than Time In';
    END IF;
  END IF;

  SELECT * INTO v_metrics FROM public.compute_attendance_metrics(
    v_org_id, p_employee_id, p_attendance_date, v_in, v_out);

  SELECT id INTO v_id FROM public.attendance
   WHERE organization_id = v_org_id AND employee_id = p_employee_id
     AND attendance_date = p_attendance_date;
  v_action := CASE WHEN v_id IS NULL THEN 'CREATED' ELSE 'UPDATED' END;

  INSERT INTO public.attendance (
    organization_id, employee_id, attendance_date, time_in, time_out,
    status, source, notes, late_minutes, early_departure_minutes,
    working_minutes, submitted_at, synced_at, updated_by
  ) VALUES (
    v_org_id, p_employee_id, p_attendance_date, v_in, v_out,
    v_status, 'ADMIN', nullif(trim(coalesce(p_notes, '')), ''),
    v_metrics.late_minutes, v_metrics.early_departure_minutes,
    v_metrics.working_minutes, now(), now(), auth.uid()
  )
  ON CONFLICT (organization_id, employee_id, attendance_date) DO UPDATE SET
    time_in = EXCLUDED.time_in,
    time_out = EXCLUDED.time_out,
    status = EXCLUDED.status,
    source = 'ADMIN',
    notes = EXCLUDED.notes,
    late_minutes = EXCLUDED.late_minutes,
    early_departure_minutes = EXCLUDED.early_departure_minutes,
    working_minutes = EXCLUDED.working_minutes,
    submitted_at = now(),
    synced_at = now(),
    updated_by = auth.uid(),
    updated_at = now()
  RETURNING id INTO v_id;

  INSERT INTO public.attendance_events (
    id, organization_id, employee_id, attendance_id, event_type,
    event_timestamp, server_timestamp, is_offline, note
  ) VALUES (
    extensions.uuid_generate_v4(), v_org_id, p_employee_id, v_id, 'MANUAL_ENTRY',
    now(), now(), false, v_reason
  );

  RETURN jsonb_build_object('status', v_action, 'attendance_id', v_id,
    'late_minutes', v_metrics.late_minutes,
    'early_departure_minutes', v_metrics.early_departure_minutes,
    'working_minutes', v_metrics.working_minutes);
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_delete_attendance(
  p_attendance_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_old public.attendance;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  SELECT * INTO v_old FROM public.attendance
   WHERE id = p_attendance_id AND organization_id = v_org_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Attendance record not found'; END IF;
  PERFORM set_config('app.audit_reason',
    coalesce(nullif(trim(coalesce(p_reason, '')), ''),
             'Administrator deleted attendance entry from dashboard'), true);
  DELETE FROM public.attendance WHERE id = p_attendance_id;
  RETURN true;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_add_attendance(uuid, date, timestamptz, timestamptz, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_delete_attendance(uuid, text) TO authenticated;
