-- ============================================================================
-- ADDENDANCE — Migration 0011: Fully editable organization content.
--
-- Previously an organization could only be created once (bootstrap_admin)
-- and its name/code could never be changed. This migration adds
-- admin_update_organization, which lets the administrator edit:
--   * organizations.name
--   * organizations.code  — employees' deterministic login emails are
--     derived from the code (employee_auth_email), so a code change
--     atomically remaps every employee's auth.users email, email identity
--     and profile email inside the same transaction. Employees must then
--     log in with the NEW code. Existing sessions keep working (sub ids
--     do not change); offline-queued events sync after their next login
--     (the phone stores the org code typed at login).
--   * organization_settings: timezone, currency,
--     max_manual_entry_days_back, allow_future_manual_entry
--
-- A NULL parameter means "keep the current value" (same convention as
-- admin_edit_attendance). Only administrators may call it. Settings edits
-- are captured by the existing audit trigger on organization_settings.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.admin_update_organization(
  p_org_name text DEFAULT NULL,
  p_org_code text DEFAULT NULL,
  p_timezone text DEFAULT NULL,
  p_currency text DEFAULT NULL,
  p_max_manual_entry_days_back integer DEFAULT NULL,
  p_allow_future_manual_entry boolean DEFAULT NULL,
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_org_id uuid := public.current_org_id();
  v_org public.organizations;
  v_settings public.organization_settings;
  v_new_code text;
  v_emp record;
  v_new_email text;
  v_remapped integer := 0;
  v_out_name text;
  v_out_timezone text;
  v_out_currency text;
  v_out_days integer;
  v_out_future boolean;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;
  IF v_org_id IS NULL THEN RAISE EXCEPTION 'Organization not found'; END IF;

  SELECT * INTO v_org FROM public.organizations WHERE id = v_org_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Organization not found'; END IF;

  PERFORM set_config('app.audit_reason',
    coalesce(NULLIF(trim(p_reason), ''), 'Admin edited organization settings'), true);

  -- ---- validation -------------------------------------------------------
  IF p_org_name IS NOT NULL AND length(trim(p_org_name)) NOT BETWEEN 2 AND 120 THEN
    RAISE EXCEPTION 'Organization name must be 2-120 characters';
  END IF;
  IF p_timezone IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM pg_timezone_names WHERE name = p_timezone) THEN
    RAISE EXCEPTION 'Unknown timezone: %', p_timezone;
  END IF;
  IF p_currency IS NOT NULL AND upper(trim(p_currency)) !~ '^[A-Z]{3}$' THEN
    RAISE EXCEPTION 'Currency must be a 3-letter code (e.g. PKR)';
  END IF;
  IF p_max_manual_entry_days_back IS NOT NULL AND p_max_manual_entry_days_back < 0 THEN
    RAISE EXCEPTION 'Max manual entry days back cannot be negative';
  END IF;

  -- ---- organization code change (+ employee login email remap) ----------
  v_new_code := v_org.code;
  IF p_org_code IS NOT NULL AND upper(trim(p_org_code)) <> '' THEN
    v_new_code := upper(trim(p_org_code));
    IF v_new_code !~ '^[A-Z0-9][A-Z0-9-]{2,23}$' THEN
      RAISE EXCEPTION 'Organization code must be 3-24 chars: A-Z, 0-9, hyphens (starting with a letter/digit)';
    END IF;
    IF v_new_code <> v_org.code THEN
      IF EXISTS (SELECT 1 FROM public.organizations
                  WHERE code = v_new_code AND id <> v_org_id) THEN
        RAISE EXCEPTION 'Organization code % is already in use', v_new_code;
      END IF;
      FOR v_emp IN
        SELECT id, employee_code, profile_id FROM public.employees
         WHERE organization_id = v_org_id AND profile_id IS NOT NULL
      LOOP
        v_new_email := public.employee_auth_email(v_new_code, v_emp.employee_code);
        IF EXISTS (SELECT 1 FROM auth.users
                    WHERE lower(email) = v_new_email AND id <> v_emp.profile_id) THEN
          RAISE EXCEPTION 'Login email % is already taken by another account; organization code change aborted', v_new_email;
        END IF;
        UPDATE auth.users SET email = v_new_email WHERE id = v_emp.profile_id;
        UPDATE auth.identities
           SET identity_data = COALESCE(identity_data, '{}'::jsonb)
                               || jsonb_build_object('email', v_new_email)
         WHERE user_id = v_emp.profile_id AND provider = 'email';
        UPDATE public.profiles SET email = v_new_email WHERE id = v_emp.profile_id;
        v_remapped := v_remapped + 1;
      END LOOP;
    END IF;
  END IF;

  -- ---- organizations row --------------------------------------------------
  UPDATE public.organizations SET
    name = coalesce(NULLIF(trim(p_org_name), ''), name),
    code = v_new_code
  WHERE id = v_org_id
  RETURNING name INTO v_out_name;

  -- ---- organization_settings row -------------------------------------------
  SELECT * INTO v_settings FROM public.organization_settings
   WHERE organization_id = v_org_id;

  v_out_timezone := coalesce(p_timezone, v_settings.timezone, 'Asia/Karachi');
  v_out_currency := coalesce(NULLIF(upper(trim(p_currency)), ''), v_settings.currency, 'PKR');
  v_out_days := coalesce(p_max_manual_entry_days_back, v_settings.max_manual_entry_days_back, 30);
  v_out_future := coalesce(p_allow_future_manual_entry, v_settings.allow_future_manual_entry, false);

  INSERT INTO public.organization_settings (
    organization_id, timezone, currency, max_manual_entry_days_back, allow_future_manual_entry)
  VALUES (v_org_id, v_out_timezone, v_out_currency, v_out_days, v_out_future)
  ON CONFLICT (organization_id) DO UPDATE SET
    timezone = EXCLUDED.timezone,
    currency = EXCLUDED.currency,
    max_manual_entry_days_back = EXCLUDED.max_manual_entry_days_back,
    allow_future_manual_entry = EXCLUDED.allow_future_manual_entry,
    updated_at = now();

  RETURN jsonb_build_object(
    'status', 'UPDATED',
    'organization_id', v_org_id,
    'name', v_out_name,
    'code', v_new_code,
    'employees_remapped', v_remapped,
    'timezone', v_out_timezone,
    'currency', v_out_currency,
    'max_manual_entry_days_back', v_out_days,
    'allow_future_manual_entry', v_out_future);
END;
$$;

REVOKE ALL ON FUNCTION public.admin_update_organization(text, text, text, text, integer, boolean, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.admin_update_organization(text, text, text, text, integer, boolean, text) TO authenticated;
