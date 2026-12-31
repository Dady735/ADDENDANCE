import 'dart:async';

import 'package:attendance_shared/attendance_shared.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../providers.dart';
import 'login_screen.dart';
import 'manual_entry_screen.dart';

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  Timer? _clock;
  DateTime _now = DateTime.now();
  StreamSubscription<List<ConnectivityResult>>? _connSub;
  bool _busyAction = false;
  DateTime _summaryMonth =
      DateTime(DateTime.now().year, DateTime.now().month, 1);
  // Cached so the 1-second clock rebuild does NOT refetch the summary.
  // Reloaded only on month change or after a manual sync.
  Future<Map<String, dynamic>>? _summaryFuture;

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
    // Auto-sync whenever connectivity returns.
    _connSub = Connectivity().onConnectivityChanged.listen((results) async {
      if (!results.contains(ConnectivityResult.none)) {
        final report = await SyncService.syncPendingSilently();
        if (mounted) {
          bumpAttendance(ref);
          if (report != null && report.conflicts > 0) {
            ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(
                  '${report.conflicts} local entr(y/ies) conflict(s) with server records. See history to resolve.'),
              duration: const Duration(seconds: 6),
            ));
          }
        }
      }
    });
    SyncService.syncPendingSilently().then((_) {
      if (mounted) bumpAttendance(ref);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkForUpdate(manual: false);
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _connSub?.cancel();
    super.dispose();
  }

  Future<void> _checkForUpdate({required bool manual}) async {
    try {
      final info = await PackageInfo.fromPlatform();
      final myCode = int.tryParse(info.buildNumber) ?? 1;
      final rows = await SupabaseService.client
          .from('app_versions')
          .select()
          .eq('platform', 'android')
          .eq('app_type', 'employee')
          .order('version_code', ascending: false)
          .limit(1);
      if (rows.isEmpty) {
        if (manual && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('No version information published yet.')));
        }
        return;
      }
      final latest = AppVersionInfo.fromJson(rows.first);
      if (latest.versionCode > myCode) {
        if (!mounted) return;
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('New version ${latest.versionName} is available'),
            content: Text('${latest.releaseNotes ?? 'A newer Employee APK was published by your administrator.'}\n\nAfter downloading, tap the downloaded file to install. If Android blocks the install, allow "Install unknown apps" for your browser in phone Settings → Apps.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Later'),
              ),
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
      } else if (manual && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'You are on the latest version (${info.version}+${info.buildNumber}).')));
      }
    } catch (_) {
      if (manual && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Could not check for updates (offline?).')));
      }
    }
  }

  Future<void> _recordEvent(String type) async {
    setState(() => _busyAction = true);
    try {
      final conn = await Connectivity().checkConnectivity();
      final online = !conn.contains(ConnectivityResult.none);
      final now = DateTime.now();
      final event = PendingEvent(
        eventId: const Uuid().v4(),
        eventType: type,
        attendanceDate: DateTime(now.year, now.month, now.day),
        timeIn: type == 'TIME_IN' ? now : null,
        timeOut: type == 'TIME_OUT' ? now : null,
        isOffline: !online,
        deviceTimestamp: now,
        submittedAt: now,
        originalEntryTime:
            '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}',
      );
      await LocalAttendanceDb.instance.insertEvent(event);
      await SyncService.syncPendingSilently();
      bumpAttendance(ref);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(type == 'TIME_IN'
            ? (online ? 'Time In recorded.' : 'Time In saved offline — will sync automatically.')
            : (online ? 'Time Out recorded. Working hours saved.' : 'Time Out saved offline — will sync automatically.')),
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  /// Open the update download link; if no browser handles it, copy the
  /// link to the clipboard so the update can still be downloaded manually.
  Future<void> _openUpdateLink(String url) async {
    var ok = false;
    try {
      ok = await launchUrl(Uri.parse(url),
          mode: LaunchMode.externalApplication);
    } catch (_) {
      ok = false;
    }
    if (!ok) {
      await Clipboard.setData(ClipboardData(text: url));
      _snack('Download link copied. Open it in your browser, download the APK, '
          'then tap the downloaded file to install.');
    }
  }

  /// Change the signed-in employee's own password (works after login,
  /// requires internet). The current password is verified first.
  Future<void> _changePassword() async {
    final email = SupabaseService.currentUser?.email;
    if (email == null) return;
    final currentC = TextEditingController();
    final newC = TextEditingController();
    final confirmC = TextEditingController();
    String? error;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Change Password'),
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
                try {
                  final conn = await Connectivity().checkConnectivity();
                  if (conn.contains(ConnectivityResult.none)) {
                    setLocal(() => error =
                        'You are offline. Connect to the internet to change your password.');
                    return;
                  }
                  await SupabaseService.client.auth
                      .signInWithPassword(email: email, password: cur);
                  await SupabaseService.client.auth
                      .updateUser(UserAttributes(password: nw));
                  if (ctx.mounted) Navigator.pop(ctx);
                  _snack('Password changed successfully.');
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

  Future<void> _logout() async {
    await SupabaseService.client.auth.signOut();
    if (!mounted) return;
    ref.invalidate(myEmployeeProvider);
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final empAsync = ref.watch(myEmployeeProvider);
    final remoteAsync = ref.watch(myAttendanceProvider);
    final localAsync = ref.watch(localEventsProvider);
    final pendingAsync = ref.watch(pendingCountProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Attendance Employee'),
        actions: [
          IconButton(
            icon: const Icon(Icons.sync),
            tooltip: 'Sync now',
            onPressed: () async {
              final r = await SyncService.syncPendingSilently();
              bumpAttendance(ref);
              if (mounted) {
                setState(() => _summaryFuture = _loadMySummary());
              }
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                  content: Text(r == null
                      ? 'Nothing to sync.'
                      : 'Synced ${r.applied}, conflicts ${r.conflicts}, failed ${r.failed}.')));
            },
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'update') _checkForUpdate(manual: true);
              if (v == 'password') _changePassword();
              if (v == 'logout') _logout();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'update', child: Text('Check for updates')),
              PopupMenuItem(value: 'password', child: Text('Change Password')),
              PopupMenuItem(value: 'logout', child: Text('Logout')),
            ],
          ),
        ],
      ),
      body: empAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not load profile: $e')),
        data: (emp) {
          if (emp == null) {
            return const Center(
                child: Text('No employee record linked to this account.'));
          }
          final remote = remoteAsync.valueOrNull ?? const <AttendanceRecord>[];
          final local = localAsync.valueOrNull ?? const <PendingEvent>[];
          final today = DateTime(_now.year, _now.month, _now.day);
          AttendanceRecord? remoteToday;
          for (final r in remote) {
            if (r.attendanceDate.year == today.year &&
                r.attendanceDate.month == today.month &&
                r.attendanceDate.day == today.day) {
              remoteToday = r;
            }
          }
          final localToday = local
              .where((e) =>
                  e.attendanceDate.year == today.year &&
                  e.attendanceDate.month == today.month &&
                  e.attendanceDate.day == today.day)
              .toList();
          final hasIn = remoteToday?.timeIn != null ||
              localToday.any((e) => e.timeIn != null);
          final hasOut = remoteToday?.timeOut != null ||
              localToday.any((e) => e.timeOut != null);
          final todayIn = remoteToday?.timeIn ??
              localToday
                  .where((e) => e.timeIn != null)
                  .map((e) => e.timeIn!)
                  .firstOrNull;
          final todayOut = remoteToday?.timeOut ??
              localToday
                  .where((e) => e.timeOut != null)
                  .map((e) => e.timeOut!)
                  .firstOrNull;
          final workingToday = remoteToday != null && remoteToday.timeOut != null
              ? remoteToday.workingHours
              : (todayIn != null
                  ? (todayOut ?? _now).difference(todayIn).inMinutes / 60.0
                  : 0.0);
          final statusText = hasOut
              ? 'Completed'
              : hasIn
                  ? 'Working'
                  : 'Not clocked in';

          return StreamBuilder<List<ConnectivityResult>>(
            stream: Connectivity().onConnectivityChanged,
            initialData: const [ConnectivityResult.none],
            builder: (context, snapshot) {
              final online = !(snapshot.data
                          ?.contains(ConnectivityResult.none) ??
                      true) &&
                  (snapshot.hasData);
              // The stream emits quickly; treat initial 'none' cautiously
              // by also consulting the pending count chip only.
              return ResponsiveCenter(
                maxWidth: 760,
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                  if (!online)
                    Card(
                      color: Theme.of(context)
                          .colorScheme
                          .secondaryContainer,
                      child: const ListTile(
                        leading: Icon(Icons.cloud_off),
                        title: Text('Offline mode'),
                        subtitle: Text(
                            'Time In/Out and manual entries are saved on this device and sync automatically.'),
                      ),
                    ),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(emp.fullName,
                              style: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.copyWith(fontWeight: FontWeight.bold)),
                          Text('Employee ID: ${emp.employeeCode}'),
                          const SizedBox(height: 12),
                          Text(DateFormat('EEE, dd MMM yyyy').format(_now)),
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: Text(DateFormat('hh:mm:ss a').format(_now),
                                style:
                                    Theme.of(context).textTheme.displaySmall),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            children: [
                              Chip(
                                avatar: const Icon(Icons.info_outline, size: 18),
                                label: Text('Status: $statusText'),
                              ),
                              Chip(
                                avatar: const Icon(Icons.timer_outlined, size: 18),
                                label: Text(
                                    'Today: ${workingToday.toStringAsFixed(2)} h'),
                              ),
                              if ((pendingAsync.valueOrNull ?? 0) > 0)
                                Chip(
                                  avatar:
                                      const Icon(Icons.cloud_upload_outlined, size: 18),
                                  label: Text(
                                      '${pendingAsync.valueOrNull} pending sync'),
                                ),
                            ],
                          ),
                          if (todayIn != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                  'Time In: ${fmtTime(todayIn)}${todayOut != null ? '   •   Time Out: ${fmtTime(todayOut)}' : ''}'),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          onPressed: (_busyAction || hasIn) ? null : () => _recordEvent('TIME_IN'),
                          icon: const Icon(Icons.login),
                          label: const Text('TIME IN'),
                          style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(56)),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton.tonalIcon(
                          onPressed: (_busyAction || !hasIn || hasOut)
                              ? null
                              : () => _recordEvent('TIME_OUT'),
                          icon: const Icon(Icons.logout),
                          label: const Text('TIME OUT'),
                          style: FilledButton.styleFrom(
                              minimumSize: const Size.fromHeight(56)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                          builder: (_) => ManualEntryScreen(employee: emp)),
                    ),
                    icon: const Icon(Icons.edit_note),
                    label: const Text('Manual Attendance Entry'),
                    style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(52)),
                  ),
                  const SizedBox(height: 16),
                  _mySalarySummaryCard(),
                  const SizedBox(height: 16),
                  Text('Attendance History',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  ..._historyTiles(context, emp, remote, local),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  String _salaryDuration(int minutes) {
    if (minutes <= 0) return '0 min';
    final h = minutes ~/ 60;
    final m = minutes % 60;
    if (h == 0) return '$m min';
    if (m == 0) return '${h}h';
    return '${h}h ${m}m';
  }

  Widget _salaryRow(String label, String value, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(value,
              style: bold ? const TextStyle(fontWeight: FontWeight.bold) : null),
        ],
      ),
    );
  }

  /// My salary summary for the selected month (server RPC
  /// get_my_month_summary - the same calculation the admin sees):
  /// Salary / Late / Leave / Cut / Final Salary.
  Future<Map<String, dynamic>> _loadMySummary() async {
    final res = await SupabaseService.client.rpc('get_my_month_summary',
        params: {'p_salary_month': dateOnlyIso(_summaryMonth)});
    return Map<String, dynamic>.from(res as Map);
  }

  Widget _mySalarySummaryCard() {
    return FutureBuilder<Map<String, dynamic>>(
      future: _summaryFuture ??= _loadMySummary(),
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Card(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
          );
        }
        if (snap.hasError) {
          return const Card(
            child: ListTile(
              title: Text('My salary summary unavailable'),
              subtitle: Text(
                  'Connect to the internet to see your salary. Your attendance history below is still saved on this device.'),
            ),
          );
        }
        final s = snap.data!;
        double numOf(String k) => ((s[k] as num?) ?? 0).toDouble();
        int intOf(String k) => ((s[k] as num?) ?? 0).toInt();
        String days(int n) => '$n day${n == 1 ? '' : 's'}';
        final lateMins = intOf('late_minutes');
        final earlyMins = intOf('early_minutes');
        final totalDed = numOf('total_deduction');
        final overtime = numOf('overtime_amount');
        final adjustments = numOf('other_adjustments');
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.chevron_left),
                      tooltip: 'Previous month',
                      onPressed: () => setState(() {
                        _summaryMonth =
                            DateTime(_summaryMonth.year, _summaryMonth.month - 1, 1);
                        _summaryFuture = _loadMySummary();
                      }),
                    ),
                    Expanded(
                      child: Text(
                        '${DateFormat('MMMM yyyy').format(_summaryMonth)} \u2014 My Salary',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.chevron_right),
                      tooltip: 'Next month',
                      onPressed: () => setState(() {
                        _summaryMonth =
                            DateTime(_summaryMonth.year, _summaryMonth.month + 1, 1);
                        _summaryFuture = _loadMySummary();
                      }),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                _salaryRow('Salary', fmtMoney(numOf('base_salary')), bold: true),
                _salaryRow('Present', days(intOf('present_days'))),
                _salaryRow(
                    'Late',
                    lateMins > 0
                        ? '${_salaryDuration(lateMins)} (${days(intOf('late_days'))})'
                        : 'On time'),
                _salaryRow(
                    'Early leaving',
                    earlyMins > 0
                        ? '${_salaryDuration(earlyMins)} (${days(intOf('early_days'))})'
                        : 'On time'),
                _salaryRow('Leave - paid', days(intOf('paid_leave_days'))),
                _salaryRow('Leave - unpaid', days(intOf('unpaid_leave_days'))),
                _salaryRow('Absent', days(intOf('absent_days'))),
                if (intOf('paid_holidays') > 0)
                  _salaryRow('Paid holidays', days(intOf('paid_holidays'))),
                const Divider(height: 20),
                if (totalDed <= 0 && overtime <= 0 && adjustments == 0)
                  _salaryRow('Money cut (deduction)', 'None')
                else ...[
                  if (numOf('late_deduction') > 0)
                    _salaryRow('Cut for late', '-${fmtMoney(numOf('late_deduction'))}'),
                  if (numOf('early_departure_deduction') > 0)
                    _salaryRow('Cut for early leaving',
                        '-${fmtMoney(numOf('early_departure_deduction'))}'),
                  if (numOf('absent_deduction') > 0)
                    _salaryRow('Cut for absent / unpaid leave',
                        '-${fmtMoney(numOf('absent_deduction'))}'),
                  if (overtime > 0)
                    _salaryRow('Overtime added', '+${fmtMoney(overtime)}'),
                  if (adjustments != 0)
                    _salaryRow(
                        'Other adjustments',
                        '${adjustments > 0 ? '+' : '-'}${fmtMoney(adjustments.abs())}'),
                  _salaryRow('Total cut', '-${fmtMoney(totalDed)}', bold: true),
                ],
                const Divider(height: 20),
                Row(
                  children: [
                    const Expanded(
                      child: Text('Final salary (estimated)',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                    Text(fmtMoney(numOf('final_payable')),
                        style: Theme.of(context)
                            .textTheme
                            .titleLarge
                            ?.copyWith(fontWeight: FontWeight.bold)),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  'Estimated automatically from your attendance.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openEdit(Employee emp, {AttendanceRecord? record, PendingEvent? event}) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ManualEntryScreen(
            employee: emp, existingRecord: record, existingEvent: event),
      ),
    );
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  /// Edit (or delete) a not-yet-synced TIME IN / TIME OUT clock event.
  Future<void> _editPendingClockEvent(PendingEvent e) async {
    final isIn = e.eventType == 'TIME_IN';
    final current = (isIn ? e.timeIn : e.timeOut) ?? e.deviceTimestamp;
    var picked = TimeOfDay(hour: current.hour, minute: current.minute);
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(isIn ? 'Edit Time In' : 'Edit Time Out'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                  'This entry has not synced yet. Fix the time here, or delete it.'),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(isIn ? 'Time In' : 'Time Out'),
                subtitle: Text(picked.format(ctx)),
                trailing: const Icon(Icons.edit),
                onTap: () async {
                  final t = await showTimePicker(
                      context: ctx, initialTime: picked);
                  if (t != null) setLocal(() => picked = t);
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              style: TextButton.styleFrom(
                  foregroundColor: Theme.of(ctx).colorScheme.error),
              onPressed: () => Navigator.pop(ctx, 'delete'),
              child: const Text('Delete'),
            ),
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, 'save'),
                child: const Text('Save')),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'delete') {
      await LocalAttendanceDb.instance.deleteEvent(e.eventId);
      bumpAttendance(ref);
      _snack('Pending entry deleted.');
    } else if (action == 'save') {
      final dt = combineDateTime(
          e.attendanceDate, TimeOfDayValue(picked.hour, picked.minute));
      final now = DateTime.now();
      final updated = isIn
          ? e.copyWith(
              timeIn: dt,
              deviceTimestamp: now,
              submittedAt: now,
              syncStatus: 'pending',
              retryCount: 0,
              lastError: null)
          : e.copyWith(
              timeOut: dt,
              deviceTimestamp: now,
              submittedAt: now,
              syncStatus: 'pending',
              retryCount: 0,
              lastError: null);
      await LocalAttendanceDb.instance.updateEvent(updated);
      await SyncService.syncPendingSilently();
      bumpAttendance(ref);
      _snack('Entry updated.');
    }
  }

  List<Widget> _historyTiles(BuildContext context, Employee emp,
      List<AttendanceRecord> remote, List<PendingEvent> local) {
    final remoteDates = remote.map((r) => dateOnlyIso(r.attendanceDate)).toSet();
    final tiles = <Widget>[];
    // Local not-yet-synced events first (visible immediately, offline-safe).
    // Pending manual entries and clock events can be corrected/deleted here
    // before they sync; conflicts keep the resolve dialog.
    for (final e in local) {
      if (remoteDates.contains(dateOnlyIso(e.attendanceDate)) &&
          e.syncStatus != 'conflict') {
        continue; // server copy exists; local duplicate hidden
      }
      final isConflict = e.syncStatus == 'conflict';
      final isManual = e.eventType == 'MANUAL_ENTRY';
      void onTap() {
        if (isConflict) {
          _resolveConflict(e);
        } else if (isManual) {
          _openEdit(emp, event: e);
        } else {
          _editPendingClockEvent(e);
        }
      }

      tiles.add(Card(
        child: ListTile(
          leading: Icon(
            isConflict
                ? Icons.error_outline
                : Icons.cloud_upload_outlined,
            color: isConflict ? Theme.of(context).colorScheme.error : null,
          ),
          title: Text(
              '${isManual ? 'Manual entry' : e.eventType.replaceAll('_', ' ')} • ${fmtDate(e.attendanceDate)}'),
          subtitle: Text(
            '${e.timeIn != null ? 'In ${fmtTime(e.timeIn)}' : ''}${e.timeOut != null ? '  Out ${fmtTime(e.timeOut)}' : ''}'
            '${isConflict ? '\nConflict: ${e.lastError ?? 'server has a different record'}' : ''}',
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Chip(label: Text('MANUAL')),
                  Text(isConflict
                      ? 'conflict'
                      : e.isOffline
                          ? 'offline • pending'
                          : 'pending'),
                ],
              ),
              if (!isConflict)
                IconButton(
                  icon: const Icon(Icons.edit, size: 20),
                  tooltip: isManual ? 'Edit manual entry' : 'Edit pending entry',
                  onPressed: onTap,
                ),
            ],
          ),
          onTap: onTap,
        ),
      ));
    }
    for (final r in remote) {
      final editable = r.source == 'MANUAL';
      tiles.add(Card(
        child: ListTile(
          leading: Icon(
            r.status == 'present'
                ? Icons.check_circle
                : r.status == 'absent'
                    ? Icons.cancel
                    : Icons.calendar_month,
            color:
                r.status == 'absent' ? Theme.of(context).colorScheme.error : null,
          ),
          title: Text(fmtDate(r.attendanceDate)),
          subtitle: Text(
            '${r.status.toUpperCase()}'
            '${r.timeIn != null ? ' • In ${fmtTime(r.timeIn)}' : ''}'
            '${r.timeOut != null ? ' • Out ${fmtTime(r.timeOut)}' : ''}'
            '${r.workingMinutes > 0 ? ' • ${r.workingHours.toStringAsFixed(2)} h' : ''}'
            '${r.lateMinutes > 0 ? ' • Late ${r.lateMinutes}m' : ''}'
            '${r.earlyDepartureMinutes > 0 ? ' • Early ${r.earlyDepartureMinutes}m' : ''}'
            '${r.notes != null && r.notes!.isNotEmpty ? '\n${r.notes}' : ''}',
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Chip(
                label: Text(r.source),
                backgroundColor: r.source == 'MANUAL'
                    ? Theme.of(context).colorScheme.tertiaryContainer
                    : null,
              ),
              if (editable)
                IconButton(
                  icon: const Icon(Icons.edit, size: 20),
                  tooltip: 'Edit manual entry',
                  onPressed: () => _openEdit(emp, record: r),
                ),
            ],
          ),
          onTap: editable ? () => _openEdit(emp, record: r) : null,
        ),
      ));
    }
    if (tiles.isEmpty) {
      tiles.add(const Card(
        child: ListTile(title: Text('No attendance records yet.')),
      ));
    }
    return tiles;
  }

  Future<void> _resolveConflict(PendingEvent e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Resolve conflict'),
        content: Text(
            'The server already has a different record for ${fmtDate(e.attendanceDate)}.\n\n${e.lastError ?? ''}\n\nDiscard this local copy? Ask your administrator if unsure — discarding is permanent for this local entry.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Discard local copy')),
        ],
      ),
    );
    if (ok == true) {
      await LocalAttendanceDb.instance.markSynced(e.eventId);
      bumpAttendance(ref);
    }
  }

}
