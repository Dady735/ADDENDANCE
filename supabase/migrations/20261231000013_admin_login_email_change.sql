-- ============================================================================
-- 0013: Admin can change their OWN login email.
--
-- The administrator logs in with the email created at first-time setup
-- (bootstrap_admin). Until now there was no way to change it from the app:
-- Supabase Auth's built-in email change requires clicking confirmation
-- links (often to the old inbox, which may no longer be accessible).
--
-- This RPC changes the signed-in admin's login email immediately and
-- atomically, mirroring the email remaps in 0011/0012:
--   * caller must be an active admin (is_admin());
--   * current password is verified against the stored bcrypt hash;
--   * new email is validated and must not belong to another account;
--   * updates auth.users.email, the email identity_data and profiles.email;
--   * audit-logged. Only the caller's OWN account can be changed.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.admin_change_my_login_email(
  p_new_email text,
  p_current_password text,
  p_reason text DEFAULT NULL
)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, extensions
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_new text := lower(trim(coalesce(p_new_email, '')));
  v_cur_email text;
  v_hash text;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Administrator access required'; END IF;

  IF v_new !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' OR length(v_new) > 254 THEN
    RAISE EXCEPTION 'Enter a valid email address';
  END IF;

  SELECT email, encrypted_password INTO v_cur_email, v_hash
    FROM auth.users WHERE id = v_uid;
  IF NOT FOUND THEN RAISE EXCEPTION 'Account not found'; END IF;

  IF lower(v_cur_email) = v_new THEN
    RAISE EXCEPTION 'New email is the same as the current login email';
  END IF;

  IF extensions.crypt(coalesce(p_current_password, ''), v_hash) <> v_hash THEN
    RAISE EXCEPTION 'Current password is incorrect';
  END IF;

  IF EXISTS (SELECT 1 FROM auth.users
              WHERE lower(email) = v_new AND id <> v_uid) THEN
    RAISE EXCEPTION 'This email is already registered to another account';
  END IF;

  UPDATE auth.users SET email = v_new, updated_at = now() WHERE id = v_uid;
  UPDATE auth.identities
     SET identity_data = COALESCE(identity_data, '{}'::jsonb)
                         || jsonb_build_object('email', v_new)
   WHERE user_id = v_uid AND provider = 'email';
  UPDATE public.profiles SET email = v_new WHERE id = v_uid;

  INSERT INTO public.audit_logs (organization_id, table_name, record_id, action, new_value, modified_by, reason)
  VALUES (public.current_org_id(), 'auth.users', v_uid, 'RPC',
          jsonb_build_object('action', 'admin_login_email_changed',
                             'old_email', lower(v_cur_email),
                             'new_email', v_new),
          v_uid,
          coalesce(nullif(trim(coalesce(p_reason, '')), ''), 'Administrator changed own login email'));
  RETURN true;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_change_my_login_email(text, text, text) TO authenticated;
