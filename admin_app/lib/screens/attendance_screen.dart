import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';

/// Admin attendance management: daily / weekly / monthly / custom ranges,
/// employee + status + source filters, late/early quick filters, and
/// audited historical editing (date, times, status — reason required).
class AttendanceScreen extends ConsumerStatefulWidget {
  const AttendanceScreen({super.key});

  @override
  ConsumerState<AttendanceScreen> createState() => _AttendanceScreenState();
}

class _AttendanceScreenState extends ConsumerState<AttendanceScreen> {
  String _preset = 'daily';
  DateTime _from = DateTime.now();
  DateTime _to = DateTime.now();
  String _status = 'all';
  String _source = 'all';
  String? _employeeId;
  bool _lateOnly = false;
  bool _earlyOnly = false;

  (DateTime, DateTime) _range() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    switch (_preset) {
      case 'weekly':
        return (today.subtract(const Duration(days: 6)), today);
      case 'monthly':
        return (DateTime(today.year, today.month, 1), today);
      case 'custom':
        return (_from, _to);
      default:
        return (today, today);
    }
  }

  Future<List<AttendanceRecord>> _load() async {
    final (from, to) = _range();
    var q = SupabaseService.client
        .from('attendance')
        .select('*, employees(employee_code, full_name)')
        .gte('attendance_date', dateOnlyIso(from))
        .lte('attendance_date', dateOnlyIso(to));
    if (_employeeId != null) q = q.eq('employee_id', _employeeId!);
    if (_status != 'all') q = q.eq('status', _status);
    if (_source != 'all') q = q.eq('source', _source);
    if (_lateOnly) q = q.gt('late_minutes', 0);
    if (_earlyOnly) q = q.gt('early_departure_minutes', 0);
    final rows = await q.order('attendance_date', ascending: false).limit(1000);
    return rows.map((r) => AttendanceRecord.fromJson(r)).toList();
  }

  Future<void> _editRecord(AttendanceRecord r) async {
    var date = r.attendanceDate;
    TimeOfDay inT = r.timeIn != null
        ? TimeOfDay(hour: r.timeIn!.hour, minute: r.timeIn!.minute)
        : const TimeOfDay(hour: 9, minute: 0);
    TimeOfDay outT = r.timeOut != null
        ? TimeOfDay(hour: r.timeOut!.hour, minute: r.timeOut!.minute)
        : const TimeOfDay(hour: 18, minute: 0);
    var status = r.status;
    var source = r.source;
    final notesC = TextEditingController(text: r.notes ?? '');
    final reasonC = TextEditingController();
    String? error;
    const statuses = ['present', 'absent', 'leave', 'holiday', 'weekly_off', 'half_day'];
    const sources = ['AUTOMATIC', 'MANUAL', 'ADMIN'];

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Edit Attendance (audited)'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('${r.employeeName} (${r.employeeCode})'),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Attendance Date'),
                    subtitle: Text(fmtDate(date)),
                    trailing: const Icon(Icons.calendar_month),
                    onTap: () async {
                      final d = await showDatePicker(
                        context: ctx,
                        initialDate: date,
                        firstDate: DateTime(2015),
                        lastDate: DateTime(2100),
                      );
                      if (d != null) setLocal(() => date = d);
                    },
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Time In'),
                    subtitle: Text(inT.format(ctx)),
                    trailing: const Icon(Icons.schedule),
                    onTap: () async {
                      final t = await showTimePicker(
                          context: ctx, initialTime: inT);
                      if (t != null) setLocal(() => inT = t);
                    },
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Time Out'),
                    subtitle: Text(outT.format(ctx)),
                    trailing: const Icon(Icons.schedule),
                    onTap: () async {
                      final t = await showTimePicker(
                          context: ctx, initialTime: outT);
                      if (t != null) setLocal(() => outT = t);
                    },
                  ),
                  DropdownButtonFormField<String>(
                    value: status,
                    decoration: const InputDecoration(
                        labelText: 'Status', border: OutlineInputBorder()),
                    items: [
                      for (final s in statuses)
                        DropdownMenuItem(value: s, child: Text(s.toUpperCase()))
                    ],
                    onChanged: (v) => setLocal(() => status = v ?? status),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    value: source,
                    decoration: const InputDecoration(
                        labelText: 'Source', border: OutlineInputBorder()),
                    items: [
                      for (final s in sources)
                        DropdownMenuItem(value: s, child: Text(s))
                    ],
                    onChanged: (v) => setLocal(() => source = v ?? source),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: notesC,
                    decoration: const InputDecoration(
                        labelText: 'Notes', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: reasonC,
                    decoration: const InputDecoration(
                      labelText: 'Reason for change (required, audited)',
                      border: OutlineInputBorder(),
                    ),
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
                if (reasonC.text.trim().isEmpty) {
                  setLocal(() => error = 'A modification reason is required.');
                  return;
                }
                final clearTimes = ['absent', 'leave', 'holiday', 'weekly_off']
                    .contains(status);
                final inDt = clearTimes
                    ? null
                    : combineDateTime(date, TimeOfDayValue(inT.hour, inT.minute));
                final outDt = clearTimes
                    ? null
                    : combineDateTime(
                        date, TimeOfDayValue(outT.hour, outT.minute));
                try {
                  await SupabaseService.client
                      .rpc('admin_edit_attendance', params: {
                    'p_attendance_id': r.id,
                    'p_attendance_date': dateOnlyIso(date),
                    'p_time_in': inDt?.toIso8601String(),
                    'p_time_out': outDt?.toIso8601String(),
                    'p_status': status,
                    'p_source': source,
                    'p_notes': notesC.text.trim(),
                    'p_reason': reasonC.text.trim(),
                  });
                  ref.read(adminRefreshProvider.notifier).state++;
                  if (ctx.mounted) Navigator.pop(ctx);
                } catch (e) {
                  setLocal(() =>
                      error = e.toString().replaceFirst('Exception: ', ''));
                }
              },
              child: const Text('Save (audited)'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(adminRefreshProvider);
    final employees = ref.watch(employeesProvider).valueOrNull ?? const <Employee>[];
    final (from, to) = _range();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'daily', label: Text('Daily')),
                  ButtonSegment(value: 'weekly', label: Text('Weekly')),
                  ButtonSegment(value: 'monthly', label: Text('Monthly')),
                  ButtonSegment(value: 'custom', label: Text('Custom')),
                ],
                selected: {_preset},
                onSelectionChanged: (s) => setState(() => _preset = s.first),
              ),
              const SizedBox(height: 8),
              Text('${fmtDate(from)} → ${fmtDate(to)}'),
              if (_preset == 'custom') ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.calendar_month),
                        label: Text(fmtDate(_from)),
                        onPressed: () async {
                          final d = await showDatePicker(
                            context: context,
                            initialDate: _from,
                            firstDate: DateTime(2015),
                            lastDate: DateTime(2100),
                          );
                          if (d != null) setState(() => _from = d);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.calendar_month),
                        label: Text(fmtDate(_to)),
                        onPressed: () async {
                          final d = await showDatePicker(
                            context: context,
                            initialDate: _to,
                            firstDate: DateTime(2015),
                            lastDate: DateTime(2100),
                          );
                          if (d != null) setState(() => _to = d);
                        },
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    DropdownButton<String>(
                      value: _status,
                      items: const [
                        DropdownMenuItem(value: 'all', child: Text('All statuses')),
                        DropdownMenuItem(value: 'present', child: Text('Present')),
                        DropdownMenuItem(value: 'absent', child: Text('Absent')),
                        DropdownMenuItem(value: 'leave', child: Text('Leave')),
                        DropdownMenuItem(value: 'holiday', child: Text('Holiday')),
                        DropdownMenuItem(value: 'weekly_off', child: Text('Weekly Off')),
                      ],
                      onChanged: (v) => setState(() => _status = v ?? 'all'),
                    ),
                    const SizedBox(width: 12),
                    DropdownButton<String>(
                      value: _source,
                      items: const [
                        DropdownMenuItem(value: 'all', child: Text('All sources')),
                        DropdownMenuItem(value: 'AUTOMATIC', child: Text('Automatic')),
                        DropdownMenuItem(value: 'MANUAL', child: Text('Manual')),
                        DropdownMenuItem(value: 'ADMIN', child: Text('Admin')),
                      ],
                      onChanged: (v) => setState(() => _source = v ?? 'all'),
                    ),
                    const SizedBox(width: 12),
                    DropdownButton<String?>(
                      value: _employeeId,
                      hint: const Text('All employees'),
                      items: [
                        const DropdownMenuItem<String?>(
                            value: null, child: Text('All employees')),
                        for (final e in employees)
                          DropdownMenuItem<String?>(
                              value: e.id,
                              child: Text('${e.fullName} (${e.employeeCode})')),
                      ],
                      onChanged: (v) => setState(() => _employeeId = v),
                    ),
                  ],
                ),
              ),
              Wrap(spacing: 8, children: [
                FilterChip(
                  label: const Text('Late arrivals'),
                  selected: _lateOnly,
                  onSelected: (v) => setState(() => _lateOnly = v),
                ),
                FilterChip(
                  label: const Text('Early departures'),
                  selected: _earlyOnly,
                  onSelected: (v) => setState(() => _earlyOnly = v),
                ),
              ]),
            ],
          ),
        ),
        Expanded(
          child: FutureBuilder<List<AttendanceRecord>>(
            future: _load(),
            builder: (context, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snap.hasError) {
                return Center(child: Text('Error: ${snap.error}'));
              }
              final rows = snap.data ?? [];
              if (rows.isEmpty) {
                return const Center(
                    child: Text('No attendance records match these filters.'));
              }
              return ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: rows.length,
                itemBuilder: (_, i) {
                  final r = rows[i];
                  return Card(
                    child: ListTile(
                      title: Text(
                          '${r.employeeName} (${r.employeeCode}) • ${fmtDate(r.attendanceDate)}'),
                      subtitle: Text(
                        '${r.status.toUpperCase()}'
                        '${r.timeIn != null ? ' • In ${fmtTime(r.timeIn)}' : ''}'
                        '${r.timeOut != null ? ' • Out ${fmtTime(r.timeOut)}' : ''}'
                        '${r.workingMinutes > 0 ? ' • ${r.workingHours.toStringAsFixed(1)}h' : ''}'
                        '${r.lateMinutes > 0 ? ' • LATE ${r.lateMinutes}m' : ''}'
                        '${r.earlyDepartureMinutes > 0 ? ' • EARLY ${r.earlyDepartureMinutes}m' : ''}'
                        '${r.isOfflineRecord ? ' • offline-recorded' : ''}',
                      ),
                      trailing: Chip(label: Text(r.source)),
                      onTap: () => _editRecord(r),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }
}
