import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';

const salaryTypes = ['monthly', 'daily', 'hourly'];
const deductionPolicies = ['NONE', 'FIXED', 'PER_MINUTE', 'DOUBLE_PER_MINUTE', 'PER_HOUR'];

String policyLabel(String p) => switch (p) {
      'FIXED' => 'Fixed amount',
      'PER_MINUTE' => 'Per minute',
      'DOUBLE_PER_MINUTE' => 'Double per minute',
      'PER_HOUR' => 'Per hour',
      _ => 'No deduction',
    };

double _parse(String s) => double.tryParse(s.trim()) ?? 0;

Widget _numField(TextEditingController c, String label, {String? hint}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      controller: c,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      decoration: InputDecoration(
          labelText: label, hintText: hint, border: const OutlineInputBorder()),
      validator: (v) =>
          (v == null || v.isEmpty) ? 'Required' : null,
    ),
  );
}

Widget _textField(TextEditingController c, String label,
    {String? hint,
    bool required = true,
    bool obscure = false,
    List<String>? autofillHints}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextFormField(
      controller: c,
      obscureText: obscure,
      autofillHints: autofillHints,
      decoration: InputDecoration(
          labelText: label, hintText: hint, border: const OutlineInputBorder()),
      validator: (v) =>
          (required && (v == null || v.trim().isEmpty)) ? 'Required' : null,
    ),
  );
}

Future<DateTime?> _pickDate(BuildContext ctx, DateTime initial) async {
  return showDatePicker(
    context: ctx,
    initialDate: initial,
    firstDate: DateTime(2015),
    lastDate: DateTime(2100),
  );
}

Future<TimeOfDay?> _pickTime(BuildContext ctx, TimeOfDay initial) async {
  return showTimePicker(context: ctx, initialTime: initial);
}

String _hhmm(TimeOfDay t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';

TimeOfDay _hmsToTod(String s) {
  final parts = s.split(':');
  return TimeOfDay(
    hour: int.tryParse(parts.isNotEmpty ? parts[0] : '') ?? 9,
    minute: parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0,
  );
}

/// Add-employee dialog. Creates the Supabase Auth account, employee row,
/// initial work schedule and salary settings in one RPC transaction.
Future<void> showAddEmployeeDialog(BuildContext context, WidgetRef ref) async {
  final codeC = TextEditingController();
  final nameC = TextEditingController();
  final phoneC = TextEditingController();
  final passC = TextEditingController();
  final monthlyC = TextEditingController(text: '0');
  final dailyC = TextEditingController(text: '0');
  final hourlyC = TextEditingController(text: '0');
  final workDaysC = TextEditingController(text: '26');
  final lateAmtC = TextEditingController(text: '0');
  final earlyAmtC = TextEditingController(text: '0');
  var salaryType = 'monthly';
  var latePolicy = 'NONE';
  var earlyPolicy = 'NONE';
  var grace = 15;
  var shiftStart = const TimeOfDay(hour: 9, minute: 0);
  var shiftEnd = const TimeOfDay(hour: 18, minute: 0);
  var joining = DateTime.now();
  var effective = DateTime.now();
  final weeklyOff = <int, bool>{0: true, 1: false, 2: false, 3: false, 4: false, 5: false, 6: false};
  var paidHoliday = true;
  var paidLeave = true;
  var overtime = false;
  String? error;
  const dayNames = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
  final autofillKey = GlobalKey<AutofillGroupState>();

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: const Text('Add Employee'),
        content: AutofillGroup(
          key: autofillKey,
          child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _textField(codeC, 'Employee ID (login ID)', hint: 'e.g. EMP001', autofillHints: const [AutofillHints.username]),
                _textField(nameC, 'Full Name', autofillHints: const [AutofillHints.name]),
                _textField(phoneC, 'Phone Number', required: false, autofillHints: const [AutofillHints.telephoneNumber]),
                _textField(passC, 'Initial Password (min 6 chars)', hint: 'Employee will use this to log in', obscure: true, autofillHints: const [AutofillHints.newPassword]),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Joining Date'),
                  subtitle: Text(fmtDate(joining)),
                  trailing: const Icon(Icons.calendar_month),
                  onTap: () async {
                    final d = await _pickDate(ctx, joining);
                    if (d != null) setLocal(() => joining = d);
                  },
                ),
                DropdownButtonFormField<String>(
                  value: salaryType,
                  decoration: const InputDecoration(
                      labelText: 'Salary Type', border: OutlineInputBorder()),
                  items: [for (final t in salaryTypes) DropdownMenuItem(value: t, child: Text(t.toUpperCase()))],
                  onChanged: (v) => setLocal(() => salaryType = v ?? 'monthly'),
                ),
                const SizedBox(height: 12),
                if (salaryType == 'monthly') _numField(monthlyC, 'Monthly Salary (PKR)'),
                if (salaryType == 'daily') _numField(dailyC, 'Daily Wage (PKR)'),
                if (salaryType == 'hourly') _numField(hourlyC, 'Hourly Wage (PKR)'),
                _numField(workDaysC, 'Working Days per Month'),
                const Divider(height: 24),
                const Text('Work Schedule', style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Shift'),
                  subtitle: Text('${shiftStart.format(ctx)} – ${shiftEnd.format(ctx)}'),
                  trailing: const Icon(Icons.schedule),
                  onTap: () async {
                    final s = await _pickTime(ctx, shiftStart);
                    if (s != null) setLocal(() => shiftStart = s);
                    if (!ctx.mounted) return;
                    final e = await _pickTime(ctx, shiftEnd);
                    if (e != null) setLocal(() => shiftEnd = e);
                  },
                ),
                DropdownButtonFormField<int>(
                  value: grace,
                  decoration: const InputDecoration(
                      labelText: 'Grace Period (minutes)', border: OutlineInputBorder()),
                  items: [for (final g in [0, 5, 10, 15, 20, 30]) DropdownMenuItem(value: g, child: Text('$g min'))],
                  onChanged: (v) => setLocal(() => grace = v ?? 15),
                ),
                const SizedBox(height: 8),
                const Text('Weekly Off Days'),
                Wrap(
                  spacing: 4,
                  children: [
                    for (var d = 0; d < 7; d++)
                      FilterChip(
                        label: Text(dayNames[d].substring(0, 3)),
                        selected: weeklyOff[d] ?? false,
                        onSelected: (v) => setLocal(() => weeklyOff[d] = v),
                      ),
                  ],
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Schedule Effective From'),
                  subtitle: Text(fmtDate(effective)),
                  trailing: const Icon(Icons.calendar_month),
                  onTap: () async {
                    final d = await _pickDate(ctx, effective);
                    if (d != null) setLocal(() => effective = d);
                  },
                ),
                const Divider(height: 24),
                const Text('Deduction Policies', style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  value: latePolicy,
                  decoration: const InputDecoration(
                      labelText: 'Late Arrival Policy', border: OutlineInputBorder()),
                  items: [for (final p in deductionPolicies) DropdownMenuItem(value: p, child: Text(policyLabel(p)))],
                  onChanged: (v) => setLocal(() => latePolicy = v ?? 'NONE'),
                ),
                const SizedBox(height: 12),
                _numField(lateAmtC, 'Late Penalty Amount (PKR)'),
                DropdownButtonFormField<String>(
                  value: earlyPolicy,
                  decoration: const InputDecoration(
                      labelText: 'Early Departure Policy', border: OutlineInputBorder()),
                  items: [for (final p in deductionPolicies) DropdownMenuItem(value: p, child: Text(policyLabel(p)))],
                  onChanged: (v) => setLocal(() => earlyPolicy = v ?? 'NONE'),
                ),
                const SizedBox(height: 12),
                _numField(earlyAmtC, 'Early Departure Penalty (PKR)'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Holidays are paid'),
                  value: paidHoliday,
                  onChanged: (v) => setLocal(() => paidHoliday = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Leave is paid'),
                  value: paidLeave,
                  onChanged: (v) => setLocal(() => paidLeave = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Overtime enabled'),
                  value: overtime,
                  onChanged: (v) => setLocal(() => overtime = v),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(error!,
                        style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
                  ),
              ],
            ),
          ),
        ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              try {
                autofillKey.currentState?.finishAutofillContext();
              } catch (_) {}
              try {
                await SupabaseService.client.rpc('admin_create_employee', params: {
                  'p_employee_code': codeC.text.trim(),
                  'p_full_name': nameC.text.trim(),
                  'p_phone_number': phoneC.text.trim().isEmpty ? null : phoneC.text.trim(),
                  'p_joining_date': dateOnlyIso(joining),
                  'p_password': passC.text,
                  'p_salary_type': salaryType,
                  'p_monthly_salary': _parse(monthlyC.text),
                  'p_daily_salary': _parse(dailyC.text),
                  'p_hourly_salary': _parse(hourlyC.text),
                  'p_working_days_per_month': _parse(workDaysC.text),
                  'p_shift_start': _hhmm(shiftStart),
                  'p_shift_end': _hhmm(shiftEnd),
                  'p_grace_period_minutes': grace,
                  'p_weekly_off': [for (var d = 0; d < 7; d++) if (weeklyOff[d] ?? false) d],
                  'p_late_policy': latePolicy,
                  'p_late_penalty_amount': _parse(lateAmtC.text),
                  'p_early_departure_policy': earlyPolicy,
                  'p_early_departure_penalty_amount': _parse(earlyAmtC.text),
                  'p_paid_holiday': paidHoliday,
                  'p_paid_leave': paidLeave,
                  'p_overtime_enabled': overtime,
                  'p_overtime_multiplier': 1.0,
                  'p_effective_from': dateOnlyIso(effective),
                });
                ref.read(adminRefreshProvider.notifier).state++;
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (e) {
                setLocal(() => error = e.toString().replaceFirst('Exception: ', ''));
              }
            },
            child: const Text('Create Employee'),
          ),
        ],
      ),
    ),
  );
}

/// Edit basic employee fields / activation / salary amounts on the
/// employees row (historical salary settings stay as versioned rows).
Future<void> showEditEmployeeDialog(
    BuildContext context, WidgetRef ref, Employee emp) async {
  final codeC = TextEditingController(text: emp.employeeCode);
  final nameC = TextEditingController(text: emp.fullName);
  final phoneC = TextEditingController(text: emp.phoneNumber ?? '');
  final monthlyC = TextEditingController(text: emp.monthlySalary.toString());
  final dailyC = TextEditingController(text: emp.dailySalary.toString());
  final hourlyC = TextEditingController(text: emp.hourlySalary.toString());
  final workDaysC = TextEditingController(text: emp.workingDaysPerMonth.toString());
  var joining = emp.joiningDate;
  var status = emp.employmentStatus;
  var salaryType = emp.salaryType;
  final reasonC = TextEditingController();
  final autofillKey = GlobalKey<AutofillGroupState>();
  String? error;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text('Edit ${emp.fullName}'),
        content: AutofillGroup(
          key: autofillKey,
          child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _textField(codeC, 'Employee ID', autofillHints: const [AutofillHints.username]),
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    'Employee ID is the login ID. Changing it also changes the login email (orgcode.newid@attendance.local) - the employee will log in with the new ID (same password).',
                    style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant),
                  ),
                ),
                _textField(nameC, 'Full Name', autofillHints: const [AutofillHints.name]),
                _textField(phoneC, 'Phone Number', required: false, autofillHints: const [AutofillHints.telephoneNumber]),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Joining Date'),
                  subtitle: Text(fmtDate(joining)),
                  trailing: const Icon(Icons.calendar_month),
                  onTap: () async {
                    final d = await _pickDate(ctx, joining);
                    if (d != null) setLocal(() => joining = d);
                  },
                ),
                DropdownButtonFormField<String>(
                  value: status,
                  decoration: const InputDecoration(
                      labelText: 'Employment Status', border: OutlineInputBorder()),
                  items: const [
                    DropdownMenuItem(value: 'active', child: Text('Active')),
                    DropdownMenuItem(value: 'inactive', child: Text('Inactive')),
                  ],
                  onChanged: (v) => setLocal(() => status = v ?? 'active'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: salaryType,
                  decoration: const InputDecoration(
                      labelText: 'Salary Type', border: OutlineInputBorder()),
                  items: [for (final t in salaryTypes) DropdownMenuItem(value: t, child: Text(t.toUpperCase()))],
                  onChanged: (v) => setLocal(() => salaryType = v ?? 'monthly'),
                ),
                const SizedBox(height: 12),
                _numField(monthlyC, 'Monthly Salary (PKR)'),
                _numField(dailyC, 'Daily Wage (PKR)'),
                _numField(hourlyC, 'Hourly Wage (PKR)'),
                _numField(workDaysC, 'Working Days per Month'),
                _textField(reasonC, 'Reason (for audit log)', required: false),
                if (error != null)
                  Text(error!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ],
            ),
          ),
        ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              try {
                try {
                autofillKey.currentState?.finishAutofillContext();
              } catch (_) {}
              final newCode = codeC.text.trim();
                if (newCode.toLowerCase() !=
                    emp.employeeCode.trim().toLowerCase()) {
                  final ok = await showDialog<bool>(
                    context: ctx,
                    builder: (c2) => AlertDialog(
                      title: const Text('Change Employee ID?'),
                      content: Text(
                          'Employee ID will change from ${emp.employeeCode} to $newCode.\n\nThe login email changes accordingly - the employee will log in with the new Employee ID (same password) from the next login.'),
                      actions: [
                        TextButton(
                            onPressed: () => Navigator.pop(c2, false),
                            child: const Text('Cancel')),
                        FilledButton(
                            onPressed: () => Navigator.pop(c2, true),
                            child: const Text('Change ID & Save')),
                      ],
                    ),
                  );
                  if (ok != true) return;
                }
                await SupabaseService.client.rpc('admin_update_employee', params: {
                  'p_employee_id': emp.id,
                  'p_employee_code': codeC.text.trim(),
                  'p_full_name': nameC.text.trim(),
                  'p_phone_number': phoneC.text.trim(),
                  'p_joining_date': dateOnlyIso(joining),
                  'p_employment_status': status,
                  'p_salary_type': salaryType,
                  'p_monthly_salary': _parse(monthlyC.text),
                  'p_daily_salary': _parse(dailyC.text),
                  'p_hourly_salary': _parse(hourlyC.text),
                  'p_working_days_per_month': _parse(workDaysC.text),
                  'p_reason': reasonC.text.trim().isEmpty
                      ? 'Administrator edited employee'
                      : reasonC.text.trim(),
                });
                ref.read(adminRefreshProvider.notifier).state++;
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (e) {
                setLocal(() => error = e.toString().replaceFirst('Exception: ', ''));
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
}

Future<void> showResetPasswordDialog(
    BuildContext context, WidgetRef ref, Employee emp) async {
  final passC = TextEditingController();
  final autofillKey = GlobalKey<AutofillGroupState>();
  String? error;
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text('Reset password — ${emp.employeeCode}'),
        content: AutofillGroup(
          key: autofillKey,
          child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _textField(passC, 'New Password (min 6 chars)', obscure: true, autofillHints: const [AutofillHints.newPassword]),
            if (error != null)
              Text(error!,
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
          ],
        ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              try {
                try {
                autofillKey.currentState?.finishAutofillContext();
              } catch (_) {}
              await SupabaseService.client
                    .rpc('admin_reset_employee_password', params: {
                  'p_employee_id': emp.id,
                  'p_new_password': passC.text,
                });
                ref.read(adminRefreshProvider.notifier).state++;
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (e) {
                setLocal(() => error = e.toString().replaceFirst('Exception: ', ''));
              }
            },
            child: const Text('Reset'),
          ),
        ],
      ),
    ),
  );
}

/// Effective-dated work schedule (per employee). Historical attendance
/// keeps using the schedule that was effective on its date.
Future<void> showScheduleDialog(
    BuildContext context, WidgetRef ref, Employee emp,
    {WorkSchedule? initial}) async {
  // Prefill with the tapped schedule row, else the employee's latest
  // effective schedule, so editing starts from the current values.
  var init = initial;
  if (init == null) {
    try {
      final row = await SupabaseService.client
          .from('work_schedules')
          .select()
          .eq('employee_id', emp.id)
          .order('effective_from', ascending: false)
          .limit(1)
          .maybeSingle();
      if (row != null) init = WorkSchedule.fromJson(row);
    } catch (_) {/* fall back to defaults */}
  }
  var shiftStart = init != null
      ? _hmsToTod(init.shiftStart)
      : const TimeOfDay(hour: 9, minute: 0);
  var shiftEnd = init != null
      ? _hmsToTod(init.shiftEnd)
      : const TimeOfDay(hour: 18, minute: 0);
  var grace = init?.gracePeriodMinutes ?? 15;
  if (![0, 5, 10, 15, 20, 30, 60].contains(grace)) grace = 15;
  var effective = DateTime.now();
  final weeklyOff = <int, bool>{0: true, 1: false, 2: false, 3: false, 4: false, 5: false, 6: false};
  if (init != null) {
    for (var d = 0; d < 7; d++) {
      weeklyOff[d] = init.weeklyOff.contains(d);
    }
  }
  const dayNames = ['Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday'];
  String? error;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text('Work Schedule — ${emp.employeeCode}'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Shift Start – End'),
                  subtitle: Text('${shiftStart.format(ctx)} – ${shiftEnd.format(ctx)}'),
                  trailing: const Icon(Icons.schedule),
                  onTap: () async {
                    final s = await _pickTime(ctx, shiftStart);
                    if (s != null) setLocal(() => shiftStart = s);
                    if (!ctx.mounted) return;
                    final e = await _pickTime(ctx, shiftEnd);
                    if (e != null) setLocal(() => shiftEnd = e);
                  },
                ),
                DropdownButtonFormField<int>(
                  value: grace,
                  decoration: const InputDecoration(
                      labelText: 'Grace Period (minutes)', border: OutlineInputBorder()),
                  items: [for (final g in [0, 5, 10, 15, 20, 30, 60]) DropdownMenuItem(value: g, child: Text('$g min'))],
                  onChanged: (v) => setLocal(() => grace = v ?? 15),
                ),
                const SizedBox(height: 8),
                const Text('Weekly Off Days'),
                Wrap(spacing: 4, children: [
                  for (var d = 0; d < 7; d++)
                    FilterChip(
                      label: Text(dayNames[d].substring(0, 3)),
                      selected: weeklyOff[d] ?? false,
                      onSelected: (v) => setLocal(() => weeklyOff[d] = v),
                    ),
                ]),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Effective From'),
                  subtitle: Text(fmtDate(effective)),
                  trailing: const Icon(Icons.calendar_month),
                  onTap: () async {
                    final d = await _pickDate(ctx, effective);
                    if (d != null) setLocal(() => effective = d);
                  },
                ),
                if (error != null)
                  Text(error!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              try {
                await SupabaseService.client
                    .rpc('admin_upsert_work_schedule', params: {
                  'p_employee_id': emp.id,
                  'p_shift_start': _hhmm(shiftStart),
                  'p_shift_end': _hhmm(shiftEnd),
                  'p_grace_period_minutes': grace,
                  'p_weekly_off': [for (var d = 0; d < 7; d++) if (weeklyOff[d] ?? false) d],
                  'p_effective_from': dateOnlyIso(effective),
                });
                ref.read(adminRefreshProvider.notifier).state++;
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (e) {
                setLocal(() => error = e.toString().replaceFirst('Exception: ', ''));
              }
            },
            child: const Text('Save Schedule'),
          ),
        ],
      ),
    ),
  );
}

/// Effective-dated salary + deduction policy settings.
Future<void> showSalarySettingsDialog(
    BuildContext context, WidgetRef ref, Employee emp) async {
  // Prefill from the employee's latest effective salary settings so the
  // admin edits current values instead of re-entering (and possibly wiping)
  // policies that are already in force.
  SalarySetting? latest;
  try {
    final row = await SupabaseService.client
        .from('salary_settings')
        .select()
        .eq('employee_id', emp.id)
        .order('effective_from', ascending: false)
        .limit(1)
        .maybeSingle();
    if (row != null) latest = SalarySetting.fromJson(row);
  } catch (_) {/* fall back to employee row / defaults */}
  final monthlyC = TextEditingController(
      text: (latest?.monthlySalary ?? emp.monthlySalary).toString());
  final dailyC = TextEditingController(
      text: (latest?.dailySalary ?? emp.dailySalary).toString());
  final hourlyC = TextEditingController(
      text: (latest?.hourlySalary ?? emp.hourlySalary).toString());
  final workDaysC = TextEditingController(
      text: (latest?.workingDaysPerMonth ?? emp.workingDaysPerMonth)
          .toString());
  final lateAmtC =
      TextEditingController(text: (latest?.latePenaltyAmount ?? 0).toString());
  final earlyAmtC = TextEditingController(
      text: (latest?.earlyDeparturePenaltyAmount ?? 0).toString());
  final otMultC = TextEditingController(
      text: (latest?.overtimeMultiplier ?? 1.0).toString());
  var salaryType = latest?.salaryType ?? emp.salaryType;
  var latePolicy = latest?.latePolicy ?? 'NONE';
  var earlyPolicy = latest?.earlyDeparturePolicy ?? 'NONE';
  var paidHoliday = latest?.paidHoliday ?? true;
  var paidLeave = latest?.paidLeave ?? true;
  var overtime = latest?.overtimeEnabled ?? false;
  var effective = DateTime.now();
  String? error;

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => AlertDialog(
        title: Text('Salary & Policies — ${emp.employeeCode}'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  value: salaryType,
                  decoration: const InputDecoration(
                      labelText: 'Salary Type', border: OutlineInputBorder()),
                  items: [for (final t in salaryTypes) DropdownMenuItem(value: t, child: Text(t.toUpperCase()))],
                  onChanged: (v) => setLocal(() => salaryType = v ?? 'monthly'),
                ),
                const SizedBox(height: 12),
                _numField(monthlyC, 'Monthly Salary (PKR)'),
                _numField(dailyC, 'Daily Wage (PKR)'),
                _numField(hourlyC, 'Hourly Wage (PKR)'),
                _numField(workDaysC, 'Working Days per Month'),
                DropdownButtonFormField<String>(
                  value: latePolicy,
                  decoration: const InputDecoration(
                      labelText: 'Late Arrival Policy', border: OutlineInputBorder()),
                  items: [for (final p in deductionPolicies) DropdownMenuItem(value: p, child: Text(policyLabel(p)))],
                  onChanged: (v) => setLocal(() => latePolicy = v ?? 'NONE'),
                ),
                const SizedBox(height: 12),
                _numField(lateAmtC, 'Late Penalty Amount (PKR)'),
                DropdownButtonFormField<String>(
                  value: earlyPolicy,
                  decoration: const InputDecoration(
                      labelText: 'Early Departure Policy', border: OutlineInputBorder()),
                  items: [for (final p in deductionPolicies) DropdownMenuItem(value: p, child: Text(policyLabel(p)))],
                  onChanged: (v) => setLocal(() => earlyPolicy = v ?? 'NONE'),
                ),
                const SizedBox(height: 12),
                _numField(earlyAmtC, 'Early Departure Penalty (PKR)'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Holidays are paid'),
                  value: paidHoliday,
                  onChanged: (v) => setLocal(() => paidHoliday = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Leave is paid'),
                  value: paidLeave,
                  onChanged: (v) => setLocal(() => paidLeave = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Overtime enabled'),
                  value: overtime,
                  onChanged: (v) => setLocal(() => overtime = v),
                ),
                if (overtime) _numField(otMultC, 'Overtime Multiplier (e.g. 1.5)'),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Effective From'),
                  subtitle: Text(fmtDate(effective)),
                  trailing: const Icon(Icons.calendar_month),
                  onTap: () async {
                    final d = await _pickDate(ctx, effective);
                    if (d != null) setLocal(() => effective = d);
                  },
                ),
                if (error != null)
                  Text(error!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              try {
                await SupabaseService.client
                    .rpc('admin_upsert_salary_settings', params: {
                  'p_employee_id': emp.id,
                  'p_salary_type': salaryType,
                  'p_monthly_salary': _parse(monthlyC.text),
                  'p_daily_salary': _parse(dailyC.text),
                  'p_hourly_salary': _parse(hourlyC.text),
                  'p_working_days_per_month': _parse(workDaysC.text),
                  'p_late_policy': latePolicy,
                  'p_late_penalty_amount': _parse(lateAmtC.text),
                  'p_early_departure_policy': earlyPolicy,
                  'p_early_departure_penalty_amount': _parse(earlyAmtC.text),
                  'p_paid_holiday': paidHoliday,
                  'p_paid_leave': paidLeave,
                  'p_overtime_enabled': overtime,
                  'p_overtime_multiplier': _parse(otMultC.text),
                  'p_effective_from': dateOnlyIso(effective),
                });
                ref.read(adminRefreshProvider.notifier).state++;
                if (ctx.mounted) Navigator.pop(ctx);
              } catch (e) {
                setLocal(() => error = e.toString().replaceFirst('Exception: ', ''));
              }
            },
            child: const Text('Save Salary Settings'),
          ),
        ],
      ),
    ),
  );
}
