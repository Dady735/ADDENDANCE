# Database schema & security

Connected project: **Mettwear Testing** (`axgftzwnsfdhhvppwpse`, PostgreSQL 17).
The project previously contained only the built-in `auth`/`storage` schemas and
one Google-OAuth user (`tabishkhan6297@gmail.com`), which was preserved
untouched. All application tables live in `public` and were created by
migrations 0001–0016 in `supabase/migrations/`.

## Tables (14)

| Table | Purpose |
|---|---|
| `organizations` | One row per organization; unique `code` = employee pairing code |
| `profiles` | Auth user ↔ organization + role (`admin`/`employee`); one admin per org |
| `employees` | Employee records; unique `(organization_id, employee_code)` |
| `work_schedules` | Effective-dated per-employee (or org-default) shifts, grace minutes, weekly offs |
| `attendance` | One row per employee per date (unique); times, status, `source`, late/early/working minutes, offline/device/submitted/synced timestamps |
| `attendance_events` | Idempotency ledger — client UUID primary key, event type, device + server timestamps |
| `salary_settings` | Effective-dated salary type/amounts + late & early-departure policies, paid holiday/leave flags, overtime |
| `salary_deductions` | Itemized deduction rows with `formula_text` + JSON breakdown |
| `holidays` | One-time / employee-specific holidays, paid flag |
| `leaves` | Approved leave ranges (paid/unpaid/sick/casual) |
| `salary_records` | Monthly payroll result + breakdown JSON; `locked` protects finalized months |
| `audit_logs` | Append-only previous/new values, actor, timestamp, reason |
| `organization_settings` | Timezone, currency, manual-entry window, published APK URL/versions |
| `app_versions` | Admin/Employee APK version registry (version code, notes, APK URL) |

## Key functions (RPCs, all SECURITY DEFINER where required)

- `bootstrap_admin(...)` — one-time org + first admin creation (refuses when an
  org exists). Granted to `anon` only until first use; **run first-time setup
  immediately after deploying migrations** (see hardening note below).
- `employee_login_identifier(org, employee)` — resolves the employee login
  mapping without exposing credentials.
- `admin_create_employee / admin_update_employee / admin_reset_employee_password`
- `admin_upsert_work_schedule`, `admin_upsert_salary_settings` (effective-dated)
- `submit_attendance_event(...)` — idempotent TIME_IN/TIME_OUT/MANUAL_ENTRY
  sync; returns `APPLIED` / `DUPLICATE` / `CONFLICT`.
- `admin_edit_attendance` (reason required, audited), `admin_mark_holiday`,
  `admin_mark_absent`, `admin_mark_leave`
- `calculate_monthly_salary(employee, month)` — centralized payroll.
- `admin_dashboard_stats(date)` — dashboard aggregates from real rows.
- Helpers: `is_admin`, `current_org_id`, `current_employee_id`,
  `resolve_schedule`, `resolve_salary_settings` (as-of-date),
  `compute_attendance_metrics`, `compute_penalty`, `penalty_formula_text`.

## Row Level Security

RLS is enabled on **all 14 tables**. Grants are role-scoped:

- **Employees** can read only: own `employees` row, own `attendance` /
  `attendance_events`, own `leaves`, own/ org-null `work_schedules` and
  `holidays`, own org's `organization_settings`. They can only *create*
  attendance through the RPC (no direct table writes needed by the app).
- **Employees have no policy and no salary-table access**
  (`salary_settings`, `salary_deductions`, `salary_records` are admin-only;
  verified: employee session sees 0 rows and salary RPCs raise
  "Administrator access required").
- **Admins** are scoped to their own `organization_id` on every table.
- Cross-organization access is impossible: every policy starts from
  `current_org_id()` derived from the caller's profile.
- `audit_logs` select is admin-only. `app_versions` select is available to
  authenticated users (version checks happen after login).

Verified 2026-12-31 with a temporary organization (TEST01, created and then
fully deleted): an EMP002 session saw only its own employee row and its own
attendance, and zero salary rows/settings.

## Auth notes

- Auth emails are deterministic: `<org_code>.<employee_code>@attendance.local`
  (lower-cased, sanitized). Passwords are bcrypt (`extensions.crypt`).
- Migration 0006 adds `auth.identities` email rows (trigger + backfill) so
  email/password sign-in behaves exactly like dashboard-created users.
- `mailer_autoconfirm` is off on this project, but admin-created accounts are
  inserted with `email_confirmed_at = now()`, so no confirmation email is
  needed for employees.
- The **service-role key is never used by the apps** and must never be
  committed or compiled in. All app access goes through anon/publishable key +
  user JWT + RLS.

## Storage

Bucket `employee-apk` (public read for downloads; INSERT/UPDATE/DELETE only
for organization admins via `public.is_admin()`), 50 MB limit, APK MIME types.

## Hardening recommendations

1. Run first-time setup (Admin APK → Create Organization) immediately; until
   then `bootstrap_admin` is callable by an unauthenticated caller by design
   (it self-disables once an organization exists).
2. Consider disabling public sign-ups in Supabase Auth settings
   (Authentication → Providers → Email → "Allow new users to sign up") since
   accounts are admin-provisioned.
3. For production signing, configure a proper Android upload keystore
   (see BUILD_AND_RELEASE.md) and back it up securely.
4. Enable Supabase automatic backups (Pro plan) in addition to the logical
   dump procedure in BACKUP_AND_RECOVERY.md.

## Migration history

| # | File | Notes |
|---|---|---|
| 0001 | `20261231000001_initial_schema.sql` | 14 tables, constraints, indexes |
| 0002 | `20261231000002_functions_helpers.sql` | Role helpers, audit trigger, metrics/penalty helpers |
| 0003 | `20261231000003_rls_policies.sql` | RLS enablement + policies/grants |
| 0004 | `20261231000004_rpc_functions.sql` | All SECURITY DEFINER RPCs |
| 0005 | `20261231000005_storage_apk_distribution.sql` | `employee-apk` bucket + version seed rows |
| 0006 | `20261231000006_email_identities.sql` | `auth.identities` trigger + backfill |
| 0007 | `20261231000007_fix_attendance_metrics_and_sync.sql` | Fix: timezone-safe late/early math; fix: FOUND handling that dropped first TIME_IN inserts |
| 0008 | `20261231000008_fix_salary_calculation.sql` | Fix: payroll loop starts at joining date; settings resolved as-of day/period-end |
| 0009 | `20261231000009_fix_auth_user_token_columns.sql` | Fix: GoTrue login 500 (`Database error querying schema`) for SQL-created users — backfills NULL token columns to `''` + BEFORE INSERT trigger so RPC-created accounts are Auth-compatible |
| 0010 | `20261231000010_manual_optional_times_and_editing.sql` | Manual entry Time In/Time Out independent (either alone or both; early-departure computable from Time Out alone); employee self-edit/delete of own MANUAL records (`employee_edit_own_manual_attendance`, `employee_delete_own_manual_attendance`, AUTOMATIC records stay admin-only); `admin_edit_attendance` gains `p_clear_time_in`/`p_clear_time_out`; editable holidays (`admin_update_holiday`/`admin_delete_holiday` with attendance-row cleanup). All changes audit-logged |
| 0011 | `20261231000011_editable_organization.sql` | `admin_update_organization` RPC: admin can edit organization name, code (atomically remaps every employee's deterministic login email in auth.users/identities/profiles), timezone, currency, manual-entry window and future-entry flag. Admin-login required; NULL parameter = keep current value |
| 0012 | `20261231000012_employee_id_email_edit.sql` | `admin_update_employee` now remaps the deterministic login email (auth.users / auth.identities / profiles) atomically when the Employee ID changes — previously the ID could be edited but the login email stayed behind, breaking login. Same signature as 0004 (old app builds keep working); admin-only; audit-logged |
| 0013 | `20261231000013_admin_login_email_change.sql` | `admin_change_my_login_email`: signed-in admin changes own login email (current-password verified via bcrypt crypt check; validated + uniqueness-checked; remaps auth.users/identities/profiles atomically; audit-logged) |
| 0014 | `20261231000014_employee_month_summary.sql` | `get_employee_month_summary`: read-only replica of the 0008 salary calculation (no writes) returning base salary, present/absent/paid+unpaid leave, total late/early minutes + days, deduction breakdown (late/early/absent), overtime, adjustments and final payable — powers the simple Profile-tab Salary Summary |
| 0015 | `20261231000015_my_month_summary.sql` | Refactor: shared `compute_month_summary` (internal, execute revoked) + admin wrapper `get_employee_month_summary` (unchanged) + new `get_my_month_summary` so a signed-in employee sees their own Salary/Late/Leave/Cut/Final summary in the Employee app |
| 0016 | `20261231000016_admin_add_delete_attendance.sql` | `admin_add_attendance` (dashboard Add Entry: upsert by org+employee+date using compute_attendance_metrics, source ADMIN) + `admin_delete_attendance`; both admin-only, audit-logged |
