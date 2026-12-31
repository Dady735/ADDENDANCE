import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../providers.dart';
import '../widgets/employee_dialogs.dart';
import '../widgets/attendance_dialogs.dart';

/// Per-employee view: profile, effective-dated schedules and salary
/// settings, attendance history and monthly salary calculation with
/// full deduction breakdown (formula text from the database).
class EmployeeDetailScreen extends ConsumerStatefulWidget {
  final Employee employee;
  const EmployeeDetailScreen({super.key, required this.employee});

  @override
  ConsumerState<EmployeeDetailScreen> createState() =>
      _EmployeeDetailScreenState();
}

class _EmployeeDetailScreenState extends ConsumerState<EmployeeDetailScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs;
  DateTime _salaryMonth = DateTime(DateTime.now().year, DateTime.now().month, 1);
  bool _calculating = false;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 4, vsync: this);
  }

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _calculate() async {
    setState(() => _calculating = true);
    try {
      final res = await SupabaseService.client.rpc(
        'calculate_monthly_salary',
        params: {
          'p_employee_id': widget.employee.id,
          'p_salary_month': dateOnlyIso(_salaryMonth),
        },
      );
      ref.read(adminRefreshProvider.notifier).state++;
      if (!mounted) return;
      final payable =
          res is Map ? res['final_payable']?.toString() ?? '—' : '—';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Salary calculated. Final payable: $payable')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Calculation failed: $e')));
    } finally {
      if (mounted) setState(() => _calculating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(adminRefreshProvider);
    final emp = widget.employee;
    return Scaffold(
      appBar: AppBar(
        title: Text('${emp.fullName} (${emp.employeeCode})'),
        bottom: TabBar(
          controller: _tabs,
          isScrollable: true,
          tabs: const [
            Tab(text: 'Profile'),
            Tab(text: 'Schedule'),
            Tab(text: 'Attendance'),
            Tab(text: 'Salary'),
          ],
        ),
      ),
      body: ResponsiveCenter(
        maxWidth: 900,
        child: TabBarView(
          controller: _tabs,
          children: [
            _profileTab(context, emp),
            _scheduleTab(context, emp),
            _attendanceTab(emp),
            _salaryTab(context, emp),
          ],
        ),
      ),
    );
  }

  Widget _profileTab(BuildContext context, Employee emp) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(emp.fullName,
                    style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                Text('Employee ID: ${emp.employeeCode}'),
                Text('Phone: ${emp.phoneNumber ?? '—'}'),
                Text('Joining Date: ${fmtDate(emp.joiningDate)}'),
                Text('Status: ${emp.employmentStatus.toUpperCase()}'),
                Text('Salary Type: ${emp.salaryType.toUpperCase()}'),
                if (emp.salaryType == 'monthly')
                  Text('Monthly Salary: ${fmtMoney(emp.monthlySalary)}'),
                if (emp.salaryType == 'daily')
                  Text('Daily Wage: ${fmtMoney(emp.dailySalary)}'),
                if (emp.salaryType == 'hourly')
                  Text('Hourly Wage: ${fmtMoney(emp.hourlySalary)}'),
                Text('Working Days/Month: ${emp.workingDaysPerMonth}'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.icon(
            icon: const Icon(Icons.edit),
            label: const Text('Edit Employee'),
            onPressed: () => showEditEmployeeDialog(context, ref, emp),
          ),
          OutlinedButton.icon(
            icon: const Icon(Icons.key),
            label: const Text('Reset Password'),
            onPressed: () => showResetPasswordDialog(context, ref, emp),
          ),
          OutlinedButton.icon(
            icon: const Icon(Icons.schedule),
            label: const Text('Work Schedule'),
            onPressed: () => showScheduleDialog(context, ref, emp),
          ),
          OutlinedButton.icon(
            icon: const Icon(Icons.payments),
            label: const Text('Salary & Policies'),
            onPressed: () => showSalarySettingsDialog(context, ref, emp),
          ),
        ]),
      ],
    );
  }

  Widget _scheduleTab(BuildContext context, Employee emp) {
    return FutureBuilder<List<dynamic>>(
      future: SupabaseService.client
          .from('work_schedules')
          .select()
          .eq('employee_id', emp.id)
          .order('effective_from', ascending: false),
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snap.hasError) return Center(child: Text('Error: ${snap.error}'));
        final rows = snap.data ?? [];
        if (rows.isEmpty) {
          return const Center(child: Text('No schedule rows found.'));
        }
        const dayNames = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            for (final r in rows)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.schedule),
                  title: Text(
                      '${r['shift_start'].toString().substring(0, 5)} – ${r['shift_end'].toString().substring(0, 5)}  •  Grace ${r['grace_period_minutes']} min'),
                  subtitle: Text(
                      'Weekly off: ${((r['weekly_off'] as List?) ?? []).map((d) => dayNames[(d as num).toInt()]).join(', ')}\nEffective from ${r['effective_from']}'),
                  trailing: const Icon(Icons.edit, size: 20),
                  onTap: () => showScheduleDialog(context, ref, emp,
                      initial: WorkSchedule.fromJson(
                          Map<String, dynamic>.from(r as Map))),
                ),
              ),
            const SizedBox(height: 12),
            const Text(
                'Historical attendance always uses the schedule effective on its own date — later schedule changes never rewrite the past.'),
          ],
        );
      },
    );
  }

  Widget _attendanceTab(Employee emp) {
    return FutureBuilder<List<dynamic>>(
      future: SupabaseService.client
          .from('attendance')
          .select()
          .eq('employee_id', emp.id)
          .order('attendance_date', ascending: false)
          .limit(200),
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snap.hasError) return Center(child: Text('Error: ${snap.error}'));
        final rows = (snap.data ?? [])
            .map((r) => AttendanceRecord.fromJson(
                Map<String, dynamic>.from(r as Map)))
            .toList();
        if (rows.isEmpty) {
          return const Center(child: Text('No attendance yet.'));
        }
        return ListView.builder(
          padding: const EdgeInsets.all(12),
          itemCount: rows.length,
          itemBuilder: (_, i) {
            final r = rows[i];
            return Card(
              child: ListTile(
                title: Text(
                    '${fmtDate(r.attendanceDate)} • ${r.status.toUpperCase()}'),
                subtitle: Text(
                    'In ${fmtTime(r.timeIn)} • Out ${fmtTime(r.timeOut)} • ${r.workingHours.toStringAsFixed(1)}h'
                    '${r.lateMinutes > 0 ? ' • Late ${r.lateMinutes}m' : ''}'
                    '${r.earlyDepartureMinutes > 0 ? ' • Early ${r.earlyDepartureMinutes}m' : ''}'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Chip(label: Text(r.source)),
                    IconButton(
                      icon: const Icon(Icons.edit, size: 20),
                      tooltip: 'Edit attendance (audited)',
                      onPressed: () =>
                          showEditAttendanceDialog(context, ref, r),
                    ),
                  ],
                ),
                onTap: () => showEditAttendanceDialog(context, ref, r),
              ),
            );
          },
        );
      },
    );
  }

  Future<(Map<String, dynamic>?, List<dynamic>)> _loadSalary(Employee emp) async {
    final rec = await SupabaseService.client
        .from('salary_records')
        .select()
        .eq('employee_id', emp.id)
        .eq('salary_month', dateOnlyIso(_salaryMonth))
        .maybeSingle();
    final ded = await SupabaseService.client
        .from('salary_deductions')
        .select()
        .eq('employee_id', emp.id)
        .eq('salary_month', dateOnlyIso(_salaryMonth))
        .order('created_at');
    return (rec, ded);
  }

  Widget _salaryTab(BuildContext context, Employee emp) {
    return FutureBuilder<(Map<String, dynamic>?, List<dynamic>)>(
      future: _loadSalary(emp),
      builder: (context, snap) {
        if (snap.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snap.hasError) return Center(child: Text('Error: ${snap.error}'));
        final (recMap, deductions) = snap.data!;
        final record =
            recMap == null ? null : SalaryRecord.fromJson(recMap);
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Month: ${DateFormat('MMMM yyyy').format(_salaryMonth)}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.calendar_month),
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _salaryMonth,
                      firstDate: DateTime(2020),
                      lastDate: DateTime(2100),
                    );
                    if (picked != null) {
                      setState(() => _salaryMonth =
                          DateTime(picked.year, picked.month, 1));
                    }
                  },
                ),
              ],
            ),
            FilledButton.icon(
              onPressed: _calculating ? null : _calculate,
              icon: _calculating
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.calculate),
              label: const Text('Calculate Monthly Salary'),
            ),
            const SizedBox(height: 16),
            if (record == null)
              const Card(
                child: ListTile(
                  title: Text('No salary record for this month yet.'),
                  subtitle:
                      Text('Tap "Calculate Monthly Salary" to compute it from attendance.'),
                ),
              )
            else ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Salary Record',
                          style: Theme.of(context).textTheme.titleMedium),
                      const SizedBox(height: 8),
                      Text('Base Salary: ${fmtMoney(record.baseSalary)}'),
                      Text(
                          'Present: ${record.presentDays} • Absent: ${record.absentDays} • Paid Holidays: ${record.paidHolidays}'),
                      Text(
                          'Paid Leave: ${record.paidLeaveDays} • Unpaid Leave: ${record.unpaidLeaveDays}'),
                      Text('Absent Deduction: ${fmtMoney(record.absentDeduction)}'),
                      Text('Late Deduction: ${fmtMoney(record.lateDeduction)}'),
                      Text(
                          'Early Departure Deduction: ${fmtMoney(record.earlyDepartureDeduction)}'),
                      Text(
                          'Other Adjustments: ${fmtMoney(record.otherAdjustments)}'),
                      Text('Overtime: ${fmtMoney(record.overtimeAmount)}'),
                      const Divider(),
                      Text('FINAL PAYABLE: ${fmtMoney(record.finalPayable)}',
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(fontWeight: FontWeight.bold)),
                      if (record.calculatedAt != null)
                        Text('Calculated: ${fmtDateTime(record.calculatedAt)}'),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Text('Deduction Breakdown',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              if (deductions.isEmpty)
                const Text('No deduction rows.')
              else
                for (final d in deductions)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.remove_circle_outline),
                      title: Text(
                          '${d['deduction_type']} • ${fmtMoney((d['amount'] as num?) ?? 0)}'),
                      subtitle: Text('${d['formula_text'] ?? ''}'),
                    ),
                  ),
            ],
          ],
        );
      },
    );
  }
}
