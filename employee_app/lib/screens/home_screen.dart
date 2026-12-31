import 'dart:async';

import 'package:attendance_shared/attendance_shared.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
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
            content: Text(latest.releaseNotes ?? 'A newer Employee APK was published by your administrator.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Later'),
              ),
              if (latest.apkUrl != null && latest.apkUrl!.isNotEmpty)
                FilledButton(
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await launchUrl(Uri.parse(latest.apkUrl!),
                        mode: LaunchMode.externalApplication);
                  },
                  child: const Text('Download update'),
                ),
            ],
          ),
        );
      } else if (manual && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(
                'You are on the latest version (${info.versionName}+${info.buildNumber}).')));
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
        title: const Text('ADDENDANCE'),
        actions: [
          IconButton(
            icon: const Icon(Icons.sync),
            tooltip: 'Sync now',
            onPressed: () async {
              final r = await SyncService.syncPendingSilently();
              bumpAttendance(ref);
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
              if (v == 'logout') _logout();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'update', child: Text('Check for updates')),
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
              return ListView(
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
                          Text(DateFormat('hh:mm:ss a').format(_now),
                              style: Theme.of(context).textTheme.displaySmall),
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
                  _monthlySummary(remote, today),
                  const SizedBox(height: 16),
                  Text('Attendance History',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 8),
                  ..._historyTiles(context, remote, local),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _monthlySummary(List<AttendanceRecord> remote, DateTime today) {
    final thisMonth = remote
        .where((r) =>
            r.attendanceDate.year == today.year &&
            r.attendanceDate.month == today.month)
        .toList();
    int countStatus(Set<String> s) =>
        thisMonth.where((r) => s.contains(r.status)).length;
    final present = countStatus({'present', 'half_day'});
    final late = thisMonth.where((r) => r.lateMinutes > 0).length;
    double hours = 0;
    for (final r in thisMonth) {
      hours += r.workingHours;
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Monthly Summary — ${DateFormat('MMMM yyyy').format(today)}',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              Chip(label: Text('Present: $present')),
              Chip(label: Text('Absent: ${countStatus({'absent'})}')),
              Chip(label: Text('Leave: ${countStatus({'leave'})}')),
              Chip(
                  label: Text(
                      'Holiday/Off: ${countStatus({'holiday', 'weekly_off'})}')),
              Chip(label: Text('Late: $late')),
              Chip(label: Text('Hours: ${hours.toStringAsFixed(1)}')),
            ]),
          ],
        ),
      ),
    );
  }

  List<Widget> _historyTiles(
      BuildContext context, List<AttendanceRecord> remote, List<PendingEvent> local) {
    final remoteDates = remote.map((r) => dateOnlyIso(r.attendanceDate)).toSet();
    final tiles = <Widget>[];
    // Local not-yet-synced events first (visible immediately, offline-safe).
    for (final e in local) {
      if (remoteDates.contains(dateOnlyIso(e.attendanceDate)) &&
          e.syncStatus != 'conflict') {
        continue; // server copy exists; local duplicate hidden
      }
      tiles.add(Card(
        child: ListTile(
          leading: Icon(
            e.syncStatus == 'conflict'
                ? Icons.error_outline
                : Icons.cloud_upload_outlined,
            color: e.syncStatus == 'conflict'
                ? Theme.of(context).colorScheme.error
                : null,
          ),
          title: Text(
              '${e.eventType == 'MANUAL_ENTRY' ? 'Manual entry' : e.eventType.replaceAll('_', ' ')} • ${fmtDate(e.attendanceDate)}'),
          subtitle: Text(
            '${e.timeIn != null ? 'In ${fmtTime(e.timeIn)}' : ''}${e.timeOut != null ? '  Out ${fmtTime(e.timeOut)}' : ''}'
            '${e.syncStatus == 'conflict' ? '\nConflict: ${e.lastError ?? 'server has a different record'}' : ''}',
          ),
          trailing: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Chip(label: Text('MANUAL')),
              Text(e.syncStatus == 'conflict'
                  ? 'conflict'
                  : e.isOffline
                      ? 'offline • pending'
                      : 'pending'),
            ],
          ),
          onTap: e.syncStatus == 'conflict'
              ? () async {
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
                    bump(cleanupRef);
                  }
                }
              : null,
        ),
      ));
    }
    for (final r in remote) {
      tiles.add(Card(
        child: ListTile(
          leading: Icon(
            r.status == 'present'
                ? Icons.check_circle
                : r.status == 'absent'
                    ? Icons.cancel
                    : Icons.calendar_month,
            color: r.status == 'absent'
                ? Theme.of(context).colorScheme.error
                : null,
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
          trailing: Chip(
            label: Text(r.source),
            backgroundColor: r.source == 'MANUAL'
                ? Theme.of(context).colorScheme.tertiaryContainer
                : null,
          ),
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
}
