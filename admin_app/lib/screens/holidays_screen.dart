import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';

/// Holiday & leave administration:
/// * one-time / employee-specific holidays (all employees or one employee),
///   including past dates — attendance rows are created/updated and payroll
///   picks them up on recalculation;
/// * weekly offs are configured per employee in their work schedule;
/// * mark a single employee absent on a date;
/// * mark paid/unpaid leave over a date range.
class HolidaysScreen extends ConsumerStatefulWidget {
  const HolidaysScreen({super.key});

  @override
  ConsumerState<HolidaysScreen> createState() => _HolidaysScreenState();
}

class _HolidaysScreenState extends ConsumerState<HolidaysScreen> {
  Future<List<Map<String, dynamic>>> _loadHolidays() async {
    final rows = await SupabaseService.client
        .from('holidays')
        .select('*, employees(employee_code, full_name)')
        .order('holiday_date', ascending: false)
        .limit(200);
    return rows;
  }

  /// Add a holiday, or edit an existing one when [existing] is passed
  /// (date, name, applies-to and paid flag are all editable; the
  /// attendance rows the holiday created are rebuilt by the server).
  Future<void> _holidayDialog([Map<String, dynamic>? existing]) async {
    final employees =
        ref.read(employeesProvider).valueOrNull ?? const <Employee>[];
    var date = existing != null
        ? (DateTime.tryParse(existing['holiday_date'].toString()) ??
            DateTime.now())
        : DateTime.now();
    final nameC =
        TextEditingController(text: existing?['name']?.toString() ?? '');
    String? employeeId = existing?['employee_id']?.toString();
    var isPaid = existing == null || existing['is_paid'] == true;
    String? error;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(existing == null ? 'Add Holiday' : 'Edit Holiday'),
          content: SingleChildScrollView(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Holiday Date (past dates allowed)'),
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
                  TextField(
                    controller: nameC,
                    decoration: const InputDecoration(
                        labelText: 'Holiday Name',
                        border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String?>(
                    value: employeeId,
                    decoration: const InputDecoration(
                        labelText: 'Applies to',
                        border: OutlineInputBorder()),
                    items: [
                      const DropdownMenuItem<String?>(
                          value: null, child: Text('All employees')),
                      for (final e in employees)
                        DropdownMenuItem<String?>(
                            value: e.id,
                            child: Text('${e.fullName} (${e.employeeCode})')),
                    ],
                    onChanged: (v) => setLocal(() => employeeId = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Paid holiday'),
                    value: isPaid,
                    onChanged: (v) => setLocal(() => isPaid = v),
                  ),
                  if (error != null)
                    Text(error!,
                        style: TextStyle(
                            color: Theme.of(ctx).colorScheme.error)),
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
                if (nameC.text.trim().isEmpty) {
                  setLocal(() => error = 'Holiday name is required.');
                  return;
                }
                try {
                  if (existing == null) {
                    await SupabaseService.client
                        .rpc('admin_mark_holiday', params: {
                      'p_holiday_date': dateOnlyIso(date),
                      'p_name': nameC.text.trim(),
                      'p_employee_id': employeeId,
                      'p_is_paid': isPaid,
                      'p_holiday_type':
                          employeeId == null ? 'ONE_TIME' : 'EMPLOYEE_SPECIFIC',
                    });
                  } else {
                    await SupabaseService.client
                        .rpc('admin_update_holiday', params: {
                      'p_holiday_id': existing['id'],
                      'p_holiday_date': dateOnlyIso(date),
                      'p_name': nameC.text.trim(),
                      'p_employee_id': employeeId,
                      'p_is_paid': isPaid,
                    });
                  }
                  ref.read(adminRefreshProvider.notifier).state++;
                  if (ctx.mounted) Navigator.pop(ctx);
                } catch (e) {
                  setLocal(() =>
                      error = e.toString().replaceFirst('Exception: ', ''));
                }
              },
              child: Text(existing == null ? 'Mark Holiday' : 'Save Holiday'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _deleteHoliday(Map<String, dynamic> h) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete holiday?'),
        content: Text(
            'Delete "${h['name']}" (${h['holiday_date']})?\n\nThe holiday attendance rows created for it will also be removed. Recalculate salary afterwards if a payroll was already computed for an affected month.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    try {
      await SupabaseService.client.rpc('admin_delete_holiday',
          params: {'p_holiday_id': h['id']});
      ref.read(adminRefreshProvider.notifier).state++;
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Holiday deleted. Recalculate salary if needed.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Delete failed: $e')));
    }
  }

  Future<void> _markAbsent() async {
    final employees =
        ref.read(employeesProvider).valueOrNull ?? const <Employee>[];
    if (employees.isEmpty) return;
    var date = DateTime.now();
    String? employeeId = employees.first.id;
    final reasonC = TextEditingController();
    String? error;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Mark Employee Absent'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                value: employeeId,
                decoration: const InputDecoration(
                    labelText: 'Employee', border: OutlineInputBorder()),
                items: [
                  for (final e in employees)
                    DropdownMenuItem(
                        value: e.id,
                        child: Text('${e.fullName} (${e.employeeCode})'))
                ],
                onChanged: (v) => setLocal(() => employeeId = v),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Date'),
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
              TextField(
                controller: reasonC,
                decoration: const InputDecoration(
                    labelText: 'Reason (optional)', border: OutlineInputBorder()),
              ),
              if (error != null)
                Text(error!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                try {
                  await SupabaseService.client
                      .rpc('admin_mark_absent', params: {
                    'p_attendance_date': dateOnlyIso(date),
                    'p_employee_id': employeeId,
                    'p_reason': reasonC.text.trim().isEmpty
                        ? null
                        : reasonC.text.trim(),
                  });
                  ref.read(adminRefreshProvider.notifier).state++;
                  if (ctx.mounted) Navigator.pop(ctx);
                } catch (e) {
                  setLocal(() =>
                      error = e.toString().replaceFirst('Exception: ', ''));
                }
              },
              child: const Text('Mark Absent'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _markLeave() async {
    final employees =
        ref.read(employeesProvider).valueOrNull ?? const <Employee>[];
    if (employees.isEmpty) return;
    var start = DateTime.now();
    var end = DateTime.now();
    String? employeeId = employees.first.id;
    var leaveType = 'PAID';
    final reasonC = TextEditingController();
    String? error;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Mark Leave'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                value: employeeId,
                decoration: const InputDecoration(
                    labelText: 'Employee', border: OutlineInputBorder()),
                items: [
                  for (final e in employees)
                    DropdownMenuItem(
                        value: e.id,
                        child: Text('${e.fullName} (${e.employeeCode})'))
                ],
                onChanged: (v) => setLocal(() => employeeId = v),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('From'),
                subtitle: Text(fmtDate(start)),
                trailing: const Icon(Icons.calendar_month),
                onTap: () async {
                  final d = await showDatePicker(
                    context: ctx,
                    initialDate: start,
                    firstDate: DateTime(2015),
                    lastDate: DateTime(2100),
                  );
                  if (d != null) setLocal(() => start = d);
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('To'),
                subtitle: Text(fmtDate(end)),
                trailing: const Icon(Icons.calendar_month),
                onTap: () async {
                  final d = await showDatePicker(
                    context: ctx,
                    initialDate: end,
                    firstDate: DateTime(2015),
                    lastDate: DateTime(2100),
                  );
                  if (d != null) setLocal(() => end = d);
                },
              ),
              DropdownButtonFormField<String>(
                value: leaveType,
                decoration: const InputDecoration(
                    labelText: 'Leave Type', border: OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(value: 'PAID', child: Text('Paid')),
                  DropdownMenuItem(value: 'UNPAID', child: Text('Unpaid')),
                  DropdownMenuItem(value: 'SICK', child: Text('Sick')),
                  DropdownMenuItem(value: 'CASUAL', child: Text('Casual')),
                ],
                onChanged: (v) => setLocal(() => leaveType = v ?? 'PAID'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: reasonC,
                decoration: const InputDecoration(
                    labelText: 'Reason (optional)', border: OutlineInputBorder()),
              ),
              if (error != null)
                Text(error!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                try {
                  await SupabaseService.client
                      .rpc('admin_mark_leave', params: {
                    'p_employee_id': employeeId,
                    'p_start_date': dateOnlyIso(start),
                    'p_end_date': dateOnlyIso(end),
                    'p_leave_type': leaveType,
                    'p_reason': reasonC.text.trim().isEmpty
                        ? null
                        : reasonC.text.trim(),
                  });
                  ref.read(adminRefreshProvider.notifier).state++;
                  if (ctx.mounted) Navigator.pop(ctx);
                } catch (e) {
                  setLocal(() =>
                      error = e.toString().replaceFirst('Exception: ', ''));
                }
              },
              child: const Text('Mark Leave'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(adminRefreshProvider);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.icon(
                icon: const Icon(Icons.beach_access),
                label: const Text('Add Holiday'),
                onPressed: () => _holidayDialog(),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.cancel_outlined),
                label: const Text('Mark Absent'),
                onPressed: _markAbsent,
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.sick_outlined),
                label: const Text('Mark Leave'),
                onPressed: _markLeave,
              ),
            ],
          ),
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 16),
          child: Text(
              'Weekly offs are set per employee in Employees → Work Schedule. '
              'Holidays/leave may be entered for past dates; recalculate salary to apply them.'),
        ),
        Expanded(
          child: FutureBuilder<List<Map<String, dynamic>>>(
            future: _loadHolidays(),
            builder: (context, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snap.hasError) {
                return Center(child: Text('Error: ${snap.error}'));
              }
              final rows = snap.data ?? [];
              if (rows.isEmpty) {
                return const Center(child: Text('No holidays configured.'));
              }
              return ResponsiveCenter(
                maxWidth: 900,
                child: ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: rows.length,
                itemBuilder: (_, i) {
                  final h = rows[i];
                  final emp = h['employees'] is Map
                      ? Map<String, dynamic>.from(h['employees'] as Map)
                      : null;
                  return Card(
                    child: ListTile(
                      leading: const Icon(Icons.beach_access),
                      title: Text('${h['name']}'),
                      subtitle: Text(
                          '${h['holiday_date']} • ${h['holiday_type']}'
                          '${emp != null ? ' • ${emp['full_name']} (${emp['employee_code']})' : ' • All employees'}'
                          ' • ${h['is_paid'] == true ? 'Paid' : 'Unpaid'}'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: const Icon(Icons.edit, size: 20),
                            tooltip: 'Edit holiday',
                            onPressed: () => _holidayDialog(h),
                          ),
                          IconButton(
                            icon: const Icon(Icons.delete_outline, size: 20),
                            tooltip: 'Delete holiday',
                            color: Theme.of(context).colorScheme.error,
                            onPressed: () => _deleteHoliday(h),
                          ),
                        ],
                      ),
                      onTap: () => _holidayDialog(h),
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
