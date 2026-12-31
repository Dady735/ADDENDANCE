import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../providers.dart';
import '../widgets/attendance_dialogs.dart';

typedef _DashData = ({
  List<Employee> employees,
  Map<String, Map<String, dynamic>> summaries,
  List<AttendanceRecord> entries,
});

/// Main Dashboard (single tab):
/// year/month/employee filters, stat cards, quick Add Entry form,
/// a per-employee summary table for the month, and the full entries
/// table with edit/delete. Data comes from the attendance rows plus
/// the read-only get_employee_month_summary RPC (same numbers as the
/// employee profile summary), so weekly-offs/leaves are accurate.
class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  int _year = DateTime.now().year;
  int _month = DateTime.now().month;
  String? _employeeId; // null = all employees
  late Future<_DashData> _future;

  // Add Entry form state
  DateTime _entryDate = DateTime.now();
  String? _entryEmployeeId;
  TimeOfDay _entryIn = const TimeOfDay(hour: 9, minute: 0);
  TimeOfDay _entryOut = const TimeOfDay(hour: 18, minute: 0);
  bool _entryLeave = false;
  bool _saving = false;
  final _dateCtrl = TextEditingController();
  final _inCtrl = TextEditingController();
  final _outCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _future = _loadData();
    _dateCtrl.text = DateFormat('dd/MM/yyyy').format(_entryDate);
    _inCtrl.text = _fmtTimeOfDay(_entryIn);
    _outCtrl.text = _fmtTimeOfDay(_entryOut);
  }

  @override
  void dispose() {
    _dateCtrl.dispose();
    _inCtrl.dispose();
    _outCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  String _fmtTimeOfDay(TimeOfDay t) =>
      DateFormat('hh:mm a').format(DateTime(2000, 1, 1, t.hour, t.minute));

  String _fmtDur(int totalMinutes) {
    if (totalMinutes <= 0) return '0h';
    final h = totalMinutes ~/ 60;
    final m = totalMinutes % 60;
    if (h == 0) return '${m}m';
    return m == 0 ? '${h}h' : '${h}h ${m}m';
  }

  void _reload() {
    if (!mounted) return;
    setState(() => _future = _loadData());
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<_DashData> _loadData() async {
    final empRows = await SupabaseService.client
        .from('employees')
        .select()
        .order('full_name');
    final employees = (empRows as List)
        .map((r) => Employee.fromJson(Map<String, dynamic>.from(r as Map)))
        .toList();
    final filtered = _employeeId == null
        ? employees
        : employees.where((e) => e.id == _employeeId).toList();

    final monthDate = DateTime(_year, _month, 1);
    final summaries = <String, Map<String, dynamic>>{};
    await Future.wait(filtered.map((e) async {
      final res = await SupabaseService.client.rpc(
        'get_employee_month_summary',
        params: {
          'p_employee_id': e.id,
          'p_salary_month': dateOnlyIso(monthDate),
        },
      );
      if (res is Map) summaries[e.id] = Map<String, dynamic>.from(res);
    }));

    var q = SupabaseService.client
        .from('attendance')
        .select('*, employees(full_name, employee_code)');
    if (_employeeId != null) q = q.eq('employee_id', _employeeId!);
    final rows = await q
        .gte('attendance_date', dateOnlyIso(monthDate))
        .lte('attendance_date', dateOnlyIso(DateTime(_year, _month + 1, 0)))
        .order('attendance_date', ascending: false)
        .limit(500);
    final entries = (rows as List)
        .map((r) =>
            AttendanceRecord.fromJson(Map<String, dynamic>.from(r as Map)))
        .toList();

    return (employees: employees, summaries: summaries, entries: entries);
  }

  Future<void> _saveEntry() async {
    final empId = _entryEmployeeId;
    if (empId == null) {
      _snack('Select an employee first.');
      return;
    }
    final note = _noteCtrl.text.trim();
    if (!_entryLeave) {
      final inDt = combineDateTime(
          _entryDate, TimeOfDayValue(_entryIn.hour, _entryIn.minute));
      final outDt = combineDateTime(
          _entryDate, TimeOfDayValue(_entryOut.hour, _entryOut.minute));
      if (!outDt.isAfter(inDt)) {
        _snack('Out Time must be after In Time.');
        return;
      }
    }
    setState(() => _saving = true);
    try {
      if (_entryLeave) {
        await SupabaseService.client.rpc('admin_mark_leave', params: {
          'p_employee_id': empId,
          'p_start_date': dateOnlyIso(_entryDate),
          'p_end_date': dateOnlyIso(_entryDate),
          'p_leave_type': 'PAID',
          'p_reason': note.isEmpty ? 'Leave added from dashboard' : note,
        });
        _snack('Leave saved.');
      } else {
        final inDt = combineDateTime(
            _entryDate, TimeOfDayValue(_entryIn.hour, _entryIn.minute));
        final outDt = combineDateTime(
            _entryDate, TimeOfDayValue(_entryOut.hour, _entryOut.minute));
        await SupabaseService.client.rpc('admin_add_attendance', params: {
          'p_employee_id': empId,
          'p_attendance_date': dateOnlyIso(_entryDate),
          'p_time_in': inDt.toUtc().toIso8601String(),
          'p_time_out': outDt.toUtc().toIso8601String(),
          'p_status': 'present',
          'p_notes': note.isEmpty ? null : note,
          'p_reason': note.isEmpty ? null : note,
        });
        _snack('Entry saved.');
      }
      ref.read(adminRefreshProvider.notifier).state++;
      _noteCtrl.clear();
      _reload();
    } catch (e) {
      _snack('Save failed: ${e.toString().replaceFirst('Exception: ', '')}');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _confirmDelete(AttendanceRecord r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this entry?'),
        content: Text(
            '${r.employeeName} (${r.employeeCode}) - ${fmtDate(r.attendanceDate)}\nThis entry will be removed. This cannot be undone from the app.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await SupabaseService.client.rpc('admin_delete_attendance', params: {
        'p_attendance_id': r.id,
        'p_reason': 'Deleted from dashboard',
      });
      ref.read(adminRefreshProvider.notifier).state++;
      _snack('Entry deleted.');
      _reload();
    } catch (e) {
      _snack('Delete failed: ${e.toString().replaceFirst('Exception: ', '')}');
    }
  }

  Color _statusColor(String s) => switch (s) {
        'present' => Colors.green.shade700,
        'half_day' => Colors.blue.shade700,
        'absent' => Colors.red.shade700,
        'leave' => Colors.amber.shade900,
        'holiday' => Colors.purple.shade700,
        _ => Colors.grey.shade700,
      };

  @override
  Widget build(BuildContext context) {
    ref.listen(adminRefreshProvider, (prev, next) => _reload());
    return RefreshIndicator(
      onRefresh: () async {
        _future = _loadData();
        if (mounted) setState(() {});
        await _future;
      },
      child: FutureBuilder<_DashData>(
        future: _future,
        builder: (context, snap) {
          if (snap.data == null &&
              snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError && snap.data == null) {
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              children: [
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('Could not load dashboard: ${snap.error}'),
                ),
              ],
            );
          }
          final data = snap.data!;
          final loading =
              snap.connectionState == ConnectionState.waiting;
          return ResponsiveCenter(
            maxWidth: 1100,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(16),
              children: [
                if (loading) const LinearProgressIndicator(),
                _filtersCard(data),
                const SizedBox(height: 16),
                _statsGrid(data),
                const SizedBox(height: 16),
                _addEntryCard(data),
                const SizedBox(height: 16),
                _summaryCard(data),
                const SizedBox(height: 16),
                _entriesCard(data),
                const SizedBox(height: 24),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _filtersCard(_DashData data) {
    final nowYear = DateTime.now().year;
    final years = [for (var y = nowYear - 2; y <= nowYear + 1; y++) y];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Wrap(
          spacing: 16,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.end,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('YEAR',
                    style: Theme.of(context).textTheme.bodySmall),
                DropdownButton<int>(
                  value: _year,
                  items: [
                    for (final y in years)
                      DropdownMenuItem(value: y, child: Text('$y'))
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() {
                      _year = v;
                      _future = _loadData();
                    });
                  },
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('MONTH',
                    style: Theme.of(context).textTheme.bodySmall),
                DropdownButton<int>(
                  value: _month,
                  items: [
                    for (var m = 1; m <= 12; m++)
                      DropdownMenuItem(
                          value: m,
                          child: Text(DateFormat('MMMM')
                              .format(DateTime(2026, m, 1))))
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    setState(() {
                      _month = v;
                      _future = _loadData();
                    });
                  },
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('EMPLOYEE',
                    style: Theme.of(context).textTheme.bodySmall),
                DropdownButton<String?>(
                  value: _employeeId,
                  items: [
                    const DropdownMenuItem<String?>(
                        value: null, child: Text('All Employees')),
                    for (final e in data.employees)
                      DropdownMenuItem(
                          value: e.id, child: Text(e.fullName)),
                  ],
                  onChanged: (v) => setState(() {
                    _employeeId = v;
                    _future = _loadData();
                  }),
                ),
              ],
            ),
            FilledButton.icon(
              onPressed: _reload,
              icon: const Icon(Icons.refresh),
              label: const Text('Refresh'),
            ),
            OutlinedButton(
              onPressed: () => setState(() {
                _year = DateTime.now().year;
                _month = DateTime.now().month;
                _employeeId = null;
                _future = _loadData();
              }),
              child: const Text('Clear Filters'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statsGrid(_DashData data) {
    int sumInt(String k) => data.summaries.values.fold<int>(
        0, (a, s) => a + (((s[k] as num?) ?? 0).toInt()));
    final workingMins = data.summaries.values.fold<double>(
            0, (a, s) => a + (((s['total_working_hours'] as num?) ?? 0).toDouble())) *
        60;
    final stats = <(String, String)>[
      ('EMPLOYEES', '${data.summaries.length}'),
      ('WORKING TIME', _fmtDur(workingMins.round())),
      ('ENTRIES', '${data.entries.length}'),
      ('LEAVES', '${sumInt('paid_leave_days') + sumInt('unpaid_leave_days')}'),
      ('WEEKLY OFF', '${sumInt('weekly_off_days')}'),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final cols = w >= 1000 ? 5 : (w >= 600 ? 3 : 2);
        return GridView.count(
          crossAxisCount: cols,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: cols >= 5 ? 2.1 : 1.9,
          children: [
            for (final (label, value) in stats)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(label,
                          style: Theme.of(context).textTheme.bodySmall),
                      const SizedBox(height: 4),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(value,
                            style: Theme.of(context)
                                .textTheme
                                .titleLarge
                                ?.copyWith(fontWeight: FontWeight.bold)),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _addEntryCard(_DashData data) {
    final textStyle = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.add_circle_outline),
                const SizedBox(width: 8),
                Text('Add Entry', style: textStyle.titleMedium),
                const SizedBox(width: 8),
                const Chip(label: Text('New record')),
              ],
            ),
            const SizedBox(height: 16),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                SizedBox(
                  width: 170,
                  child: TextFormField(
                    controller: _dateCtrl,
                    readOnly: true,
                    decoration: const InputDecoration(
                      labelText: 'Date',
                      prefixIcon: Icon(Icons.calendar_month),
                      border: OutlineInputBorder(),
                    ),
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _entryDate,
                        firstDate: DateTime(2015),
                        lastDate: DateTime(2100),
                      );
                      if (picked != null && mounted) {
                        setState(() {
                          _entryDate = picked;
                          _dateCtrl.text =
                              DateFormat('dd/MM/yyyy').format(picked);
                        });
                      }
                    },
                  ),
                ),
                SizedBox(
                  width: 220,
                  child: DropdownButtonFormField<String?>(
                    value: _entryEmployeeId,
                    decoration: const InputDecoration(
                      labelText: 'Employee',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final e in data.employees)
                        DropdownMenuItem(value: e.id, child: Text(e.fullName)),
                    ],
                    onChanged: data.employees.isEmpty
                        ? null
                        : (v) => setState(() => _entryEmployeeId = v),
                  ),
                ),
                SizedBox(
                  width: 150,
                  child: TextFormField(
                    controller: _inCtrl,
                    readOnly: true,
                    enabled: !_entryLeave,
                    decoration: const InputDecoration(
                      labelText: 'In Time',
                      prefixIcon: Icon(Icons.schedule),
                      border: OutlineInputBorder(),
                    ),
                    onTap: _entryLeave
                        ? null
                        : () async {
                            final t = await showTimePicker(
                                context: context, initialTime: _entryIn);
                            if (t != null && mounted) {
                              setState(() {
                                _entryIn = t;
                                _inCtrl.text = t.format(context);
                              });
                            }
                          },
                  ),
                ),
                SizedBox(
                  width: 150,
                  child: TextFormField(
                    controller: _outCtrl,
                    readOnly: true,
                    enabled: !_entryLeave,
                    decoration: const InputDecoration(
                      labelText: 'Out Time',
                      prefixIcon: Icon(Icons.logout),
                      border: OutlineInputBorder(),
                    ),
                    onTap: _entryLeave
                        ? null
                        : () async {
                            final t = await showTimePicker(
                                context: context, initialTime: _entryOut);
                            if (t != null && mounted) {
                              setState(() {
                                _entryOut = t;
                                _outCtrl.text = t.format(context);
                              });
                            }
                          },
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Checkbox(
                      value: _entryLeave,
                      onChanged: (v) =>
                          setState(() => _entryLeave = v ?? false),
                    ),
                    const Text('Leave (Chutti)'),
                  ],
                ),
                SizedBox(
                  width: 220,
                  child: TextFormField(
                    controller: _noteCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Note (optional)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: _saving ? null : _saveEntry,
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.save),
              label: const Text('Save Entry'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _summaryCard(_DashData data) {
    final bold = const TextStyle(fontWeight: FontWeight.bold);
    int sInt(Map<String, dynamic> s, String k) =>
        ((s[k] as num?) ?? 0).toInt();
    int totalLeaveOf(Map<String, dynamic> s) =>
        sInt(s, 'paid_leave_days') + sInt(s, 'unpaid_leave_days');
    final filtered = _employeeId == null
        ? data.employees
        : data.employees.where((e) => e.id == _employeeId).toList();
    var tPresent = 0, tLeave = 0, tWeekly = 0, tTotal = 0;
    var tWorkingMins = 0.0;
    for (final e in filtered) {
      final s = data.summaries[e.id] ?? const <String, dynamic>{};
      tPresent += sInt(s, 'present_days');
      tLeave += totalLeaveOf(s);
      tWeekly += sInt(s, 'weekly_off_days');
      tTotal += totalLeaveOf(s) + sInt(s, 'weekly_off_days');
      tWorkingMins += ((s['total_working_hours'] as num?) ?? 0).toDouble() * 60;
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.people_outline),
                const SizedBox(width: 8),
                Text('Employee Summary',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(width: 8),
                Chip(label: Text('${filtered.length} employee${filtered.length == 1 ? '' : 's'}')),
              ],
            ),
            const SizedBox(height: 12),
            if (filtered.isEmpty)
              const Text('No employees found.')
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('EMPLOYEE')),
                    DataColumn(label: Text('PRESENT')),
                    DataColumn(label: Text('LEAVE')),
                    DataColumn(label: Text('WEEKLY OFF')),
                    DataColumn(label: Text('TOTAL OFF')),
                    DataColumn(label: Text('WORKING TIME')),
                  ],
                  rows: [
                    for (final e in filtered)
                      DataRow(cells: [
                        DataCell(Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(e.fullName, style: bold),
                            Text(e.employeeCode,
                                style: Theme.of(context).textTheme.bodySmall),
                          ],
                        )),
                        DataCell(Text(
                            '${sInt(data.summaries[e.id] ?? const {}, 'present_days')}')),
                        DataCell(Text(
                            '${totalLeaveOf(data.summaries[e.id] ?? const {})}')),
                        DataCell(Text(
                            '${sInt(data.summaries[e.id] ?? const {}, 'weekly_off_days')}')),
                        DataCell(Text(
                            '${totalLeaveOf(data.summaries[e.id] ?? const {}) + sInt(data.summaries[e.id] ?? const {}, 'weekly_off_days')}')),
                        DataCell(Text(_fmtDur(
                            ((((data.summaries[e.id]?['total_working_hours'] as num?) ?? 0).toDouble()) *
                                    60)
                                .round()))),
                      ]),
                    DataRow(cells: [
                      const DataCell(Text('TOTAL', style: TextStyle(fontWeight: FontWeight.bold))),
                      DataCell(Text('$tPresent', style: bold)),
                      DataCell(Text('$tLeave', style: bold)),
                      DataCell(Text('$tWeekly', style: bold)),
                      DataCell(Text('$tTotal', style: bold)),
                      DataCell(Text(_fmtDur(tWorkingMins.round()), style: bold)),
                    ]),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _entriesCard(_DashData data) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.list_alt),
                const SizedBox(width: 8),
                Text('All Entries',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(width: 8),
                Chip(label: Text('${data.entries.length} record${data.entries.length == 1 ? '' : 's'}')),
              ],
            ),
            const SizedBox(height: 12),
            if (data.entries.isEmpty)
              const Text('No entries for this month/filter.')
            else
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  columns: const [
                    DataColumn(label: Text('DATE')),
                    DataColumn(label: Text('EMPLOYEE')),
                    DataColumn(label: Text('IN')),
                    DataColumn(label: Text('OUT')),
                    DataColumn(label: Text('STATUS')),
                    DataColumn(label: Text('WORKING')),
                    DataColumn(label: Text('NOTE')),
                    DataColumn(label: Text('ACTIONS')),
                  ],
                  rows: [
                    for (final r in data.entries)
                      DataRow(cells: [
                        DataCell(Text(
                            DateFormat('yyyy-MM-dd').format(r.attendanceDate))),
                        DataCell(Text(r.employeeName.isNotEmpty
                            ? r.employeeName
                            : r.employeeCode)),
                        DataCell(Text(r.timeIn != null
                            ? DateFormat('hh:mm a').format(r.timeIn!.toLocal())
                            : '—')),
                        DataCell(Text(r.timeOut != null
                            ? DateFormat('hh:mm a')
                                .format(r.timeOut!.toLocal())
                            : '—')),
                        DataCell(Chip(
                          label: Text(r.status.toUpperCase(),
                              style: const TextStyle(
                                  color: Colors.white, fontSize: 11)),
                          backgroundColor: _statusColor(r.status),
                          visualDensity: VisualDensity.compact,
                        )),
                        DataCell(Text(r.workingMinutes > 0
                            ? _fmtDur(r.workingMinutes)
                            : '—')),
                        DataCell(SizedBox(
                          width: 150,
                          child: Text(r.notes ?? '—',
                              overflow: TextOverflow.ellipsis),
                        )),
                        DataCell(Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.edit, size: 18),
                              tooltip: 'Edit',
                              onPressed: () async {
                                await showEditAttendanceDialog(
                                    context, ref, r);
                                _reload();
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.close, size: 18),
                              color: Theme.of(context).colorScheme.error,
                              tooltip: 'Delete',
                              onPressed: () => _confirmDelete(r),
                            ),
                          ],
                        )),
                      ]),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
