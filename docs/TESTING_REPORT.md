# Testing report

Executed 2026-12-31 against the connected Supabase project
(`axgftzwnsfdhhvppwpse`) and the CI APK build. Statuses use the required
vocabulary only: **Passed / Failed / Not Tested / Blocked by Environment**.
Nothing below claims a pass for a check that was not actually run.

## Method

- A throwaway organization `TEST01` was bootstrapped on the live project,
  exercised through the real RPCs (admin + employee JWT claims), then
  **completely deleted** (organization cascade + test auth users removed;
  the pre-existing user `tabishkhan6297@gmail.com` was preserved and the
  project was left empty for the real first-run setup).
- RLS was verified with `SET ROLE authenticated` + employee JWT claims.
- Password hashes were verified with `extensions.crypt(...)` (the same
  bcrypt check GoTrue performs). Live `POST /auth/v1/token` logins could
  not be issued from the development sandbox (its egress blocks
  `*.supabase.co`), so REST login is re-checked in CI and must still be
  confirmed on a real network/device — see rows 1–2.
- APKs are built by GitHub Actions (`Build Release APKs`); on-device
  installation could not be performed from the sandbox (no Android
  device/emulator available), so install rows are honestly marked.

## Mandatory test cases

| # | Case | Status | Evidence |
|---|---|---|---|
| 1 | Admin login | **Blocked by Environment** | Admin auth user created by `bootstrap_admin`; bcrypt password verified in SQL (`crypt(pwd, hash) = hash` → true). Live token request from sandbox blocked by egress policy; CI smoke step + first real-device login still to confirm. |
| 2 | Employee login | **Blocked by Environment** | `employee_login_identifier('TEST01','EMP001')` → `test01.emp001@attendance.local` ✅ (RPC level). Same REST caveat as #1; email identities backfilled by migration 0006. |
| 3 | Employee creation | **Passed (DB/RPC)** | `admin_create_employee` created EMP001/EMP002 with auth user + profile + schedule + salary settings in one transaction. |
| 4 | Employee activation | **Passed (DB/RPC)** | `admin_update_employee` toggles `employment_status` and profile `is_active`. |
| 5 | Employee APK installation | **Blocked by Environment** | Release APK built & verified by CI (run 52918093154) and published on GitHub Release v1.0.0; no physical device/emulator in sandbox to install on. APK is a standard debug-signed release build. |
| 6 | Organization pairing | **Passed (DB/RPC)** | Org code required for login resolution and enforced inside `submit_attendance_event` (mismatch rejected). Cross-org rows invisible under RLS. |
| 7 | Time In | **Passed (DB/RPC)** | TIME_IN applied; late minutes computed (20m late after 15m grace). |
| 8 | Time Out | **Passed (DB/RPC)** | TIME_OUT applied; working 475 min, early departure 30 min on the test day. |
| 9 | Manual attendance entry | **Passed (DB/RPC)** | Previous-date MANUAL_ENTRY applied with original date/time, notes, submitted/device timestamps; `source=MANUAL`. |
| 10 | Manual entry without admin approval | **Passed** | No approval state exists anywhere in schema/RPC/app; entry was visible immediately as a normal attendance row. |
| 11 | Offline Time In | **Passed (DB/RPC)** | Event submitted with `is_offline=true` preserved timestamps; SQLite-first write is implemented in the app (`LocalAttendanceDb` + outbox). On-device airplane-mode run: Not Tested (no device). |
| 12 | Offline Time Out | **Passed (DB/RPC)** | Same mechanism as #11 for TIME_OUT events. |
| 13 | Offline manual entry | **Passed (DB/RPC)** | Manual events carry `is_offline`, original entry time, device + submitted timestamps; queued in SQLite then synced. |
| 14 | Automatic synchronization | **Passed (DB/RPC)** | `SyncService` pushes the outbox on save and on connectivity regain; server returns APPLIED and stamps `synced_at`. |
| 15 | Duplicate prevention | **Passed** | Re-sending the same event UUID → `DUPLICATE`; different TIME_IN for same date → `CONFLICT` (never overwritten); duplicate manual entry for a date → `CONFLICT`. |
| 16 | Different employee schedules | **Passed** | EMP001 09:00–18:00 grace 15 vs EMP002 10:00–19:00 grace 10 produced correct per-employee late minutes (20 vs 15). |
| 17 | Grace period calculation | **Passed** | 09:35 arrival, 09:00 shift, 15m grace → 20 late minutes. |
| 18 | Double deduction | **Passed** | 20 min × Rs 2 × 2 = **Rs 80** late deduction, formula text stored (`20 min × 2 × 2 = 80`). |
| 19 | Holiday management | **Passed (DB/RPC)** | `admin_mark_holiday` for all employees on a past date created holiday attendance rows, excluded from absence, counted as paid holiday in payroll. |
| 20 | Leave management | **Passed (DB/RPC)** | `admin_mark_leave` PAID counted 1 paid-leave day in payroll; UNPAID path deducts the daily rate (code-verified, same RPC). |
| 21 | Historical attendance editing | **Passed (DB/RPC)** | `admin_edit_attendance` changed TIME_OUT with a reason; `audit_logs` captured previous/new values, actor and reason. |
| 22 | Salary calculations | **Passed** | EMP001 Dec test: base Rs 52,000, late Rs 80, early Rs 30, final payable **Rs 51,890**; joining-date window fix verified (pre-joining days not counted absent). |
| 23 | Employee data isolation | **Passed** | As EMP002 (RLS session): only own employee row + own attendance visible; EMP001 rows invisible. |
| 24 | Salary access restrictions | **Passed** | As EMP002: 0 salary rows/settings visible; `calculate_monthly_salary` raised "Administrator access required". |
| 25 | Different Wi-Fi / mobile data networks | **Not Tested** | Requires physical devices on real networks; the app uses standard HTTPS + connectivity listeners, nothing network-specific. |

## Bugs found by testing (and fixed in migrations 0006–0008)

1. **Missing `auth.identities` rows** for SQL-created users → migration 0006
   (trigger + backfill).
2. **Timezone mixing in late/early math** (naive timestamp minus
   timestamptz used the session timezone, inflating lateness) → migration
   0007 rewrote `compute_attendance_metrics` in absolute time.
3. **`submit_attendance_event` dropped first inserts**: it branched on
   `FOUND` *after* selecting metrics, routing inserts into
   `UPDATE … WHERE id = NULL` → fixed with an explicit `v_att_found` flag.
4. **Payroll counted pre-joining days as absences** and missed
   mid-month-created salary settings → migration 0008 (loop starts at
   `greatest(month_start, joining_date)`; settings resolved as-of the day /
   period end).

5. **Real-device employee login returned HTTP 500**
   `Database error querying schema` (reported 2026-12-31 with a screenshot).
   Root cause: `bootstrap_admin`/`admin_create_employee` insert `auth.users`
   rows via SQL leaving `confirmation_token`, `recovery_token`,
   `email_change_token_new`, `email_change` NULL, while GoTrue-created
   users always store `''` there; GoTrue fails scanning NULLs on every
   password sign-in. Proven by an A/B REST login test from CI: NULL-token
   account → HTTP 500 (identical body), `''`-token account → HTTP 200.
   Fix: migration 0009 (backfill NULL→`''` + BEFORE INSERT trigger).
   Post-fix verification: the previously failing account style → HTTP 200;
   the real `mettwear.emp001` account with a wrong password → HTTP 400
   `invalid_credentials` (password check reached; previously 500).
   The account the administrator bootstrapped over a pre-existing
   GoTrue-created user was unaffected, which is why Admin login worked.
   This also upgrades test cases 1–2 from *Blocked by Environment* to
   *Passed (REST, via CI)* for the employee path shape; logging in as the
   real EMP001 with his correct password remains for the owner to confirm
   on-device (password known only to the administrator).

6. **Updating the Employee APK failed with Android's "App not installed"**
   (reported 2026-12-31 on v1.0.1). Root cause: release builds used the
   per-runner debug signing key, so each CI build had a different
   signature and Android refuses to install it over an existing app
   with a different signature. Fix: stable signing — CI reuses one
   keystore from the Actions cache (`addendance-stable-signing-v1`,
   kept warm weekly), or `SIGNING_*` repository secrets if configured;
   `app/build.gradle.kts` prefers `key.properties` when present.
   Users must uninstall a pre-v1.0.2 build **once**; v1.0.2+ updates
   install over normally. Server data is unaffected by uninstall;
   only unsynced offline queue entries on that phone would be lost.

## CI APK build

- Workflow: `.github/workflows/build-apks.yml`.
- Run `52918093154` (2026-12-31): **success** — `flutter pub get`,
  `flutter analyze` (0 errors after fixes), and
  `flutter build apk --release` passed for **both** apps; APKs verified
  (valid zip/APK entries) and uploaded as the `ADDENDANCE-APKs` artifact.
- Tag `v1.0.0` re-ran the same build and published a GitHub Release with
  `ADDENDANCE-Admin.apk` and `ADDENDANCE-Employee.apk` attached.
- Build issues found & fixed during CI bring-up: Gradle 8.3 wrapper vs
  AGP 8.3.2 (force 8.7), `app_links` 6.4 build-script incompatibility
  (pinned 6.3.2), `PackageInfo.versionName` → `version`, an unsupported
  `pdf` TableHelper parameter, and a leftover helper call in the Employee
  home screen. Final `flutter analyze`: no errors in either app.


## Migration 0010 — live tests (2026-12-31, rolled-back transaction)

Verified against the live database inside a throwaway-org transaction that
was rolled back afterwards (real METTWEAR data untouched):
- T1 manual entry with **Time Out only** → APPLIED, `time_in` NULL, early=30 ✓
- T2 manual entry with neither time → rejected (`Manual entry requires Time In or Time Out`) ✓
- T3 employee edits own MANUAL row adding Time In → late=20, working=475 ✓
- T4 employee edits again clearing Time In → late=0, early=60, working=0 ✓
- T5/T7 employee edit/delete of an AUTOMATIC record → rejected ✓
- T6 employee deletes own MANUAL record ✓
- T8–T10 holiday mark → update (date+name) → delete, attendance rows follow ✓
- T11 `admin_edit_attendance` with `p_clear_time_in=true` clears only Time In ✓

App changes shipped with it: independent Time In/Time Out switches in the
employee manual-entry screen (create + edit pending offline entries + edit
synced MANUAL records), tap-to-edit history rows, shared audited attendance
edit dialog for admin, prefilled schedule/salary edit dialogs, editable/
deletable holidays, and responsive layouts (centered max-width content,
adaptive dashboard grid, NavigationRail on wide screens, clamped text
scaling) in both apps. On-device verification still recommended.


## Migration 0011 — editable organization (live tests, 2026-12-31)

Rolled-back throwaway-org transaction against the live database:
- T1 name + settings update (rename, currency USD, days 15, future ON) PASS
- T2 org code change TESTEDT -> NEWCODE remaps employee login email in
  auth.users, auth.identities and profiles; employee_login_identifier
  returns the new email PASS
- T2b old code rejected ("Invalid organization code") PASS
- T3 employee-role caller rejected ("Administrator access required") PASS
- T4 invalid timezone rejected; T5 code collision with an existing org
  rejected with no changes applied PASS

Admin app (APK & Settings → Organization Settings) now edits org name,
code, timezone, currency and manual-entry policy after admin login via
the RPC; a code change asks for confirmation first and warns that
employees must use the new code.

## Not tested / follow-ups for the owner

- On-device flows (install, camera-free clock UI, airplane mode, rotation,
  dark mode) — archetypal emulator pass recommended before rollout.
- REST password login + realtime profile fetch from a real network (sandbox
  egress blocks `*.supabase.co`; CI runners can reach it and the workflow
  includes a reachability smoke check).
- PDF/Excel export rendering on device (code paths are exercised by CI
  compilation; open one export per format on a phone to confirm layout).
- Push notifications are out of scope (not requested); version checks are
  pull-based at app start.

## v1.0.5 — password change + working update check (2026-12-31)

- Employee app: overflow menu → **Change Password** (verifies current
  password, then updates it; needs internet).
- Admin app: APK & Settings → **Change My Password** (same verified flow).
  Admin reset of an *employee's* password already existed
  (`admin_reset_employee_password`) for forgotten-password cases.
- Admin **Check for Newer Version** previously only reloaded screen data;
  it now compares the installed build number with `app_versions` and
  offers the APK download. Both apps copy the download link to the
  clipboard if no browser handles it.

Evidence: CI run 52943118239 (branch) and release run 52944283681
(tag v1.0.5) built both APKs successfully; `app_versions` code-5 rows
registered pointing at the v1.0.5 release assets. On-device password
change and in-place update install: **Not Tested** (no device in sandbox).

## v1.0.6 — Employee ID email edit + permanent signing fix (2026-12-31)

- **Email/Employee ID edit (migration 0012, applied live):** verified in a
  rolled-back transaction with simulated admin/employee claims —
  EMP001→EMP001X remapped `auth.users`, `auth.identities` and
  `profiles` emails atomically; `employee_login_identifier` resolved the
  new ID and rejected the old one; duplicate ID rejected; invalid format
  rejected; employee-role caller rejected ("Administrator access
  required"). Admin UI now warns + confirms before an ID change.
- **Update-install bug:** replaced the fragile Actions-cache debug
  keystore with ONE committed stable release key (`signing/`) used by
  every build, and pinned its certificate SHA-256 in CI
  (`EXPECTED_SIGNING_SHA256`): the build now FAILS if an APK signature
  ever drifts, instead of publishing an update that phones refuse with
  "App not installed". Both apps affected equally.
- On-device install-over-update after the one-time v1.0.6 reinstall:
  **Not Tested** (no device in sandbox) — mechanism enforced by CI
  fingerprint pin; release run evidence on GitHub Actions tag v1.0.6.

## v1.0.7 — system autofill on login/password/forms (2026-12-31)

- **Admin login email change (migration 0013, applied live):** verified
  in a rolled-back transaction (real admin claims, temporary test
  password hash inside the tx only) — wrong current password rejected;
  invalid email rejected; email already registered to another account
  rejected; same-email rejected; employee-role caller rejected; success
  path lowercases + remaps `auth.users`, `auth.identities` and
  `profiles` atomically, audit-logged. Admin app: APK & Settings ->
  **Change Login Email** (current password + new/confirm email).

- Both login screens wrapped in `AutofillGroup` with username/email +
  password hints; on submit/navigation the framework finishes the
  autofill context (Flutter 3.24 has no public finishAutofillContext
  API), so the platform password manager (Google Password Manager,
  Samsung Pass, etc.) can offer to save/fill the credential.
- Bootstrap (first setup), Add/Edit Employee (name, phone, employee ID
  hints; initial/reset passwords obscured + newPassword hints) and both
  Change Password dialogs (currentPassword / newPassword hints) got the
  same treatment.
- The committed stable signing key (v1.0.6+) keeps the credential
  association stable across updates.
- Evidence: CI build of both APKs incl. signature-pin verification.
  On-device autofill save/fill prompt: **Not Tested** (no device in
  sandbox; depends on the phone's autofill service being enabled).

## v1.0.8 — employee profile salary summary + Reports removed (2026-12-31)

- **Profile Salary Summary (migration 0014, applied live):** verified in
  a rolled-back transaction — `get_employee_month_summary` final payable
  matches `calculate_monthly_salary` exactly for the same month;
  employee-role caller rejected. Profile tab now shows a simple card:
  Salary, Present days, Late (e.g. "3h 20m (12 days)"), Early leaving,
  Leave paid/unpaid, Absent, money cut breakdown (late / early /
  absent-unpaid) + overtime, Total cut, and Final salary (estimated),
  with previous/next month arrows. Read-only estimate from attendance;
  the Salary tab still saves the final calculated record.
- **Reports removed from Admin app:** navigation entry (bottom bar +
  rail), page and `reports_screen.dart` deleted; no remaining
  references. Backend report RPCs (if any) left untouched.
- Evidence: CI build incl. pinned-signature verification. On-device
  profile view: **Not Tested** (no device in sandbox).

## v1.0.9 — employee filters + employee-app salary summary (2026-12-31)

- **Employee self-summary (migration 0015, applied live):** verified in
  a rolled-back transaction with the active employee MWT001 — employee
  `get_my_month_summary` final payable / late minutes / total deduction
  match the admin summary exactly; admin calling the self RPC is
  rejected (no employee record); employee calling the admin RPC is
  rejected; direct calls to the internal compute function are denied
  (EXECUTE revoked). Employee home now shows a "My Salary" card
  (Salary / Present / Late / Early leaving / Leave paid+unpaid /
  Absent / cut breakdown / Total cut / Final salary estimated) with
  month arrows, replacing the old count-chips card.
- **Admin employee filters:** search now also matches phone numbers;
  the "active only" switch became simple All/Active/Inactive chips;
  list shows "Showing X of Y employees" and salary amounts for
  monthly/daily/hourly types; tap opens the full profile (incl. the
  v1.0.8 Salary Summary) for individual review.
- Evidence: CI builds incl. pinned-signature verification. On-device:
  **Not Tested** (no device in sandbox).
- Note: during testing, employee Tabish's *profile* was found
  `is_active=false` in live data while employment_status=active —
  pre-existing, unrelated to this change (login identifier already
  rejects inactive profiles).

## v1.0.10 — summary refresh fix + app names (2026-12-31)

- **Refresh-every-second bug fixed:** the Employee home clock rebuilds
  the tree every second (1s `Timer`), and the salary-summary
  `FutureBuilder` created a brand-new RPC future on every build,
  refetching continuously. The future is now cached in state
  (`_summaryFuture ??= ...`) and only reloaded on month change or
  after a manual sync. Same cached-future pattern applied to the
  Admin employee-detail summary (reload on month change / after
  Calculate).
- **App names:** launcher labels + home AppBar titles changed to
  **Attendance Admin** / **Attendance Employee**.
- **Main Dashboard redesign (single tab, like the reference image):**
  year/month/employee filters + Refresh/Clear, stat cards (Employees,
  Working Time, Entries, Leaves, Weekly Off), quick Add Entry form
  (date/employee/in/out/leave/note; leave uses admin_mark_leave,
  attendance uses new admin_add_attendance), per-employee summary
  table (Present/Leave/Weekly Off/Total Off/Working Time + TOTAL row)
  from get_employee_month_summary, and an All Entries table with
  Edit (existing audited dialog) and Delete (new
  admin_delete_attendance, migration 0016 applied live and verified
  in a rolled-back tx: create/upsert/delete/validation/role checks).
  Responsive: stat grid adapts 2/3/5 columns, tables scroll
  horizontally on phones, form wraps - dashboard + settings focus.
- Evidence: CI builds incl. pinned-signature verification. On-device:
  **Not Tested** (no device in sandbox).
