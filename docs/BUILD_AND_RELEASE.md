# Build, release & update guide

## Toolchain

- Flutter **3.24.5** (stable) / Dart 3.5 — CI pins this exact version.
- Java **17** (Temurin), Android Gradle Plugin 8.3.2, Kotlin 1.9.24, Gradle 8.7.
- Android SDK (CI runners provide it; locally install via Android Studio or
  the command-line tools and set `ANDROID_HOME`).

## Configuration (environment only — no hardcoded secrets)

```bash
# values are the Publishable (sb_publishable_…) or legacy Anon key from
# Supabase → Settings → API. NEVER the service-role key.
export SUPABASE_URL=https://axgftzwnsfdhhvppwpse.supabase.co
export SUPABASE_ANON_KEY=<publishable-or-anon-key>
```

## Build locally

The repo's `android/` projects intentionally do not commit the Gradle
wrapper binary. Generate it once per app (requires a local Gradle ≥ 8.3):

```bash
cd admin_app/android && gradle wrapper --gradle-version 8.7 --distribution-type all
cd ../.. 
cd employee_app/android && gradle wrapper --gradle-version 8.7 --distribution-type all
cd ../..

# Admin APK  (com.company.attendance.admin)
cd admin_app
flutter pub get
flutter build apk --release \
  --dart-define=SUPABASE_URL=$SUPABASE_URL \
  --dart-define=SUPABASE_ANON_KEY=$SUPABASE_ANON_KEY
# → build/app/outputs/flutter-apk/app-release.apk

# Employee APK  (com.company.attendance.employee) — same commands in employee_app/
```

## Build via GitHub Actions (recommended, used for the delivered APKs)

Workflow: `.github/workflows/build-apks.yml`

- Manual: **Actions → Build Release APKs → Run workflow** → download the
  `ADDENDANCE-APKs` artifact (contains both APKs).
- Release: push a tag like `v1.0.0` → APKs are also attached to a GitHub
  Release with a direct download URL you can share with employees.
- Optional repository variables (`Settings → Secrets and variables →
  Variables`): `SUPABASE_URL`, `SUPABASE_ANON_KEY`. The workflow falls back
  to the connected project's URL + publishable key.

Release builds are signed with **one stable release key** so updates
always install over previous versions.

**Since v1.0.6 the stable key is committed in `signing/`**
(`signing/release.p12` + `signing/key.properties`; purposely un-ignored
in `.gitignore` for exactly these two paths). CI copies
`signing/key.properties` into each app's `android/` and builds with it.
After building, CI verifies every APK's signing certificate SHA-256
against the pinned `EXPECTED_SIGNING_SHA256` workflow value and **fails
the build on any mismatch** — a signature drift can never be published
silently.

Why not the previous Actions-cache debug keystore? Cache entries are
branch-scoped and expire after 7 days without access; whenever CI
regenerated the keystore, the new signature made Android refuse the
update with "App not installed" on phones that already had the app.
That cache mechanism (and the `SIGNING_*` secrets path) was removed in
v1.0.6.

One-time consequence of the v1.0.6 key unification: phones with a
pre-v1.0.6 build must uninstall the old app ONCE, then install v1.0.6;
every later update (all signed with the committed key) installs over
it normally. Server-side data is unaffected by uninstall/reinstall;
only unsynced local outbox entries would be lost, so sync first when
online.

Security note: this repository is public, so treat the committed key as
public. Only ever distribute APKs from this repository's official
GitHub Releases, and never install ADDENDANCE APKs from other sources.

## Publishing a new Employee APK version

1. Bump `version:` in `employee_app/pubspec.yaml` (e.g. `1.0.1+2` — the part
   after `+` is the Android versionCode the app compares).
2. Build (CI or local) → `ADDENDANCE-Employee.apk`.
3. Either:
   - open the **Admin app → Employee APK & Settings → Upload New Employee APK**
     (uploads to the Supabase Storage `employee-apk` bucket and publishes
     the public URL), or
   - attach the APK to a GitHub Release and paste its URL into
     **Employee APK URL**, then Save Settings.
4. Optionally register the version in `app_versions`
   (`app_type='employee', version_name, version_code, apk_url, release_notes`)
   via SQL — the Employee app shows an update dialog when the published
   `version_code` exceeds the installed one.
5. Tell employees to install the new APK **over** the old one. Offline
   attendance queued in SQLite is preserved across updates and syncs after.

## Admin APK updates

Same flow: bump `admin_app` version, rebuild, distribute the file directly.
The Admin app shows the latest registered admin version on its APK screen.

## Install testing

```bash
adb install -r ADDENDANCE-Admin.apk
adb install -r ADDENDANCE-Employee.apk
adb shell dumpsys package com.company.attendance.admin | grep -E "versionName|versionCode"
```

Verify with `aapt dump badging` if available. The Employee APK contains no
employee credentials and works for every employee of the organization.
