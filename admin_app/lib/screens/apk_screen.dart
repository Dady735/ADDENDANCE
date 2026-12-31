import 'package:attendance_shared/attendance_shared.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../providers.dart';

/// Employee APK distribution + organization settings + audit log.
/// The Employee APK is one common build for every employee (no embedded
/// credentials). The administrator can download it, share its link,
/// upload a new build to Supabase Storage (`employee-apk` bucket,
/// admin-only writes) and publish the URL employees should use.
class ApkSettingsScreen extends ConsumerStatefulWidget {
  const ApkSettingsScreen({super.key});

  @override
  ConsumerState<ApkSettingsScreen> createState() => _ApkSettingsScreenState();
}

class _ApkSettingsScreenState extends ConsumerState<ApkSettingsScreen> {
  bool _loading = true;
  bool _busy = false;
  String? _error;
  Map<String, dynamic>? _settings;
  Map<String, dynamic>? _org;
  AppVersionInfo? _latestEmployee;
  AppVersionInfo? _latestAdmin;
  String _myVersion = '';
  List<Map<String, dynamic>> _audit = [];

  final _apkUrlC = TextEditingController();
  final _apkVersionC = TextEditingController();
  final _adminVersionC = TextEditingController();
  final _tzC = TextEditingController();
  final _currencyC = TextEditingController();
  final _maxBackC = TextEditingController();
  final _orgNameC = TextEditingController();
  final _orgCodeC = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _apkUrlC.dispose();
    _apkVersionC.dispose();
    _adminVersionC.dispose();
    _tzC.dispose();
    _currencyC.dispose();
    _maxBackC.dispose();
    _orgNameC.dispose();
    _orgCodeC.dispose();
    super.dispose();
  }

  Future<String?> _orgId() async {
    final user = SupabaseService.currentUser;
    if (user == null) return null;
    final row = await SupabaseService.client
        .from('profiles')
        .select('organization_id')
        .eq('id', user.id)
        .maybeSingle();
    return row?['organization_id']?.toString();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final info = await PackageInfo.fromPlatform();
      final orgId = await _orgId();
      Map<String, dynamic>? settings;
      if (orgId != null) {
        settings = await SupabaseService.client
            .from('organization_settings')
            .select()
            .eq('organization_id', orgId)
            .maybeSingle();
      }
      Map<String, dynamic>? org;
      if (orgId != null) {
        org = await SupabaseService.client
            .from('organizations')
            .select('id, code, name')
            .eq('id', orgId)
            .maybeSingle();
      }
      final empRows = await SupabaseService.client
          .from('app_versions')
          .select()
          .eq('app_type', 'employee')
          .order('version_code', ascending: false)
          .limit(1);
      final admRows = await SupabaseService.client
          .from('app_versions')
          .select()
          .eq('app_type', 'admin')
          .order('version_code', ascending: false)
          .limit(1);
      final audit = orgId == null
          ? <Map<String, dynamic>>[]
          : await SupabaseService.client
              .from('audit_logs')
              .select()
              .eq('organization_id', orgId)
              .order('modification_timestamp', ascending: false)
              .limit(50);
      if (!mounted) return;
      setState(() {
        _myVersion = '${info.version}+${info.buildNumber}';
        _settings = settings;
        _org = org;
        _latestEmployee =
            empRows.isEmpty ? null : AppVersionInfo.fromJson(empRows.first);
        _latestAdmin =
            admRows.isEmpty ? null : AppVersionInfo.fromJson(admRows.first);
        _audit = audit;
        _apkUrlC.text = settings?['employee_apk_url']?.toString() ??
            _latestEmployee?.apkUrl ??
            '';
        _apkVersionC.text =
            settings?['employee_apk_version']?.toString() ?? '';
        _adminVersionC.text =
            settings?['admin_apk_version']?.toString() ?? '';
        _tzC.text = settings?['timezone']?.toString() ?? 'Asia/Karachi';
        _orgNameC.text = org?['name']?.toString() ?? '';
        _orgCodeC.text = org?['code']?.toString() ?? '';
        _currencyC.text = settings?['currency']?.toString() ?? 'PKR';
        _maxBackC.text =
            settings?['max_manual_entry_days_back']?.toString() ?? '30';
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  String get _effectiveApkUrl {
    var url = _apkUrlC.text.trim();
    if (url.isEmpty) url = _latestEmployee?.apkUrl ?? '';
    if (url.isEmpty) url = _settings?['employee_apk_url']?.toString() ?? '';
    if (!url.startsWith('http') && url.isNotEmpty) {
      url = '${SupabaseService.client.storage.from('employee-apk').getPublicUrl(url)}';
    }
    return url;
  }

  Future<void> _saveSettings() async {
    final orgId = await _orgId();
    if (orgId == null) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Organization not found for this admin.')));
      return;
    }
    final newCode = _orgCodeC.text.trim().toUpperCase();
    final oldCode = (_org?['code']?.toString() ?? '').toUpperCase();
    final codeChanged = newCode.isNotEmpty && newCode != oldCode;
    if (codeChanged && mounted) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Change Organization Code?'),
          content: Text(
              'The Organization Code will change from $oldCode to $newCode.\n\n'
              'Every employee login email is rebuilt from the code — this happens automatically and safely in one step. '
              'All employees must log in with the NEW code ($newCode) from now on.\n\n'
              'Only continue if you will inform every employee.'),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Change Code')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() => _busy = true);
    try {
      // Organization profile + settings via the admin-only RPC.
      // (Reachable only after admin login; the RPC re-checks admin rights.)
      await SupabaseService.client.rpc('admin_update_organization', params: {
        'p_org_name':
            _orgNameC.text.trim().isEmpty ? null : _orgNameC.text.trim(),
        'p_org_code': newCode.isEmpty ? null : newCode,
        'p_timezone': _tzC.text.trim().isEmpty ? null : _tzC.text.trim(),
        'p_currency': _currencyC.text.trim().isEmpty ? null : _currencyC.text.trim(),
        'p_max_manual_entry_days_back': int.tryParse(_maxBackC.text.trim()),
        'p_allow_future_manual_entry':
            _settings?['allow_future_manual_entry'] == true,
        'p_reason': 'Admin edited organization settings',
      });
      // APK publishing fields stay in organization_settings.
      await SupabaseService.client.from('organization_settings').upsert({
        'organization_id': orgId,
        'employee_apk_url': _apkUrlC.text.trim().isEmpty
            ? null
            : _apkUrlC.text.trim(),
        'employee_apk_version': _apkVersionC.text.trim().isEmpty
            ? null
            : _apkVersionC.text.trim(),
        'admin_apk_version': _adminVersionC.text.trim().isEmpty
            ? null
            : _adminVersionC.text.trim(),
      }, onConflict: 'organization_id');
      await _load();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(codeChanged
              ? 'Saved. Organization Code is now $newCode — ask all employees to log in with the NEW code.'
              : 'Settings saved.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              'Save failed: ${e.toString().replaceFirst('Exception: ', '')}')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openUpdateLink(String url) async {
    var ok = false;
    try {
      ok = await launchUrl(Uri.parse(url),
          mode: LaunchMode.externalApplication);
    } catch (_) {
      ok = false;
    }
    if (!ok && mounted) {
      await Clipboard.setData(ClipboardData(text: url));
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text(
            'Download link copied. Open it in your browser and tap the downloaded file to install.'),
        duration: Duration(seconds: 6),
      ));
    }
  }

  /// Real update check for THIS Admin app: compares the installed build
  /// number with the latest admin row in app_versions and offers the
  /// download when a newer build exists.
  Future<void> _checkForUpdate() async {
    try {
      await _load();
      if (!mounted) return;
      final info = await PackageInfo.fromPlatform();
      final myCode = int.tryParse(info.buildNumber) ?? 1;
      final latest = _latestAdmin;
      if (latest == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('No version information published yet.')));
        return;
      }
      if (latest.versionCode > myCode) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('New Admin version ${latest.versionName} is available'),
            content: Text(
                '${latest.releaseNotes ?? 'A newer Admin APK was published.'}\n\nAfter downloading, tap the downloaded file to install over the current app. Your data stays on the server.'),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Later')),
              if (latest.apkUrl != null && latest.apkUrl!.isNotEmpty)
                FilledButton(
                  onPressed: () async {
                    final url = latest.apkUrl!;
                    Navigator.pop(ctx);
                    await _openUpdateLink(url);
                  },
                  child: const Text('Download update'),
                ),
            ],
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'You are on the latest version (${info.version}+${info.buildNumber}).')));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not check for updates (offline?).')));
      }
    }
  }

  /// Change the signed-in admin's own password (current password is
  /// verified first; requires internet).
  Future<void> _changeMyPassword() async {
    final email = SupabaseService.currentUser?.email;
    if (email == null || !mounted) return;
    final currentC = TextEditingController();
    final newC = TextEditingController();
    final confirmC = TextEditingController();
    String? error;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Change My Password'),
          content: AutofillGroup(
            child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: currentC,
                  obscureText: true,
                  autofillHints: const [AutofillHints.password],
                  decoration: const InputDecoration(
                      labelText: 'Current Password',
                      border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: newC,
                  obscureText: true,
                  autofillHints: const [AutofillHints.newPassword],
                  decoration: const InputDecoration(
                      labelText: 'New Password (min 6 characters)',
                      border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: confirmC,
                  obscureText: true,
                  autofillHints: const [AutofillHints.newPassword],
                  decoration: const InputDecoration(
                      labelText: 'Confirm New Password',
                      border: OutlineInputBorder()),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(error!,
                        style: TextStyle(
                            color: Theme.of(ctx).colorScheme.error)),
                  ),
              ],
            ),
          ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                final cur = currentC.text;
                final nw = newC.text;
                if (cur.isEmpty || nw.isEmpty || confirmC.text.isEmpty) {
                  setLocal(() => error = 'Fill all fields.');
                  return;
                }
                if (nw.length < 6) {
                  setLocal(() =>
                      error = 'New password must be at least 6 characters.');
                  return;
                }
                if (nw != confirmC.text) {
                  setLocal(() => error =
                      'New password and confirmation do not match.');
                  return;
                }
                var online = true;
                try {
                  await SupabaseService.client
                      .from('app_versions')
                      .select('id')
                      .limit(1);
                } catch (_) {
                  online = false;
                }
                if (!online) {
                  setLocal(() => error =
                      'You appear to be offline. Connect to the internet to change your password.');
                  return;
                }
                try {
                  await SupabaseService.client.auth
                      .signInWithPassword(email: email, password: cur);
                  await SupabaseService.client.auth
                      .updateUser(UserAttributes(password: nw));
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text('Password changed successfully.')));
                  }
                } catch (e) {
                  setLocal(() => error =
                      e.toString().contains('Invalid login credentials')
                          ? 'Current password is incorrect.'
                          : e.toString().replaceFirst('Exception: ', ''));
                }
              },
              child: const Text('Change Password'),
            ),
          ],
        ),
      ),
    );
    currentC.dispose();
    newC.dispose();
    confirmC.dispose();
  }

  /// Change the signed-in admin's own LOGIN email (used on the login
  /// screen). Verified with the current password and updated
  /// server-side atomically (migration 0013) - effective immediately,
  /// password unchanged.
  Future<void> _changeMyEmail() async {
    final currentEmail = SupabaseService.currentUser?.email;
    if (currentEmail == null || !mounted) return;
    final passC = TextEditingController();
    final newC = TextEditingController();
    final confirmC = TextEditingController();
    String? error;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Change Login Email'),
          content: AutofillGroup(
            child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                    'Current login email: $currentEmail\nYou will log in with the new email from your next login. Password stays the same.',
                    style: Theme.of(ctx).textTheme.bodySmall),
                const SizedBox(height: 12),
                TextField(
                  controller: passC,
                  obscureText: true,
                  autofillHints: const [AutofillHints.password],
                  decoration: const InputDecoration(
                      labelText: 'Current Password',
                      border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: newC,
                  keyboardType: TextInputType.emailAddress,
                  autofillHints: const [AutofillHints.username, AutofillHints.email],
                  decoration: const InputDecoration(
                      labelText: 'New Admin Email',
                      border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: confirmC,
                  keyboardType: TextInputType.emailAddress,
                  autofillHints: const [AutofillHints.email],
                  decoration: const InputDecoration(
                      labelText: 'Confirm New Email',
                      border: OutlineInputBorder()),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(error!,
                        style: TextStyle(
                            color: Theme.of(ctx).colorScheme.error)),
                  ),
              ],
            ),
          ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                final nw = newC.text.trim();
                if (passC.text.isEmpty ||
                    nw.isEmpty ||
                    confirmC.text.trim().isEmpty) {
                  setLocal(() => error = 'Fill all fields.');
                  return;
                }
                if (nw.toLowerCase() !=
                    confirmC.text.trim().toLowerCase()) {
                  setLocal(() => error =
                      'New email and confirmation do not match.');
                  return;
                }
                if (nw.toLowerCase() == currentEmail.toLowerCase()) {
                  setLocal(() => error =
                      'New email is the same as the current login email.');
                  return;
                }
                try {
                  await SupabaseService.client
                      .rpc('admin_change_my_login_email', params: {
                    'p_new_email': nw,
                    'p_current_password': passC.text,
                  });
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text(
                            'Login email changed. Use the new email from your next login (password unchanged).')));
                  }
                } catch (e) {
                  setLocal(() => error =
                      e.toString().replaceFirst('Exception: ', ''));
                }
              },
              child: const Text('Change Email'),
            ),
          ],
        ),
      ),
    );
    passC.dispose();
    newC.dispose();
    confirmC.dispose();
  }

  Future<void> _uploadApk() async {
    setState(() => _busy = true);
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['apk'],
        withData: true,
      );
      final file = (picked == null || picked.files.isEmpty)
          ? null
          : picked.files.first;
      if (file == null || file.bytes == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('No APK file selected.')));
        }
        return;
      }
      await SupabaseService.client.storage
          .from('employee-apk')
          .uploadBinary('employee.apk', file.bytes!,
              fileOptions: const FileOptions(
                upsert: true,
                contentType: 'application/vnd.android.package-archive',
              ));
      final url = SupabaseService.client.storage
          .from('employee-apk')
          .getPublicUrl('employee.apk');
      _apkUrlC.text = url;
      await _saveSettings();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Employee APK uploaded. Public URL set.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Upload failed: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showInstallInstructions() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Install the Employee APK'),
        content: const SingleChildScrollView(
          child: Text(
            '1. Download the common Employee APK using the button on this screen '
            '(or open the published GitHub Release link you shared).\n\n'
            '2. On the employee phone, when prompted, allow "Install via unknown '
            'apps / Install unknown apps" for the browser or file manager used '
            'to open the APK. This is required for sideloaded builds; the app '
            'itself only talks to your Supabase project over HTTPS.\n\n'
            '3. Install the APK. It contains no employee credentials.\n\n'
            '4. Open the app and log in with:\n'
            '   • Organization Code: the code you created at setup\n'
            '   • Employee ID: assigned by you\n'
            '   • Password: assigned by you\n\n'
            '5. Updates: install the new APK over the old one — attendance data '
            'stored offline on the device is preserved and will finish syncing. '
            'Never uninstall/clear data before pending sync completes if possible.',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Close')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text('Could not load: $_error'),
            ),
            FilledButton(onPressed: _load, child: const Text('Retry')),
          ],
        ),
      );
    }
    final apkUrl = _effectiveApkUrl;
    return RefreshIndicator(
      onRefresh: _load,
      child: ResponsiveCenter(
        maxWidth: 900,
        child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Employee APK (common build)',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Text(_latestEmployee == null
                      ? 'Current published version: not registered in app_versions yet.'
                      : 'Current published version: ${_latestEmployee!.versionName} (code ${_latestEmployee!.versionCode})'),
                  Text('This Admin APK version: $_myVersion'),
                  if (_latestAdmin != null)
                    Text(
                        'Latest Admin APK: ${_latestAdmin!.versionName} (code ${_latestAdmin!.versionCode})'),
                  const SizedBox(height: 12),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    FilledButton.icon(
                      icon: const Icon(Icons.download),
                      label: const Text('Download Employee APK'),
                      onPressed: apkUrl.isEmpty
                          ? null
                          : () => launchUrl(Uri.parse(apkUrl),
                              mode: LaunchMode.externalApplication),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.share),
                      label: const Text('Share APK Link'),
                      onPressed: apkUrl.isEmpty
                          ? null
                          : () => Share.share(
                              'Download the ADDENDANCE Employee app:\n$apkUrl\n\n'
                              'Install it, then log in with the Organization Code, '
                              'Employee ID and password given by your administrator.'),
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.refresh),
                      label: const Text('Check for Newer Version'),
                      onPressed: _busy ? null : _checkForUpdate,
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.upload_file),
                      label: const Text('Upload New Employee APK'),
                      onPressed: _busy ? null : _uploadApk,
                    ),
                    OutlinedButton.icon(
                      icon: const Icon(Icons.help_outline),
                      label: const Text('Installation Instructions'),
                      onPressed: _showInstallInstructions,
                    ),
                  ]),
                  if (apkUrl.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Text(
                          'No Employee APK URL is published yet. Upload a build above or paste a release URL below and save settings.'),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Organization Settings',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 12),
                  _field(_orgNameC, 'Organization Name'),
                  _field(_orgCodeC,
                      'Organization Code (employees type this to log in)'),
                  const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: Text(
                      'Changing the Organization Code rebuilds every employee login automatically — employees must then use the NEW code.',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                  _field(_apkUrlC, 'Employee APK URL (published link)'),
                  _field(_apkVersionC, 'Employee APK Version Label'),
                  _field(_adminVersionC, 'Admin APK Version Label'),
                  _field(_tzC, 'Timezone (IANA, e.g. Asia/Karachi)'),
                  _field(_currencyC, 'Currency (e.g. PKR)'),
                  _field(_maxBackC, 'Manual entry: max days back',
                      keyboard: TextInputType.number),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Allow future-date manual entry'),
                    subtitle: const Text(
                        'Default OFF. Employees may still enter today and previous dates within the window above, with no admin approval.'),
                    value: _settings?['allow_future_manual_entry'] == true,
                    onChanged: _busy
                        ? null
                        : (v) async {
                            final orgId = await _orgId();
                            if (orgId == null) return;
                            setState(() => _busy = true);
                            try {
                              await SupabaseService.client
                                  .from('organization_settings')
                                  .update({'allow_future_manual_entry': v})
                                  .eq('organization_id', orgId);
                              await _load();
                            } catch (e) {
                              if (!mounted) return;
                              ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('Failed: $e')));
                            } finally {
                              if (mounted) setState(() => _busy = false);
                            }
                          },
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    icon: const Icon(Icons.save),
                    label: const Text('Save Settings'),
                    onPressed: _busy ? null : _saveSettings,
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.lock_reset),
                    label: const Text('Change My Password'),
                    onPressed: _busy ? null : _changeMyPassword,
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.email_outlined),
                    label: const Text('Change Login Email'),
                    onPressed: _busy ? null : _changeMyEmail,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Text('Audit Log (latest 50)',
              style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          if (_audit.isEmpty)
            const Card(
              child: ListTile(title: Text('No audit entries yet.')),
            )
          else
            for (final a in _audit)
              Card(
                child: ExpansionTile(
                  leading: const Icon(Icons.fact_check_outlined),
                  title: Text(
                      '${a['action']} • ${a['table_name']} • ${fmtDateTime(DateTime.tryParse('${a['modification_timestamp']}')?.toLocal())}'),
                  subtitle: Text(
                      'Reason: ${a['reason'] ?? '—'}'),
                  children: [
                    ListTile(
                      title: const Text('Previous value'),
                      subtitle: Text('${a['previous_value'] ?? '—'}'),
                    ),
                    ListTile(
                      title: const Text('New value'),
                      subtitle: Text('${a['new_value'] ?? '—'}'),
                    ),
                  ],
                ),
              ),
        ],
        ),
      ),
    );
  }

  Widget _field(TextEditingController c, String label,
      {TextInputType? keyboard}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: c,
        keyboardType: keyboard,
        decoration: InputDecoration(
            labelText: label, border: const OutlineInputBorder()),
      ),
    );
  }
}
