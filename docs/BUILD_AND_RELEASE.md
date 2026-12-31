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

Release builds are signed with **one stable key** so updates always
install over previous versions. (Before v1.0.2, each CI runner used its
own random debug key, which caused Android's "App not installed"
signature-mismatch error when updating — fixed by the stable-key setup
below. One-time consequence: uninstall a pre-v1.0.2 build once, install
v1.0.2+, and every later update installs over it normally.)

CI signing resolution order:

1. **Repository secrets** (preferred, proper upload key): if
   `SIGNING_KEYSTORE_BASE64`, `SIGNING_STORE_PASSWORD`,
   `SIGNING_KEY_ALIAS`, `SIGNING_KEY_PASSWORD` are set, CI decodes the
   keystore and writes `android/key.properties` in each app.
2. **Stable cached debug keystore**: otherwise CI generates a debug
   keystore once, stores it in the Actions cache
   (`addendance-stable-signing-v1`), and reuses it for every build.
   A weekly `keep-signing-cache-warm.yml` workflow touches the cache
   so GitHub does not evict it (7-day inactivity rule).

To use a real upload key (recommended long-term), generate one with
`keytool -genkeypair -v -keystore upload.p12 -alias addendance -keyalg RSA -keysize 2048 -validity 10000`,
 base64-encode it, and add the four secrets above in
Settings -> Secrets and variables -> Actions. Back up the keystore and
passwords securely — losing them means a one-time reinstall for users.

## Proper signing via secrets (preferred long-term)

1. `keytool -genkey -v -keystore upload-keystore.jks -alias upload -keyalg RSA -keysize 2048 -validity 10000`
2. Create `admin_app/android/key.properties` (and the same for
   `employee_app/`) with `storePassword`, `keyPassword`, `keyAlias`,
   `storeFile` — **never commit** these (already git-ignored).
3. Reference them from `app/build.gradle.kts` (`signingConfigs`) instead of
   the debug config. Back up the keystore + passwords securely; losing them
   means employees cannot update in place.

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
