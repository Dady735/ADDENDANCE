-- ============================================================================
-- ADDENDANCE — Migration 0002: Security Helper Functions, Audit Trigger,
--                              Schedule & Penalty Calculation Helpers
-- ============================================================================

-- ----------------------------------------------------------------------------
-- Authorization helpers (SECURITY DEFINER avoids recursive RLS on profiles)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles p
    JOIN public.organizations o ON o.id = p.organization_id
    WHERE p.id = auth.uid()
      AND p.role = 'admin'
      AND p.is_active
      AND o.is_active
  );
$$;

CREATE OR REPLACE FUNCTION public.is_employee()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.profiles p
    JOIN public.organizations o ON o.id = p.organization_id
    WHERE p.id = auth.uid()
      AND p.role = 'employee'
      AND p.is_active
      AND o.is_active
  );
$$;

CREATE OR REPLACE FUNCTION public.current_org_id()
RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
  SELECT p.organization_id FROM public.profiles p
  WHERE p.id = auth.uid() AND p.is_active LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.current_employee_id()
RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
  SELECT e.id FROM public.employees e
  JOIN public.profiles p ON p.id = e.profile_id
  WHERE p.id = auth.uid() AND p.is_active AND e.employment_status = 'active'
  LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.current_employee_code()
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
  SELECT e.employee_code FROM public.employees e
  JOIN public.profiles p ON p.id = e.profile_id
  WHERE p.id = auth.uid() AND p.is_active AND e.employment_status = 'active'
  LIMIT 1;
$$;

-- Deterministic, non-secret auth identifier mapping for Employee ID login.
-- Knowing this address alone never grants access: Supabase Auth still verifies
-- the password, and RLS binds the resulting auth.uid() to one employee.
CREATE OR REPLACE FUNCTION public.employee_auth_email(p_org_code text, p_employee_code text)
RETURNS text
LANGUAGE sql IMMUTABLE
AS $$
  SELECT lower(regexp_replace(trim(p_org_code), '[^A-Za-z0-9_-]', '', 'g'))
      || '.' || lower(regexp_replace(trim(p_employee_code), '[^A-Za-z0-9_-]', '', 'g'))
      || '@attendance.local';
$$;

REVOKE ALL ON FUNCTION public.is_admin(), public.is_employee(),
  public.current_org_id(), public.current_employee_id(),
  public.current_employee_code() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_admin(), public.is_employee(),
  public.current_org_id(), public.current_employee_id(),
  public.current_employee_code() TO authenticated, anon;
GRANT EXECUTE ON FUNCTION public.employee_auth_email(text, text) TO authenticated, anon;

-- ----------------------------------------------------------------------------
-- Append-only audit trigger for all sensitive tables
-- Reason is passed by the caller: SET LOCAL app.audit_reason = '...'
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.audit_row_change()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid;
  v_previous jsonb;
  v_new jsonb;
  v_reason text;
  v_modified_by uuid;
BEGIN
  v_org_id := COALESCE(NEW.organization_id, OLD.organization_id);
  v_reason := NULLIF(current_setting('app.audit_reason', true), '');
  v_modified_by := auth.uid();

  IF TG_OP = 'INSERT' THEN
    v_previous := NULL;
    v_new := to_jsonb(NEW);
  ELSIF TG_OP = 'DELETE' THEN
    v_previous := to_jsonb(OLD);
    v_new := NULL;
  ELSE
    v_previous := to_jsonb(OLD);
    v_new := to_jsonb(NEW);
  END IF;

  INSERT INTO public.audit_logs (
    organization_id, table_name, record_id, action,
    previous_value, new_value, modified_by, reason
  ) VALUES (
    v_org_id, TG_TABLE_NAME, COALESCE(NEW.id, OLD.id), TG_OP,
    v_previous, v_new, v_modified_by, v_reason
  );
  RETURN COALESCE(NEW, OLD);
END;
$$;

DO $$
DECLARE
  t text;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'employees','work_schedules','attendance','attendance_events',
    'salary_settings','salary_deductions','holidays','leaves',
    'salary_records','organization_settings'
  ] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS trg_%I_audit ON public.%I', t, t);
    EXECUTE format('CREATE TRIGGER trg_%I_audit AFTER INSERT OR UPDATE OR DELETE ON public.%I
                    FOR EACH ROW EXECUTE FUNCTION public.audit_row_change()', t, t);
  END LOOP;
END;
$$;

-- ----------------------------------------------------------------------------
-- Effective-dated schedule / salary settings resolution
-- Historical attendance ALWAYS uses the schedule in effect on that date.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.resolve_schedule(
  p_org_id uuid, p_employee_id uuid, p_date date
)
RETURNS public.work_schedules
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
  SELECT * FROM public.work_schedules s
  WHERE s.organization_id = p_org_id
    AND s.effective_from <= p_date
    AND (s.effective_to IS NULL OR s.effective_to >= p_date)
    AND (s.employee_id = p_employee_id OR s.employee_id IS NULL)
  ORDER BY (s.employee_id IS NULL) ASC, s.effective_from DESC
  LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.resolve_salary_settings(
  p_org_id uuid, p_employee_id uuid, p_date date
)
RETURNS public.salary_settings
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
  SELECT * FROM public.salary_settings s
  WHERE s.organization_id = p_org_id
    AND s.effective_from <= p_date
    AND (s.employee_id = p_employee_id OR s.employee_id IS NULL)
  ORDER BY (s.employee_id IS NULL) ASC, s.effective_from DESC
  LIMIT 1;
$$;

-- ----------------------------------------------------------------------------
-- Attendance metrics computed in the organization's configured timezone
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_org_timezone(p_org_id uuid)
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
  SELECT COALESCE(
    (SELECT timezone FROM public.organization_settings WHERE organization_id = p_org_id),
    'Asia/Karachi'
  );
$$;

CREATE OR REPLACE FUNCTION public.compute_attendance_metrics(
  p_org_id uuid,
  p_employee_id uuid,
  p_date date,
  p_time_in timestamptz,
  p_time_out timestamptz
)
RETURNS TABLE (
  late_minutes integer,
  early_departure_minutes integer,
  working_minutes integer,
  scheduled_minutes integer,
  shift_start time,
  shift_end time,
  grace_period_minutes integer
)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_sched public.work_schedules;
  v_tz text;
  v_local_in timestamp;
  v_local_out timestamp;
  v_start timestamp;
  v_end timestamp;
  v_late numeric;
  v_early numeric;
  v_work numeric;
  v_scheduled numeric;
BEGIN
  late_minutes := 0;
  early_departure_minutes := 0;
  working_minutes := 0;
  scheduled_minutes := 0;
  shift_start := NULL;
  shift_end := NULL;
  grace_period_minutes := 0;

  v_sched := public.resolve_schedule(p_org_id, p_employee_id, p_date);
  IF v_sched IS NULL THEN
    RETURN NEXT;
    RETURN;
  END IF;

  v_tz := public.get_org_timezone(p_org_id);
  shift_start := v_sched.shift_start;
  shift_end := v_sched.shift_end;
  grace_period_minutes := v_sched.grace_period_minutes;

  v_start := (p_date + v_sched.shift_start) AT TIME ZONE v_tz;
  v_end := (p_date + v_sched.shift_end) AT TIME ZONE v_tz;
  v_scheduled := GREATEST(0, EXTRACT(EPOCH FROM (v_end - v_start)) / 60.0);
  scheduled_minutes := round(v_scheduled)::integer;

  IF p_time_in IS NOT NULL THEN
    v_local_in := p_time_in AT TIME ZONE v_tz;
    v_late := EXTRACT(EPOCH FROM (v_local_in - v_start)) / 60.0 - v_sched.grace_period_minutes;
    late_minutes := GREATEST(0, round(v_late))::integer;
    IF p_time_out IS NOT NULL THEN
      v_local_out := p_time_out AT TIME ZONE v_tz;
      v_work := EXTRACT(EPOCH FROM (v_local_out - v_local_in)) / 60.0;
      working_minutes := GREATEST(0, round(v_work))::integer;
      v_early := EXTRACT(EPOCH FROM (v_end - v_local_out)) / 60.0;
      early_departure_minutes := GREATEST(0, round(v_early))::integer;
    END IF;
  END IF;
  RETURN NEXT;
END;
$$;

-- ----------------------------------------------------------------------------
-- Centralized deduction formula
-- units = late or early minutes. Deductions apply only when units > 0
-- (which already excludes time inside the configured grace period).
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.compute_penalty(
  p_policy text, p_amount numeric, p_units numeric
)
RETURNS numeric
LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE
    WHEN p_units IS NULL OR p_units <= 0 OR p_amount IS NULL OR p_amount < 0 THEN 0
    WHEN p_policy = 'NONE' THEN 0
    WHEN p_policy = 'FIXED' THEN p_amount
    WHEN p_policy = 'PER_MINUTE' THEN p_units * p_amount
    WHEN p_policy = 'DOUBLE_PER_MINUTE' THEN p_units * p_amount * 2
    WHEN p_policy = 'PER_HOUR' THEN (p_units / 60.0) * p_amount
    ELSE 0
  END;
$$;

CREATE OR REPLACE FUNCTION public.penalty_formula_text(
  p_policy text, p_amount numeric, p_units numeric
)
RETURNS text
LANGUAGE sql IMMUTABLE
AS $$
  SELECT CASE
    WHEN p_policy = 'NONE' THEN 'No deduction'
    WHEN p_policy = 'FIXED' THEN format('Fixed %s (1 occurrence)', p_amount)
    WHEN p_policy = 'PER_MINUTE' THEN format('%s min × %s = %s', p_units, p_amount, p_units * p_amount)
    WHEN p_policy = 'DOUBLE_PER_MINUTE' THEN format('%s min × %s × 2 = %s', p_units, p_amount, p_units * p_amount * 2)
    WHEN p_policy = 'PER_HOUR' THEN format('(%s / 60) hr × %s = %s', p_units, p_amount, (p_units / 60.0) * p_amount)
    ELSE ''
  END;
$$;

REVOKE ALL ON FUNCTION public.audit_row_change(), public.touch_updated_at() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolve_schedule(uuid, uuid, date),
  public.resolve_salary_settings(uuid, uuid, date),
  public.get_org_timezone(uuid),
  public.compute_attendance_metrics(uuid, uuid, date, timestamptz, timestamptz),
  public.compute_penalty(text, numeric, numeric),
  public.penalty_formula_text(text, numeric, numeric),
  public.current_org_id(), public.current_employee_id() TO authenticated;
