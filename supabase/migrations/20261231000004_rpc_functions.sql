-- ============================================================================
-- ADDENDANCE — Migration 0004: SECURITY DEFINER RPCs
-- All privileged operations (user creation, password reset, attendance sync,
-- historical edits, payroll calculation) are centralized and audited here.
-- Service-role key is NEVER needed in either Flutter application.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. Bootstrap the first (single-tenant) organization and administrator
--    Callable once from the Admin APK before any organization exists.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.bootstrap_admin(
  p_org_name text,
  p_org_code text,
  p_admin_email text,
  p_admin_password text,
  p_admin_name text
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid;
  v_admin_id uuid;
  v_code text := upper(regexp_replace(trim(p_org_code), '[^A-Za-z0-9-]', '', 'g'));
BEGIN
  IF EXISTS (SELECT 1 FROM public.organizations) THEN
    RAISE EXCEPTION 'Bootstrap already completed for this Supabase project';
  END IF;
  IF length(coalesce(p_admin_password, '')) < 8 THEN
    RAISE EXCEPTION 'Admin password must be at least 8 characters';
  END IF;
  IF v_code !~ '^[A-Z0-9][A-Z0-9-]{2,23}$' THEN
    RAISE EXCEPTION 'Organization code must be 3-24 uppercase letters, digits or hyphens';
  END IF;
  IF coalesce(p_admin_email, '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN
    RAISE EXCEPTION 'A valid admin email is required';
  END IF;

  SELECT id INTO v_admin_id FROM auth.users WHERE lower(email) = lower(trim(p_admin_email)) LIMIT 1;

  IF v_admin_id IS NULL THEN
    v_admin_id := extensions.uuid_generate_v4();
    INSERT INTO auth.users (
      instance_id, id, aud, role, email, encrypted_password,
      email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
      created_at, updated_at
    ) VALUES (
      '00000000-0000-0000-0000-000000000000', v_admin_id, 'authenticated', 'authenticated',
      lower(trim(p_admin_email)), extensions.crypt(p_admin_password, extensions.gen_salt('bf', 10)),
      now(), '{"provider":"email","providers":["email"]}'::jsonb,
      jsonb_build_object('full_name', p_admin_name), now(), now()
    );
  ELSE
    UPDATE auth.users
       SET encrypted_password = extensions.crypt(p_admin_password, extensions.gen_salt('bf', 10)),
           updated_at = now()
     WHERE id = v_admin_id;
  END IF;

  INSERT INTO public.organizations (code, name)
  VALUES (v_code, trim(p_org_name))
  RETURNING id INTO v_org_id;

  INSERT INTO public.organization_settings (organization_id) VALUES (v_org_id);

  INSERT INTO public.profiles (id, organization_id, role, display_name, email)
  VALUES (v_admin_id, v_org_id, 'admin', coalesce(nullif(trim(p_admin_name), ''), 'Administrator'), lower(trim(p_admin_email)));

  INSERT INTO public.audit_logs (organization_id, table_name, record_id, action, new_value, reason)
  VALUES (v_org_id, 'organizations', v_org_id, 'RPC', jsonb_build_object('code', v_code, 'name', p_org_name),
          'Initial organization bootstrap');

  RETURN jsonb_build_object('organization_id', v_org_id, 'organization_code', v_code, 'admin_user_id', v_admin_id);
END;
$$;

-- ----------------------------------------------------------------------------
-- 2. Resolve Employee ID + Organization Code -> deterministic auth email
--    No admin credentials, no salary data, no cross-org pairing possible.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.employee_login_identifier(
  p_org_code text, p_employee_code text
)
RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org public.organizations;
  v_emp public.employees;
BEGIN
  SELECT * INTO v_org FROM public.organizations
   WHERE code = upper(trim(p_org_code)) AND is_active LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invalid organization code';
  END IF;
  SELECT * INTO v_emp FROM public.employees
   WHERE organization_id = v_org.id AND lower(employee_code) = lower(trim(p_employee_code))
     AND employment_status = 'active' LIMIT 1;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invalid or inactive Employee ID for this organization';
  END IF;
  RETURN public.employee_auth_email(v_org.code, v_emp.employee_code);
END;
$$;

-- ----------------------------------------------------------------------------
-- 3. Admin creates an employee + Supabase Auth login + schedule + salary policy
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_create_employee(
  p_employee_code text,
  p_full_name text,
  p_phone_number text DEFAULT NULL,
  p_joining_date date DEFAULT current_date,
  p_password text DEFAULT NULL,
  p_salary_type text DEFAULT 'monthly',
  p_monthly_salary numeric DEFAULT 0,
  p_daily_salary numeric DEFAULT 0,
  p_hourly_salary numeric DEFAULT 0,
  p_working_days_per_month numeric DEFAULT 26,
  p_shift_start time DEFAULT '09:00'::time,
  p_shift_end time DEFAULT '18:00'::time,
  p_grace_period_minutes integer DEFAULT 15,
  p_weekly_off integer[] DEFAULT ARRAY[0],
  p_late_policy text DEFAULT 'NONE',
  p_late_penalty_amount numeric DEFAULT 0,
  p_early_departure_policy text DEFAULT 'NONE',
  p_early_departure_penalty_amount numeric DEFAULT 0,
  p_paid_holiday boolean DEFAULT true,
  p_paid_leave boolean DEFAULT true,
  p_overtime_enabled boolean DEFAULT false,
  p_overtime_multiplier numeric DEFAULT 1.0,
  p_effective_from date DEFAULT current_date
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_org_code text;
  v_profile_id uuid;
  v_employee_id uuid;
  v_auth_email text;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Administrator access required';
  END IF;
  IF length(coalesce(p_password, '')) < 6 THEN
    RAISE EXCEPTION 'Employee password must be at least 6 characters';
  END IF;
  IF length(trim(coalesce(p_employee_code, ''))) < 2 THEN
    RAISE EXCEPTION 'Employee ID must be at least 2 characters';
  END IF;
  IF length(trim(coalesce(p_full_name, ''))) < 2 THEN
    RAISE EXCEPTION 'Full name is required';
  END IF;

  SELECT code INTO v_org_code FROM public.organizations WHERE id = v_org_id;
  v_auth_email := public.employee_auth_email(v_org_code, p_employee_code);

  IF EXISTS (SELECT 1 FROM public.employees WHERE organization_id = v_org_id
              AND lower(employee_code) = lower(trim(p_employee_code))) THEN
    RAISE EXCEPTION 'Employee ID already exists in this organization';
  END IF;
  IF EXISTS (SELECT 1 FROM auth.users WHERE lower(email) = v_auth_email) THEN
    RAISE EXCEPTION 'Login email % already exists', v_auth_email;
  END IF;

  v_profile_id := extensions.uuid_generate_v4();
  INSERT INTO auth.users (
    instance_id, id, aud, role, email, encrypted_password,
    email_confirmed_at, raw_app_meta_data, raw_user_meta_data,
    created_at, updated_at
  ) VALUES (
    '00000000-0000-0000-0000-000000000000', v_profile_id, 'authenticated', 'authenticated',
    v_auth_email, extensions.crypt(p_password, extensions.gen_salt('bf', 10)),
    now(), '{"provider":"email","providers":["email"]}'::jsonb,
    jsonb_build_object('employee_code', p_employee_code, 'organization_code', v_org_code),
    now(), now()
  );

  INSERT INTO public.profiles (id, organization_id, role, display_name, email)
  VALUES (v_profile_id, v_org_id, 'employee', trim(p_full_name), v_auth_email);

  INSERT INTO public.employees (
    organization_id, profile_id, employee_code, full_name, phone_number,
    joining_date, employment_status, salary_type, monthly_salary, daily_salary,
    hourly_salary, working_days_per_month
  ) VALUES (
    v_org_id, v_profile_id, trim(p_employee_code), trim(p_full_name), p_phone_number,
    coalesce(p_joining_date, current_date), 'active', p_salary_type, coalesce(p_monthly_salary, 0),
    coalesce(p_daily_salary, 0), coalesce(p_hourly_salary, 0), coalesce(p_working_days_per_month, 26)
  ) RETURNING id INTO v_employee_id;

  INSERT INTO public.work_schedules (
    organization_id, employee_id, shift_start, shift_end, grace_period_minutes, weekly_off, effective_from
  ) VALUES (
    v_org_id, v_employee_id, p_shift_start, p_shift_end, coalesce(p_grace_period_minutes, 0),
    coalesce(p_weekly_off, ARRAY[]::integer[]), coalesce(p_effective_from, current_date)
  );

  INSERT INTO public.salary_settings (
    organization_id, employee_id, salary_type, monthly_salary, daily_salary, hourly_salary,
    working_days_per_month, late_policy, late_penalty_amount,
    early_departure_policy, early_departure_penalty_amount,
    paid_holiday, paid_leave, overtime_enabled, overtime_multiplier, effective_from
  ) VALUES (
    v_org_id, v_employee_id, p_salary_type, coalesce(p_monthly_salary, 0),
    coalesce(p_daily_salary, 0), coalesce(p_hourly_salary, 0), coalesce(p_working_days_per_month, 26),
    p_late_policy, coalesce(p_late_penalty_amount, 0),
    p_early_departure_policy, coalesce(p_early_departure_penalty_amount, 0),
    p_paid_holiday, p_paid_leave, p_overtime_enabled, coalesce(p_overtime_multiplier, 1.0),
    coalesce(p_effective_from, current_date)
  );

  INSERT INTO public.audit_logs (organization_id, table_name, record_id, action, new_value, reason)
  VALUES (v_org_id, 'employees', v_employee_id, 'RPC',
          jsonb_build_object('employee_code', p_employee_code, 'full_name', p_full_name, 'auth_email', v_auth_email),
          'Employee account created by administrator');

  RETURN jsonb_build_object(
    'employee_id', v_employee_id, 'profile_id', v_profile_id,
    'employee_code', p_employee_code, 'auth_email', v_auth_email
  );
END;
$$;

-- ----------------------------------------------------------------------------
-- 4. Admin updates employee profile / salary / activation status
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_update_employee(
  p_employee_id uuid,
  p_employee_code text DEFAULT NULL,
  p_full_name text DEFAULT NULL,
  p_phone_number text DEFAULT NULL,
  p_joining_date date DEFAULT NULL,
  p_employment_status text DEFAULT NULL,
  p_salary_type text DEFAULT NULL,
  p_monthly_salary numeric DEFAULT NULL,
  p_daily_salary numeric DEFAULT NULL,
  p_hourly_salary numeric DEFAULT NULL,
  p_working_days_per_month numeric DEFAULT NULL,
  p_reason text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_old public.employees;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  SELECT * INTO v_old FROM public.employees WHERE id = p_employee_id AND organization_id = v_org_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found in your organization'; END IF;
  PERFORM set_config('app.audit_reason', coalesce(p_reason, 'Administrator updated employee'), true);

  UPDATE public.employees SET
    employee_code = coalesce(nullif(trim(p_employee_code), ''), employee_code),
    full_name = coalesce(nullif(trim(p_full_name), ''), full_name),
    phone_number = CASE WHEN p_phone_number IS NULL THEN phone_number ELSE p_phone_number END,
    joining_date = coalesce(p_joining_date, joining_date),
    employment_status = coalesce(p_employment_status, employment_status),
    salary_type = coalesce(p_salary_type, salary_type),
    monthly_salary = coalesce(p_monthly_salary, monthly_salary),
    daily_salary = coalesce(p_daily_salary, daily_salary),
    hourly_salary = coalesce(p_hourly_salary, hourly_salary),
    working_days_per_month = coalesce(p_working_days_per_month, working_days_per_month)
  WHERE id = p_employee_id;

  IF p_employment_status IS NOT NULL AND v_old.profile_id IS NOT NULL THEN
    UPDATE public.profiles SET is_active = (p_employment_status = 'active') WHERE id = v_old.profile_id;
  END IF;
  RETURN true;
END;
$$;

-- ----------------------------------------------------------------------------
-- 5. Admin resets an employee's password (Supabase Auth bcrypt)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_reset_employee_password(
  p_employee_id uuid, p_new_password text, p_reason text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_profile_id uuid;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  IF length(coalesce(p_new_password, '')) < 6 THEN RAISE EXCEPTION 'Password must be at least 6 characters'; END IF;
  SELECT profile_id INTO v_profile_id FROM public.employees
   WHERE id = p_employee_id AND organization_id = public.current_org_id();
  IF v_profile_id IS NULL THEN RAISE EXCEPTION 'Employee not found'; END IF;

  UPDATE auth.users
     SET encrypted_password = extensions.crypt(p_new_password, extensions.gen_salt('bf', 10)),
         updated_at = now()
   WHERE id = v_profile_id;

  INSERT INTO public.audit_logs (organization_id, table_name, record_id, action, new_value, modified_by, reason)
  VALUES (public.current_org_id(), 'auth.users', v_profile_id, 'RPC',
          jsonb_build_object('action', 'password_reset'), auth.uid(),
          coalesce(p_reason, 'Administrator reset employee password'));
  RETURN true;
END;
$$;

-- ----------------------------------------------------------------------------
-- 6. Effective-dated work schedule (historical attendance is never retroactive)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_upsert_work_schedule(
  p_employee_id uuid,
  p_shift_start time,
  p_shift_end time,
  p_grace_period_minutes integer,
  p_weekly_off integer[],
  p_effective_from date DEFAULT current_date,
  p_effective_to date DEFAULT NULL,
  p_reason text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_id uuid;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.employees WHERE id = p_employee_id AND organization_id = v_org_id) THEN
    RAISE EXCEPTION 'Employee not found in your organization';
  END IF;
  PERFORM set_config('app.audit_reason', coalesce(p_reason, 'Administrator updated work schedule'), true);

  INSERT INTO public.work_schedules (
    organization_id, employee_id, shift_start, shift_end, grace_period_minutes,
    weekly_off, effective_from, effective_to
  ) VALUES (
    v_org_id, p_employee_id, p_shift_start, p_shift_end, coalesce(p_grace_period_minutes, 0),
    coalesce(p_weekly_off, ARRAY[]::integer[]), coalesce(p_effective_from, current_date), p_effective_to
  )
  ON CONFLICT (organization_id, employee_id, effective_from) WHERE employee_id IS NOT NULL
  DO UPDATE SET
    shift_start = EXCLUDED.shift_start,
    shift_end = EXCLUDED.shift_end,
    grace_period_minutes = EXCLUDED.grace_period_minutes,
    weekly_off = EXCLUDED.weekly_off,
    effective_to = EXCLUDED.effective_to
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- ----------------------------------------------------------------------------
-- 7. Effective-dated salary settings & deduction policy
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_upsert_salary_settings(
  p_employee_id uuid,
  p_salary_type text,
  p_monthly_salary numeric,
  p_daily_salary numeric,
  p_hourly_salary numeric,
  p_working_days_per_month numeric,
  p_late_policy text,
  p_late_penalty_amount numeric,
  p_early_departure_policy text,
  p_early_departure_penalty_amount numeric,
  p_paid_holiday boolean DEFAULT true,
  p_paid_leave boolean DEFAULT true,
  p_overtime_enabled boolean DEFAULT false,
  p_overtime_multiplier numeric DEFAULT 1.0,
  p_effective_from date DEFAULT current_date,
  p_reason text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_id uuid;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.employees WHERE id = p_employee_id AND organization_id = v_org_id) THEN
    RAISE EXCEPTION 'Employee not found in your organization';
  END IF;
  PERFORM set_config('app.audit_reason', coalesce(p_reason, 'Administrator updated salary settings'), true);

  INSERT INTO public.salary_settings (
    organization_id, employee_id, salary_type, monthly_salary, daily_salary, hourly_salary,
    working_days_per_month, late_policy, late_penalty_amount, early_departure_policy,
    early_departure_penalty_amount, paid_holiday, paid_leave, overtime_enabled,
    overtime_multiplier, effective_from
  ) VALUES (
    v_org_id, p_employee_id, p_salary_type, coalesce(p_monthly_salary, 0), coalesce(p_daily_salary, 0),
    coalesce(p_hourly_salary, 0), coalesce(p_working_days_per_month, 26),
    p_late_policy, coalesce(p_late_penalty_amount, 0),
    p_early_departure_policy, coalesce(p_early_departure_penalty_amount, 0),
    p_paid_holiday, p_paid_leave, p_overtime_enabled, coalesce(p_overtime_multiplier, 1.0),
    coalesce(p_effective_from, current_date)
  )
  ON CONFLICT (organization_id, employee_id, effective_from) WHERE employee_id IS NOT NULL
  DO UPDATE SET
    salary_type = EXCLUDED.salary_type,
    monthly_salary = EXCLUDED.monthly_salary,
    daily_salary = EXCLUDED.daily_salary,
    hourly_salary = EXCLUDED.hourly_salary,
    working_days_per_month = EXCLUDED.working_days_per_month,
    late_policy = EXCLUDED.late_policy,
    late_penalty_amount = EXCLUDED.late_penalty_amount,
    early_departure_policy = EXCLUDED.early_departure_policy,
    early_departure_penalty_amount = EXCLUDED.early_departure_penalty_amount,
    paid_holiday = EXCLUDED.paid_holiday,
    paid_leave = EXCLUDED.paid_leave,
    overtime_enabled = EXCLUDED.overtime_enabled,
    overtime_multiplier = EXCLUDED.overtime_multiplier
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

-- ----------------------------------------------------------------------------
-- 8. UNIFIED ATTENDANCE EVENT SUBMISSION (online + offline sync + manual entry)
--    Idempotent by client event ID; preserves original device timestamps;
--    never silently overwrites an existing attendance record.
--    Employees can call this directly (no admin approval for MANUAL_ENTRY).
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.submit_attendance_event(
  p_event_id uuid,
  p_org_code text,
  p_employee_code text,
  p_event_type text,
  p_attendance_date date,
  p_time_in timestamptz DEFAULT NULL,
  p_time_out timestamptz DEFAULT NULL,
  p_notes text DEFAULT NULL,
  p_is_offline boolean DEFAULT false,
  p_device_timestamp timestamptz DEFAULT now(),
  p_submitted_at timestamptz DEFAULT now(),
  p_original_entry_time time DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_employee_id uuid := public.current_employee_id();
  v_org_code text;
  v_emp_code text;
  v_settings public.organization_settings;
  v_existing_event public.attendance_events;
  v_att public.attendance;
  v_metrics record;
  v_event_attendance_id uuid;
  v_new_time_in timestamptz;
  v_new_time_out timestamptz;
BEGIN
  IF v_org_id IS NULL OR v_employee_id IS NULL THEN
    RAISE EXCEPTION 'Active employee authentication required';
  END IF;
  IF p_event_type NOT IN ('TIME_IN','TIME_OUT','MANUAL_ENTRY') THEN
    RAISE EXCEPTION 'Invalid event type';
  END IF;

  SELECT code INTO v_org_code FROM public.organizations WHERE id = v_org_id;
  SELECT employee_code INTO v_emp_code FROM public.employees WHERE id = v_employee_id;
  IF upper(trim(coalesce(p_org_code, ''))) <> v_org_code
     OR lower(trim(coalesce(p_employee_code, ''))) <> lower(v_emp_code) THEN
    RAISE EXCEPTION 'Organization or employee identifier mismatch';
  END IF;

  -- Idempotency: replaying the same event ID returns the original result.
  SELECT * INTO v_existing_event FROM public.attendance_events WHERE id = p_event_id;
  IF FOUND THEN
    RETURN jsonb_build_object(
      'status', 'DUPLICATE', 'attendance_id', v_existing_event.attendance_id,
      'event_id', p_event_id, 'message', 'Event already processed'
    );
  END IF;

  SELECT * INTO v_settings FROM public.organization_settings WHERE organization_id = v_org_id;

  -- Configurable manual-entry date policy (no hidden restrictions).
  IF p_event_type = 'MANUAL_ENTRY' OR p_attendance_date <> (p_device_timestamp AT TIME ZONE coalesce(v_settings.timezone, 'Asia/Karachi'))::date THEN
    IF p_attendance_date > current_date AND NOT coalesce(v_settings.allow_future_manual_entry, false) THEN
      RAISE EXCEPTION 'Future date manual entry is disabled by organization policy';
    END IF;
    IF p_attendance_date < current_date - coalesce(v_settings.max_manual_entry_days_back, 30) THEN
      RAISE EXCEPTION 'Date is outside the configured % day manual-entry window',
        coalesce(v_settings.max_manual_entry_days_back, 30);
    END IF;
  END IF;

  IF p_time_out IS NOT NULL AND p_time_in IS NOT NULL AND p_time_out < p_time_in THEN
    RAISE EXCEPTION 'Time Out cannot be earlier than Time In';
  END IF;

  SELECT * INTO v_att FROM public.attendance
   WHERE organization_id = v_org_id AND employee_id = v_employee_id
     AND attendance_date = p_attendance_date FOR UPDATE;

  IF p_event_type = 'TIME_IN' THEN
    IF p_time_in IS NULL THEN RAISE EXCEPTION 'Time In timestamp is required'; END IF;
    IF FOUND AND v_att.time_in IS NOT NULL AND v_att.time_in <> p_time_in THEN
      RETURN jsonb_build_object('status', 'CONFLICT', 'attendance_id', v_att.id,
        'message', 'Time In already recorded with a different timestamp; administrator resolution required');
    END IF;
    v_new_time_in := p_time_in;
    v_new_time_out := CASE WHEN FOUND THEN v_att.time_out ELSE NULL END;
    IF FOUND AND v_att.status IN ('holiday','weekly_off','leave','absent') THEN
      RETURN jsonb_build_object('status', 'CONFLICT', 'attendance_id', v_att.id,
        'message', 'Date is already marked ' || v_att.status || '; administrator resolution required');
    END IF;
  ELSIF p_event_type = 'TIME_OUT' THEN
    IF p_time_out IS NULL THEN RAISE EXCEPTION 'Time Out timestamp is required'; END IF;
    IF NOT FOUND OR v_att.time_in IS NULL THEN
      RAISE EXCEPTION 'Time Out requires a recorded Time In';
    END IF;
    IF v_att.time_out IS NOT NULL AND v_att.time_out <> p_time_out THEN
      RETURN jsonb_build_object('status', 'CONFLICT', 'attendance_id', v_att.id,
        'message', 'Time Out already recorded with a different timestamp; administrator resolution required');
    END IF;
    v_new_time_in := v_att.time_in;
    v_new_time_out := p_time_out;
  ELSE -- MANUAL_ENTRY
    IF p_time_in IS NULL THEN RAISE EXCEPTION 'Manual entry requires Time In'; END IF;
    IF FOUND THEN
      RETURN jsonb_build_object('status', 'CONFLICT', 'attendance_id', v_att.id,
        'message', 'Attendance already exists for this date; manual entry cannot overwrite an existing record');
    END IF;
    v_new_time_in := p_time_in;
    v_new_time_out := p_time_out;
  END IF;

  SELECT * INTO v_metrics FROM public.compute_attendance_metrics(
    v_org_id, v_employee_id, p_attendance_date, v_new_time_in, v_new_time_out
  );

  IF FOUND THEN
    UPDATE public.attendance SET
      time_in = v_new_time_in,
      time_out = v_new_time_out,
      status = 'present',
      source = CASE WHEN p_event_type = 'MANUAL_ENTRY' THEN 'MANUAL' ELSE source END,
      notes = coalesce(p_notes, notes),
      late_minutes = v_metrics.late_minutes,
      early_departure_minutes = v_metrics.early_departure_minutes,
      working_minutes = v_metrics.working_minutes,
      is_offline_record = is_offline_record OR p_is_offline,
      device_timestamp = coalesce(device_timestamp, p_device_timestamp),
      submitted_at = coalesce(submitted_at, p_submitted_at),
      synced_at = now(),
      original_entry_date = coalesce(original_entry_date, p_attendance_date),
      original_entry_time = coalesce(original_entry_time, p_original_entry_time)
    WHERE id = v_att.id
    RETURNING id INTO v_event_attendance_id;
  ELSE
    INSERT INTO public.attendance (
      organization_id, employee_id, attendance_date, time_in, time_out, status, source, notes,
      late_minutes, early_departure_minutes, working_minutes, is_offline_record,
      device_timestamp, submitted_at, synced_at, original_entry_date, original_entry_time
    ) VALUES (
      v_org_id, v_employee_id, p_attendance_date, v_new_time_in, v_new_time_out,
      'present', CASE WHEN p_event_type = 'MANUAL_ENTRY' THEN 'MANUAL' ELSE 'AUTOMATIC' END,
      p_notes, v_metrics.late_minutes, v_metrics.early_departure_minutes,
      v_metrics.working_minutes, p_is_offline, p_device_timestamp, p_submitted_at,
      now(), p_attendance_date, p_original_entry_time
    ) RETURNING id INTO v_event_attendance_id;
  END IF;

  INSERT INTO public.attendance_events (
    id, organization_id, employee_id, attendance_id, event_type,
    event_timestamp, server_timestamp, is_offline, note
  ) VALUES (
    p_event_id, v_org_id, v_employee_id, v_event_attendance_id, p_event_type,
    p_device_timestamp, now(), p_is_offline, p_notes
  );

  RETURN jsonb_build_object(
    'status', 'APPLIED',
    'attendance_id', v_event_attendance_id,
    'event_id', p_event_id,
    'late_minutes', v_metrics.late_minutes,
    'early_departure_minutes', v_metrics.early_departure_minutes,
    'working_minutes', v_metrics.working_minutes,
    'synced_at', now()
  );
END;
$$;

-- ----------------------------------------------------------------------------
-- 9. Admin manual edit of historical attendance (full audit trail)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_edit_attendance(
  p_attendance_id uuid,
  p_attendance_date date DEFAULT NULL,
  p_time_in timestamptz DEFAULT NULL,
  p_time_out timestamptz DEFAULT NULL,
  p_status text DEFAULT NULL,
  p_source text DEFAULT NULL,
  p_notes text DEFAULT NULL,
  p_reason text DEFAULT NULL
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
  v_in := CASE WHEN p_time_in IS NULL AND p_status IN ('absent','leave','holiday','weekly_off')
               THEN NULL ELSE coalesce(p_time_in, v_old.time_in) END;
  v_out := CASE WHEN p_time_out IS NULL AND p_status IN ('absent','leave','holiday','weekly_off')
                THEN NULL ELSE coalesce(p_time_out, v_old.time_out) END;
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
-- 10. Admin holiday / absent / leave marking (including historical dates)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_mark_holiday(
  p_holiday_date date,
  p_name text,
  p_employee_id uuid DEFAULT NULL, -- NULL = all employees
  p_is_paid boolean DEFAULT true,
  p_holiday_type text DEFAULT 'ONE_TIME',
  p_reason text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_holiday_id uuid;
  v_emp record;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  PERFORM set_config('app.audit_reason', coalesce(p_reason, 'Admin marked holiday ' || p_name), true);

  INSERT INTO public.holidays (organization_id, employee_id, holiday_date, name, holiday_type, is_paid, created_by)
  VALUES (v_org_id, p_employee_id, p_holiday_date, p_name, p_holiday_type, p_is_paid, auth.uid())
  ON CONFLICT (organization_id, COALESCE(employee_id, '00000000-0000-0000-0000-000000000000'::uuid), holiday_date)
  DO UPDATE SET name = EXCLUDED.name, is_paid = EXCLUDED.is_paid, holiday_type = EXCLUDED.holiday_type
  RETURNING id INTO v_holiday_id;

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
  RETURN v_holiday_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_mark_absent(
  p_attendance_date date,
  p_employee_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_id uuid;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  PERFORM set_config('app.audit_reason', coalesce(p_reason, 'Admin marked employee absent'), true);
  INSERT INTO public.attendance (
    organization_id, employee_id, attendance_date, status, source, notes, updated_by
  ) VALUES (v_org_id, p_employee_id, p_attendance_date, 'absent', 'ADMIN', p_reason, auth.uid())
  ON CONFLICT (organization_id, employee_id, attendance_date)
  DO UPDATE SET status = 'absent', time_in = NULL, time_out = NULL,
                late_minutes = 0, early_departure_minutes = 0, working_minutes = 0,
                source = 'ADMIN', notes = coalesce(EXCLUDED.notes, public.attendance.notes),
                updated_by = auth.uid()
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.admin_mark_leave(
  p_employee_id uuid,
  p_start_date date,
  p_end_date date,
  p_leave_type text DEFAULT 'PAID',
  p_reason text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_leave_id uuid;
  v_day date;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  IF p_end_date < p_start_date THEN RAISE EXCEPTION 'Invalid leave date range'; END IF;
  PERFORM set_config('app.audit_reason', coalesce(p_reason, 'Admin approved leave'), true);

  INSERT INTO public.leaves (organization_id, employee_id, start_date, end_date, leave_type, status, reason, approved_by)
  VALUES (v_org_id, p_employee_id, p_start_date, p_end_date, p_leave_type, 'APPROVED', p_reason, auth.uid())
  RETURNING id INTO v_leave_id;

  v_day := p_start_date;
  WHILE v_day <= p_end_date LOOP
    IF NOT EXISTS (
      SELECT 1 FROM public.holidays h
       WHERE h.organization_id = v_org_id AND h.holiday_date = v_day
         AND (h.employee_id IS NULL OR h.employee_id = p_employee_id)
    ) THEN
      INSERT INTO public.attendance (
        organization_id, employee_id, attendance_date, status, source, notes, updated_by
      ) VALUES (v_org_id, p_employee_id, v_day, 'leave', 'ADMIN', p_leave_type, auth.uid())
      ON CONFLICT (organization_id, employee_id, attendance_date)
      DO UPDATE SET status = 'leave', time_in = NULL, time_out = NULL,
                    late_minutes = 0, early_departure_minutes = 0, working_minutes = 0,
                    source = 'ADMIN', notes = EXCLUDED.notes, updated_by = auth.uid();
    END IF;
    v_day := v_day + 1;
  END LOOP;
  RETURN v_leave_id;
END;
$$;

-- ----------------------------------------------------------------------------
-- 11. CENTRALIZED MONTHLY SALARY CALCULATION (admin only)
--     Uses effective-dated schedules & salary settings; transparent breakdown.
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.calculate_monthly_salary(
  p_employee_id uuid,
  p_salary_month date
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_month_start date := date_trunc('month', p_salary_month)::date;
  v_month_end date := (date_trunc('month', p_salary_month) + interval '1 month - 1 day')::date;
  v_period_end date := least(v_month_end, current_date);
  v_emp public.employees;
  v_settings public.salary_settings;
  v_daily_rate numeric(14,2);
  v_hourly_rate numeric(14,2);
  v_late_policy text;
  v_late_amount numeric(14,2);
  v_early_policy text;
  v_early_amount numeric(14,2);
  v_paid_holiday boolean;
  v_paid_leave boolean;
  v_ot_enabled boolean;
  v_ot_multiplier numeric(5,2);
  v_sched public.work_schedules;
  v_att public.attendance;
  v_leave public.leaves;
  v_day date;
  v_present integer := 0;
  v_absent integer := 0;
  v_paid_holidays integer := 0;
  v_paid_leave_days integer := 0;
  v_unpaid_leave_days integer := 0;
  v_weekly_off_days integer := 0;
  v_absent_ded numeric(14,2) := 0;
  v_late_ded numeric(14,2) := 0;
  v_early_ded numeric(14,2) := 0;
  v_adjustments numeric(14,2) := 0;
  v_overtime numeric(14,2) := 0;
  v_total_hours numeric(14,2) := 0;
  v_base_salary numeric(14,2) := 0;
  v_final numeric(14,2) := 0;
  v_dow integer;
  v_entry numeric(14,2);
  v_breakdown jsonb;
  v_record_id uuid;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  SELECT * INTO v_emp FROM public.employees WHERE id = p_employee_id AND organization_id = v_org_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found in your organization'; END IF;

  IF EXISTS (SELECT 1 FROM public.salary_records
              WHERE organization_id = v_org_id AND employee_id = p_employee_id
                AND salary_month = v_month_start AND locked) THEN
    RAISE EXCEPTION 'Salary record is locked for %', v_month_start;
  END IF;

  v_settings := public.resolve_salary_settings(v_org_id, p_employee_id, v_month_start);
  v_late_policy := coalesce(v_settings.late_policy, 'NONE');
  v_late_amount := coalesce(v_settings.late_penalty_amount, 0);
  v_early_policy := coalesce(v_settings.early_departure_policy, 'NONE');
  v_early_amount := coalesce(v_settings.early_departure_penalty_amount, 0);
  v_paid_holiday := coalesce(v_settings.paid_holiday, true);
  v_paid_leave := coalesce(v_settings.paid_leave, true);
  v_ot_enabled := coalesce(v_settings.overtime_enabled, false);
  v_ot_multiplier := coalesce(v_settings.overtime_multiplier, 1.0);

  IF coalesce(v_settings.salary_type, v_emp.salary_type) = 'hourly' THEN
    v_hourly_rate := coalesce(v_settings.hourly_salary, v_emp.hourly_salary);
    v_daily_rate := v_hourly_rate * 8;
    v_base_salary := 0;
  ELSIF coalesce(v_settings.salary_type, v_emp.salary_type) = 'daily' THEN
    v_daily_rate := coalesce(v_settings.daily_salary, v_emp.daily_salary);
    v_hourly_rate := v_daily_rate / 8.0;
    v_base_salary := 0;
  ELSE
    v_base_salary := coalesce(v_settings.monthly_salary, v_emp.monthly_salary);
    v_daily_rate := v_base_salary / coalesce(v_settings.working_days_per_month, v_emp.working_days_per_month, 26);
    v_hourly_rate := v_daily_rate / 8.0;
  END IF;

  DELETE FROM public.salary_deductions
   WHERE organization_id = v_org_id AND employee_id = p_employee_id
     AND salary_month = v_month_start
     AND deduction_type IN ('LATE','EARLY_DEPARTURE','ABSENT','UNPAID_LEAVE');
  -- Manual adjustments (OTHER, ADJUSTMENT) are preserved.
  SELECT coalesce(sum(amount), 0) INTO v_adjustments FROM public.salary_deductions
   WHERE organization_id = v_org_id AND employee_id = p_employee_id
     AND salary_month = v_month_start AND deduction_type IN ('OTHER','ADJUSTMENT');

  IF v_period_end >= v_month_start THEN
    v_day := v_month_start;
    WHILE v_day <= v_period_end LOOP
      v_dow := extract(dow from v_day)::integer;
      v_sched := public.resolve_schedule(v_org_id, p_employee_id, v_day);
      SELECT * INTO v_att FROM public.attendance
       WHERE organization_id = v_org_id AND employee_id = p_employee_id AND attendance_date = v_day;
      SELECT * INTO v_leave FROM public.leaves
       WHERE organization_id = v_org_id AND employee_id = p_employee_id AND status = 'APPROVED'
         AND v_day BETWEEN start_date AND end_date LIMIT 1;

      IF FOUND AND v_leave.leave_type <> 'UNPAID' AND v_paid_leave THEN
        NULL; -- handled below
      END IF;

      IF v_att.attendance_date IS NOT NULL AND v_att.status = 'holiday'
         OR EXISTS (SELECT 1 FROM public.holidays h WHERE h.organization_id = v_org_id
                     AND h.holiday_date = v_day
                     AND (h.employee_id IS NULL OR h.employee_id = p_employee_id)) THEN
        IF v_paid_holiday THEN v_paid_holidays := v_paid_holidays + 1; END IF;

      ELSIF v_att.attendance_date IS NOT NULL AND v_att.status = 'weekly_off'
         OR (v_sched IS NOT NULL AND v_sched.weekly_off @> ARRAY[v_dow]) THEN
        v_weekly_off_days := v_weekly_off_days + 1;

      ELSIF v_att.attendance_date IS NOT NULL AND v_att.status = 'leave' OR FOUND THEN
        IF v_leave.leave_type = 'UNPAID' OR NOT v_paid_leave THEN
          v_unpaid_leave_days := v_unpaid_leave_days + 1;
          v_absent_ded := v_absent_ded + v_daily_rate;
          INSERT INTO public.salary_deductions (
            organization_id, employee_id, salary_month, attendance_id, deduction_type,
            amount, formula_text, calculation_breakdown, created_by
          ) VALUES (v_org_id, p_employee_id, v_month_start, v_att.id, 'UNPAID_LEAVE',
            v_daily_rate, format('Unpaid leave %s × daily rate %s', v_day, v_daily_rate),
            jsonb_build_object('date', v_day, 'daily_rate', v_daily_rate), auth.uid());
        ELSE
          v_paid_leave_days := v_paid_leave_days + 1;
        END IF;

      ELSIF v_att.attendance_date IS NOT NULL AND v_att.status IN ('present','half_day') THEN
        v_present := v_present + 1;
        v_total_hours := v_total_hours + coalesce(v_att.working_minutes, 0) / 60.0;

        v_entry := public.compute_penalty(v_late_policy, v_late_amount, v_att.late_minutes);
        v_late_ded := v_late_ded + v_entry;
        IF v_entry > 0 THEN
          INSERT INTO public.salary_deductions (
            organization_id, employee_id, salary_month, attendance_id, deduction_type,
            amount, formula_text, calculation_breakdown, created_by
          ) VALUES (v_org_id, p_employee_id, v_month_start, v_att.id, 'LATE',
            v_entry, public.penalty_formula_text(v_late_policy, v_late_amount, v_att.late_minutes),
            jsonb_build_object('date', v_day, 'late_minutes', v_att.late_minutes,
              'policy', v_late_policy, 'rate', v_late_amount), auth.uid());
        END IF;

        v_entry := public.compute_penalty(v_early_policy, v_early_amount, v_att.early_departure_minutes);
        v_early_ded := v_early_ded + v_entry;
        IF v_entry > 0 THEN
          INSERT INTO public.salary_deductions (
            organization_id, employee_id, salary_month, attendance_id, deduction_type,
            amount, formula_text, calculation_breakdown, created_by
          ) VALUES (v_org_id, p_employee_id, v_month_start, v_att.id, 'EARLY_DEPARTURE',
            v_entry, public.penalty_formula_text(v_early_policy, v_early_amount, v_att.early_departure_minutes),
            jsonb_build_object('date', v_day, 'early_minutes', v_att.early_departure_minutes,
              'policy', v_early_policy, 'rate', v_early_amount), auth.uid());
        END IF;

        IF v_ot_enabled AND v_sched IS NOT NULL
           AND coalesce(v_att.working_minutes, 0) > (EXTRACT(EPOCH FROM (v_sched.shift_end - v_sched.shift_start)) / 60.0) THEN
          v_overtime := v_overtime
            + ((coalesce(v_att.working_minutes, 0) - (EXTRACT(EPOCH FROM (v_sched.shift_end - v_sched.shift_start)) / 60.0)) / 60.0)
              * v_hourly_rate * v_ot_multiplier;
        END IF;

      ELSE
        v_absent := v_absent + 1;
        v_absent_ded := v_absent_ded + v_daily_rate;
        INSERT INTO public.salary_deductions (
          organization_id, employee_id, salary_month, attendance_id, deduction_type,
          amount, formula_text, calculation_breakdown, created_by
        ) VALUES (v_org_id, p_employee_id, v_month_start, v_att.id, 'ABSENT',
          v_daily_rate, format('Absent %s × daily rate %s', v_day, v_daily_rate),
          jsonb_build_object('date', v_day, 'daily_rate', v_daily_rate), auth.uid());
      END IF;
      v_day := v_day + 1;
    END LOOP;
  END IF;

  IF coalesce(v_settings.salary_type, v_emp.salary_type) = 'hourly' THEN
    v_base_salary := v_total_hours * v_hourly_rate;
  ELSIF coalesce(v_settings.salary_type, v_emp.salary_type) = 'daily' THEN
    v_base_salary := (v_present + v_paid_holidays + v_paid_leave_days) * v_daily_rate;
  END IF;

  v_final := GREATEST(0, v_base_salary - v_absent_ded - v_late_ded - v_early_ded + v_adjustments + v_overtime);

  v_breakdown := jsonb_build_object(
    'salary_type', coalesce(v_settings.salary_type, v_emp.salary_type),
    'period_start', v_month_start, 'period_end', v_period_end,
    'daily_rate', v_daily_rate, 'hourly_rate', v_hourly_rate,
    'total_working_hours', round(v_total_hours::numeric, 2),
    'weekly_off_days', v_weekly_off_days,
    'late_policy', v_late_policy, 'late_rate', v_late_amount,
    'early_departure_policy', v_early_policy, 'early_departure_rate', v_early_amount,
    'absent_deduction', v_absent_ded, 'late_deduction', v_late_ded,
    'early_departure_deduction', v_early_ded, 'other_adjustments', v_adjustments,
    'overtime_amount', round(v_overtime, 2), 'final_payable', v_final
  );

  INSERT INTO public.salary_records (
    organization_id, employee_id, salary_month, base_salary, present_days, absent_days,
    paid_holidays, paid_leave_days, unpaid_leave_days, absent_deduction, late_deduction,
    early_departure_deduction, other_adjustments, overtime_amount, final_payable,
    breakdown, calculated_by
  ) VALUES (
    v_org_id, p_employee_id, v_month_start, v_base_salary, v_present, v_absent,
    v_paid_holidays, v_paid_leave_days, v_unpaid_leave_days, v_absent_ded, v_late_ded,
    v_early_ded, v_adjustments, round(v_overtime, 2), v_final, v_breakdown, auth.uid()
  )
  ON CONFLICT (organization_id, employee_id, salary_month)
  DO UPDATE SET
    base_salary = EXCLUDED.base_salary, present_days = EXCLUDED.present_days,
    absent_days = EXCLUDED.absent_days, paid_holidays = EXCLUDED.paid_holidays,
    paid_leave_days = EXCLUDED.paid_leave_days, unpaid_leave_days = EXCLUDED.unpaid_leave_days,
    absent_deduction = EXCLUDED.absent_deduction, late_deduction = EXCLUDED.late_deduction,
    early_departure_deduction = EXCLUDED.early_departure_deduction,
    other_adjustments = EXCLUDED.other_adjustments, overtime_amount = EXCLUDED.overtime_amount,
    final_payable = EXCLUDED.final_payable, breakdown = EXCLUDED.breakdown,
    calculated_at = now(), calculated_by = auth.uid()
  RETURNING id INTO v_record_id;

  RETURN v_breakdown || jsonb_build_object('salary_record_id', v_record_id);
END;
$$;

-- ----------------------------------------------------------------------------
-- 12. Admin dashboard statistics (100% derived from database records)
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_dashboard_stats(p_date date DEFAULT current_date)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_result jsonb;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  SELECT jsonb_build_object(
    'date', p_date,
    'total_employees', (SELECT count(*) FROM public.employees
                        WHERE organization_id = v_org_id AND employment_status = 'active'),
    'present_today', (SELECT count(*) FROM public.attendance
                      WHERE organization_id = v_org_id AND attendance_date = p_date AND status = 'present'),
    'absent_today', (SELECT count(*) FROM public.attendance
                     WHERE organization_id = v_org_id AND attendance_date = p_date AND status = 'absent'),
    'on_leave', (SELECT count(*) FROM public.attendance
                 WHERE organization_id = v_org_id AND attendance_date = p_date AND status = 'leave'),
    'on_holiday', (SELECT count(*) FROM public.attendance
                   WHERE organization_id = v_org_id AND attendance_date = p_date AND status IN ('holiday','weekly_off')),
    'late_arrivals', (SELECT count(*) FROM public.attendance
                      WHERE organization_id = v_org_id AND attendance_date = p_date AND late_minutes > 0),
    'early_departures', (SELECT count(*) FROM public.attendance
                         WHERE organization_id = v_org_id AND attendance_date = p_date AND early_departure_minutes > 0),
    'currently_working', (SELECT count(*) FROM public.attendance
                          WHERE organization_id = v_org_id AND attendance_date = p_date
                            AND time_in IS NOT NULL AND time_out IS NULL),
    'manual_entries_today', (SELECT count(*) FROM public.attendance
                             WHERE organization_id = v_org_id AND attendance_date = p_date AND source = 'MANUAL'),
    'monthly_payroll_calculated', (SELECT coalesce(sum(final_payable), 0) FROM public.salary_records
                                   WHERE organization_id = v_org_id
                                     AND salary_month = date_trunc('month', p_date)::date),
    'monthly_payroll_projected', (SELECT coalesce(sum(monthly_salary), 0) FROM public.employees
                                  WHERE organization_id = v_org_id
                                    AND employment_status = 'active' AND salary_type = 'monthly'),
    'attendance_breakdown', (SELECT jsonb_object_agg(status, cnt) FROM (
                               SELECT status, count(*) AS cnt FROM public.attendance
                                WHERE organization_id = v_org_id
                                  AND attendance_date BETWEEN date_trunc('month', p_date)::date AND p_date
                                GROUP BY status) s)
  ) INTO v_result;
  RETURN v_result;
END;
$$;

-- ----------------------------------------------------------------------------
-- Grants: bootstrap/login for anon+authenticated, privileged RPCs for admin,
-- submit_attendance_event for authenticated employees (no admin approval).
-- ----------------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.bootstrap_admin(text, text, text, text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.bootstrap_admin(text, text, text, text, text) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.employee_login_identifier(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.employee_login_identifier(text, text) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.submit_attendance_event(
  uuid, text, text, text, date, timestamptz, timestamptz, text, boolean, timestamptz, timestamptz, time
) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.submit_attendance_event(
  uuid, text, text, text, date, timestamptz, timestamptz, text, boolean, timestamptz, timestamptz, time
) TO authenticated;

REVOKE ALL ON FUNCTION
  public.admin_create_employee(text, text, text, date, text, text, numeric, numeric, numeric, numeric,
    time, time, integer, integer[], text, numeric, text, numeric, boolean, boolean, boolean, numeric, date),
  public.admin_update_employee(uuid, text, text, text, date, text, text, numeric, numeric, numeric, numeric, text),
  public.admin_reset_employee_password(uuid, text, text),
  public.admin_upsert_work_schedule(uuid, time, time, integer, integer[], date, date, text),
  public.admin_upsert_salary_settings(uuid, text, numeric, numeric, numeric, numeric, text, numeric,
    text, numeric, boolean, boolean, boolean, numeric, date, text),
  public.admin_edit_attendance(uuid, date, timestamptz, timestamptz, text, text, text, text),
  public.admin_mark_holiday(date, text, uuid, boolean, text, text),
  public.admin_mark_absent(date, uuid, text),
  public.admin_mark_leave(uuid, date, date, text, text),
  public.calculate_monthly_salary(uuid, date),
  public.admin_dashboard_stats(date)
FROM PUBLIC;
GRANT EXECUTE ON FUNCTION
  public.admin_create_employee(text, text, text, date, text, text, numeric, numeric, numeric, numeric,
    time, time, integer, integer[], text, numeric, text, numeric, boolean, boolean, boolean, numeric, date),
  public.admin_update_employee(uuid, text, text, text, date, text, text, numeric, numeric, numeric, numeric, text),
  public.admin_reset_employee_password(uuid, text, text),
  public.admin_upsert_work_schedule(uuid, time, time, integer, integer[], date, date, text),
  public.admin_upsert_salary_settings(uuid, text, numeric, numeric, numeric, numeric, text, numeric,
    text, numeric, boolean, boolean, boolean, numeric, date, text),
  public.admin_edit_attendance(uuid, date, timestamptz, timestamptz, text, text, text, text),
  public.admin_mark_holiday(date, text, uuid, boolean, text, text),
  public.admin_mark_absent(date, uuid, text),
  public.admin_mark_leave(uuid, date, date, text, text),
  public.calculate_monthly_salary(uuid, date),
  public.admin_dashboard_stats(date)
TO authenticated;
