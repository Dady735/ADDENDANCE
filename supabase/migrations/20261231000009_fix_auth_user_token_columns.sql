-- ============================================================================
-- ADDENDANCE — Migration 0009: Fix GoTrue login 500 for SQL-created users
-- Root cause (proven by A/B login test, 2026-12-31):
--   bootstrap_admin / admin_create_employee insert into auth.users directly
--   via SQL. Four string columns were left NULL:
--     confirmation_token, recovery_token, email_change_token_new, email_change
--   Users created by Supabase Auth itself always store '' (empty string)
--   there. When GoTrue (Go) loads a user whose token fields are NULL it
--   fails to scan the row and returns:
--     500 {"code":"unexpected_failure","msg":"Database error querying schema"}
--   for EVERY password sign-in of that account — regardless of password
--   correctness. Accounts bootstrapped over a pre-existing GoTrue-created
--   user (empty strings already present) were unaffected.
-- Fix:
--   1. Backfill NULL -> '' for existing rows.
--   2. BEFORE INSERT trigger defaulting those columns to '' so future
--      SQL-created users (incl. the RPCs) are always GoTrue-compatible.
-- ============================================================================

UPDATE auth.users
SET confirmation_token = COALESCE(confirmation_token, ''),
    recovery_token = COALESCE(recovery_token, ''),
    email_change_token_new = COALESCE(email_change_token_new, ''),
    email_change = COALESCE(email_change, '')
WHERE confirmation_token IS NULL
   OR recovery_token IS NULL
   OR email_change_token_new IS NULL
   OR email_change IS NULL;

CREATE OR REPLACE FUNCTION public.fill_auth_user_token_defaults()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = auth, public
AS $$
BEGIN
  NEW.confirmation_token := COALESCE(NEW.confirmation_token, '');
  NEW.recovery_token := COALESCE(NEW.recovery_token, '');
  NEW.email_change_token_new := COALESCE(NEW.email_change_token_new, '');
  NEW.email_change := COALESCE(NEW.email_change, '');
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_auth_users_token_defaults ON auth.users;
CREATE TRIGGER trg_auth_users_token_defaults
BEFORE INSERT ON auth.users
FOR EACH ROW EXECUTE FUNCTION public.fill_auth_user_token_defaults();

REVOKE ALL ON FUNCTION public.fill_auth_user_token_defaults() FROM PUBLIC;
