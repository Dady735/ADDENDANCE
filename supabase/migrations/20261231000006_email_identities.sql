-- ============================================================================
-- ADDENDANCE — Migration 0006: Ensure email/password auth identities exist
-- GoTrue expects an auth.identities row for email-provider users. Accounts
-- created by bootstrap_admin / admin_create_employee (direct auth.users
-- inserts) get one via this trigger, including a backfill for existing rows.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.ensure_email_identity()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = auth, public, extensions
AS $$
BEGIN
  IF NEW.email IS NOT NULL THEN
    INSERT INTO auth.identities (id, provider_id, user_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
    VALUES (
      extensions.uuid_generate_v4(),
      NEW.id::text,
      NEW.id,
      jsonb_build_object(
        'sub', NEW.id::text,
        'email', NEW.email,
        'email_verified', NEW.email_confirmed_at IS NOT NULL,
        'phone_verified', false
      ),
      'email',
      NULL,
      now(),
      now()
    )
    ON CONFLICT (provider, provider_id) DO NOTHING;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_auth_users_email_identity ON auth.users;
CREATE TRIGGER trg_auth_users_email_identity
AFTER INSERT ON auth.users
FOR EACH ROW EXECUTE FUNCTION public.ensure_email_identity();

-- Backfill for accounts created before this migration (e.g. bootstrapped admin)
INSERT INTO auth.identities (id, provider_id, user_id, identity_data, provider, created_at, updated_at)
SELECT extensions.uuid_generate_v4(), u.id::text, u.id,
  jsonb_build_object('sub', u.id::text, 'email', u.email,
    'email_verified', u.email_confirmed_at IS NOT NULL, 'phone_verified', false),
  'email', now(), now()
FROM auth.users u
WHERE u.email IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM auth.identities i WHERE i.provider = 'email' AND i.provider_id = u.id::text)
ON CONFLICT (provider, provider_id) DO NOTHING;

REVOKE ALL ON FUNCTION public.ensure_email_identity() FROM PUBLIC;
