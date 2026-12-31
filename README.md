# ADDENDANCE — Employee Attendance & Salary Management System

Two separate Android applications sharing one Supabase project:

| App | Application ID | Who uses it |
|---|---|---|
| **Admin APK** (`admin_app/`) | `com.company.attendance.admin` | Administrators only |
| **Employee APK** (`employee_app/`) | `com.company.attendance.employee` | Every employee (one common APK) |

Stack: Flutter / Dart · Supabase (PostgreSQL, Auth, Storage) · SQLite offline
outbox with idempotent auto-sync · Riverpod · Material 3 (light + dark).

> **First use (2 minutes):** install the Admin APK → tap
> **"First-time setup: create organization"** → enter organization name/code +
> admin email/password → log back in → add employees (each gets an Employee ID
> + password) → share the common Employee APK with them. Salary data is
> admin-only and protected by Row Level Security at the database level.

---

## Repository layout

```
admin_app/          Flutter Admin app (com.company.attendance.admin)
employee_app/       Flutter Employee app (com.company.attendance.employee)
shared/             Dart package shared by both apps
                    (Supabase client/config, models, SQLite outbox, sync)
supabase/migrations/  SQL migrations 0001–0008 (schema, RLS, RPCs, fixes)
.github/workflows/  CI: builds both release APKs (.github/workflows/build-apks.yml)
docs/               Security/schema, build & release, backup/recovery,
                    testing report, version/update guide
.env.example        Environment-variable template (no secrets)
```

## How login works

- **Admin:** email + password (Supabase Auth). The first admin is created by
  the one-time `bootstrap_admin` RPC from the Admin app's setup screen.
- **Employee:** **Organization Code + Employee ID + password**. The app calls
  the `employee_login_identifier` RPC which maps `(org code, employee ID)` to
  a deterministic auth email (`<org>.<employee>@attendance.local`); Supabase
  Auth then verifies the password. The Organization Code is the pairing key —
  an employee can never sign in to (or see) another organization's data.
- Only the publishable/anon key is compiled into the APKs (via
  `--dart-define`). **The service-role key is never embedded in either app and
  must never be committed.**

## Attendance rules implemented in the database (not just UI)

- `TIME_IN` / `TIME_OUT` buttons and **Manual Attendance Entry** both go
  through the SECURITY DEFINER RPC `submit_attendance_event`, which:
  - is **idempotent by client-generated event UUID** (safe retries),
  - returns `CONFLICT` instead of overwriting when the server already holds a
    different value for that date; duplicates return `DUPLICATE`,
  - **never requires admin approval** for manual entry (no pending state),
  - enforces the org policy window (default: previous 30 days, no future),
  - stores entered date/time, submission/device/server timestamps and
    `source` (`AUTOMATIC` / `MANUAL` / `ADMIN`),
  - recomputes late/early/working minutes from the schedule **effective on
    that attendance date** (grace period applied; schedule changes are never
    retroactive).
- Offline: every event is written to SQLite first, then synced (immediately
  when online, automatically on reconnect). Device timestamps are preserved;
  server sync time is stored separately. Offline-recorded rows are flagged
  (`is_offline_record`) for the admin.

## Salary & deductions

Centralized in SQL (`calculate_monthly_salary`) — the apps never invent
numbers. Supports monthly/daily/hourly salary, paid holidays/leave, unpaid
leave, absent deductions, **late policies** (none / fixed / per-minute /
**double per-minute** / per-hour, e.g. *20 min × Rs 2 × 2 = Rs 80* after
grace), an independent **early-departure penalty**, optional overtime,
adjustments, and a full per-day deduction breakdown with formula text.
Days before an employee's joining date are never counted as absences.
Employees have **zero** access to salary tables (RLS + RPC guards; verified).

## Security model (summary)

14 tables, org-scoped RLS on every table, role-scoped grants, append-only
audit triggers (`audit_logs` keeps previous/new value, actor, timestamp and
reason for attendance/schedule/salary/holiday/leave changes), admin-only
salary tables, storage bucket `employee-apk` (public read, admin-only write).
Full detail: [docs/DATABASE_AND_SECURITY.md](docs/DATABASE_AND_SECURITY.md).

## Build the APKs

Via GitHub Actions (recommended): push → **Actions → Build Release APKs** →
download the `ADDENDANCE-APKs` artifact; or push a tag `v1.0.0` to also
publish a GitHub Release. Locally:

```bash
flutter build apk --release \
  --dart-define=SUPABASE_URL=https://<project-ref>.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<publishable-or-anon-key> \
  --cd admin_app   # run inside each app folder
```

See [docs/BUILD_AND_RELEASE.md](docs/BUILD_AND_RELEASE.md) for toolchain,
Gradle wrapper generation, signing, versioning and update instructions.

## Database backup & recovery

Logical backup commands, restore steps and update-safety notes:
[docs/BACKUP_AND_RECOVERY.md](docs/BACKUP_AND_RECOVERY.md). App updates never
touch attendance data; offline SQLite queues survive upgrades.

## Testing

The 25 mandatory cases were executed against the live database (RPC/RLS/
payroll level) on 2026-12-31; device-level cases are tracked honestly in
[docs/TESTING_REPORT.md](docs/TESTING_REPORT.md).

## Configuration

Copy [.env.example](.env.example) for local reference. Real builds pass the
same values with `--dart-define` (CI uses repository variables
`SUPABASE_URL` / `SUPABASE_ANON_KEY`). Never commit real secrets.

## Deliverables status

| Deliverable | Status |
|---|---|
| Supabase schema + RLS + RPCs (migrations 0001–0008) | ✅ Applied & smoke-tested on the connected project |
| Admin Flutter source | ✅ In this repo; CI build verifies |
| Employee Flutter source | ✅ In this repo; CI build verifies |
| Admin APK / Employee APK | ✅ Built by CI (run 52918093154), attached to GitHub Release `v1.0.0` — on-device install not tested (no device in sandbox; see testing report) |
| Docs (schema/security, build, backup, versions, testing) | ✅ In `docs/` |
