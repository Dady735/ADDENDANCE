# Backup & recovery

## What must be backed up

Everything lives in Supabase PostgreSQL: organizations, employees, attendance,
schedules, salary settings/records, holidays, leaves, audit logs, settings and
the version registry — plus the `employee-apk` storage bucket. Auth users
(`auth.users`) are part of the database backup.

## Logical backup (pg_dump)

Get the connection string from Supabase → Project Settings → Database
(or use the session pooler URI). Then:

```bash
# Full backup (schema + data) of the public schema and auth users
pg_dump "<connection-string>" \
  --schema=public --schema=auth \
  --file="addendance-backup-$(date +%F).sql"

# Compressed custom format (recommended for large data)
pg_dump "<connection-string>" --format=custom \
  --file="addendance-backup-$(date +%F).dump"
```

Notes:
- `--schema=public` covers all 14 application tables. Including `auth`
  preserves login accounts/passwords (identities included).
- Store backups somewhere **outside** Supabase (encrypted drive/object
  storage). The dump contains salary data — treat it as highly sensitive.
- Recommended cadence: daily automated dumps (cron/CI with a scoped DB
  credential stored only in CI secrets), keep at least 7 daily + 4 weekly.

Supabase Pro plans also offer automatic point-in-time backups:
Dashboard → Project Settings → Database → Backups. Prefer enabling both.

## Restore

Into a fresh/empty Supabase project (or a scratch database):

```bash
# Custom-format dump
pg_restore --clean --if-exists --no-owner \
  --dbname="<target-connection-string>" addendance-backup-YYYY-MM-DD.dump

# Plain SQL dump (requires the target extensions; Supabase provides pgcrypto)
psql "<target-connection-string>" < addendance-backup-YYYY-MM-DD.sql
```

After restore:
1. Apply any migrations newer than the backup from `supabase/migrations/`
   (in order) — or simply restore the latest dump, which already includes
   schema changes made up to backup time.
2. Confirm `organizations`, `employees` counts and that an admin can sign in
   with the Admin APK against the restored project (rebuild the APKs with the
   restored project's URL/anon key via `--dart-define`).
3. Re-publish the Employee APK URL in `organization_settings` and
   `app_versions` if the project URL changed.
4. Employee phones keep their local SQLite queues; once the app points at the
   restored backend they will re-sync (idempotent by event UUID — already
   restored events return `DUPLICATE`, nothing is double-created).

## Storage bucket backup

`employee-apk/employee.apk` can be re-downloaded from
Supabase → Storage, or simply rebuilt from source (CI). It is not critical
data.

## Application-update safety

- Installing a newer Admin/Employee APK over the old one **never** deletes
  server data, and the Employee app's SQLite outbox (`attendance_offline.db`
  in app storage) survives in-place updates.
- Do **not** uninstall the Employee app or clear its storage while the
  pending-sync count is > 0 unless those events were already verified in the
  Admin app — unsynced local events exist only on the device.
- Database rollbacks: restore the dump into a *new* project and switch the
  apps' `--dart-define` values, rather than destructively reverting the live
  project.

## Verification drill (quarterly)

Restore the newest dump into a throwaway Supabase project, apply pending
migrations, sign in as admin + one employee, and confirm attendance/salary
rows match production counts before deleting the drill project.
