-- ============================================================================
-- 0012: Employee ID edit also remaps the login email (auth.users /
--       auth.identities / profiles), atomically.
--
-- Problem: admin_update_employee (0004) allowed changing employees.employee_code
-- (the Employee ID / login ID shown in the Admin app), but the deterministic
-- login email derived from it (orgcode.empid@attendance.local) was NOT updated.
-- After an ID change the employee could no longer log in: login resolves the
-- new code to a new email that GoTrue does not know.
--
-- Fix: CREATE OR REPLACE admin_update_employee with the IDENTICAL signature
-- (old app builds keep working); when p_employee_code changes (case-insensitive
-- comparison), validate the new code, check uniqueness + login-email collision,
-- then remap auth.users.email, the email identity_data and profiles.email in
-- the same transaction (mirrors the organization-code remap in 0011).
-- Audit-logged. Admin-login required (existing is_admin() check).
-- ============================================================================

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
  v_org_code text;
  v_new_code text;
  v_new_email text;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  SELECT * INTO v_old FROM public.employees WHERE id = p_employee_id AND organization_id = v_org_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Employee not found in your organization'; END IF;
  PERFORM set_config('app.audit_reason', coalesce(p_reason, 'Administrator updated employee'), true);

  -- ---- Employee ID (login email) change ------------------------------------
  SELECT code INTO v_org_code FROM public.organizations WHERE id = v_org_id;

  IF nullif(trim(coalesce(p_employee_code, '')), '') IS NOT NULL THEN
    v_new_code := trim(p_employee_code);
    IF v_new_code !~ '^[A-Za-z0-9][A-Za-z0-9_-]{1,31}$' THEN
      RAISE EXCEPTION 'Employee ID must be 2-32 characters: letters, digits, underscore or hyphen (starting with a letter or digit)';
    END IF;

    IF lower(v_new_code) <> lower(v_old.employee_code) THEN
      IF EXISTS (SELECT 1 FROM public.employees
                  WHERE organization_id = v_org_id
                    AND lower(employee_code) = lower(v_new_code)
                    AND id <> p_employee_id) THEN
        RAISE EXCEPTION 'Employee ID % already exists in this organization', v_new_code;
      END IF;

      v_new_email := public.employee_auth_email(v_org_code, v_new_code);

      IF v_old.profile_id IS NOT NULL THEN
        IF EXISTS (SELECT 1 FROM auth.users
                    WHERE lower(email) = v_new_email AND id <> v_old.profile_id) THEN
          RAISE EXCEPTION 'Login email % is already taken by another account; Employee ID change aborted', v_new_email;
        END IF;

        UPDATE auth.users SET email = v_new_email, updated_at = now()
         WHERE id = v_old.profile_id;
        UPDATE auth.identities
           SET identity_data = COALESCE(identity_data, '{}'::jsonb)
                               || jsonb_build_object('email', v_new_email)
         WHERE user_id = v_old.profile_id AND provider = 'email';
        UPDATE public.profiles SET email = v_new_email WHERE id = v_old.profile_id;

        INSERT INTO public.audit_logs (organization_id, table_name, record_id, action, new_value, modified_by, reason)
        VALUES (v_org_id, 'auth.users', v_old.profile_id, 'RPC',
                jsonb_build_object('action', 'employee_login_email_changed',
                                   'old_employee_code', v_old.employee_code,
                                   'new_employee_code', v_new_code,
                                   'new_login_email', v_new_email),
                auth.uid(),
                coalesce(nullif(trim(coalesce(p_reason, '')), ''), 'Administrator changed employee ID / login email'));
      END IF;
    END IF;
  END IF;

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
