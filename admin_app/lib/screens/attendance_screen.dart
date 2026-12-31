import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../widgets/attendance_dialogs.dart';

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

  @override
  Widget build(BuildContext context) {
    ref.watch(adminRefreshProvider);
    final employees = ref.watch(employeesProvider).valueOrNull ?? const <Employee>[];
    final (from, to) = _range();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: ResponsiveCenter(
            maxWidth: 1000,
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
              return ResponsiveCenter(
                maxWidth: 1000,
                child: ListView.builder(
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
                      onTap: () => showEditAttendanceDialog(context, ref, r),
                    ),
                  );
                },
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}
