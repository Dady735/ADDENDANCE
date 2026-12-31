import 'dart:io';

import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';

import '../providers.dart';
import '../services/export_service.dart';

/// Real-data reports & exports: monthly attendance, employee history,
/// salary, deductions and holidays — as PDF, Excel or CSV.
class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  String _type = 'monthly_attendance';
  String _format = 'pdf';
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month, 1);
  String? _employeeId;
  bool _busy = false;

  (String, String) _monthRange() {
    final start = _month;
    final end = DateTime(_month.year, _month.month + 1, 0);
    return (dateOnlyIso(start), dateOnlyIso(end));
  }

  Future<(List<String>, List<List<String>>, String)> _buildRows() async {
    final (start, end) = _monthRange();
    switch (_type) {
      case 'employee_history':
        var q = SupabaseService.client
            .from('attendance')
            .select('*, employees(employee_code, full_name)')
            .gte('attendance_date', start)
            .lte('attendance_date', end);
        if (_employeeId != null) q = q.eq('employee_id', _employeeId!);
        final rows = await q.order('attendance_date');
        return (
          [
            'Date',
            'Employee ID',
            'Name',
            'Status',
            'Source',
            'Time In',
            'Time Out',
            'Working Hours',
            'Late (min)',
            'Early (min)',
            'Notes'
          ],
          [
            for (final r in rows)
              [
                '${r['attendance_date']}',
                '${(r['employees'] as Map?)?['employee_code'] ?? ''}',
                '${(r['employees'] as Map?)?['full_name'] ?? ''}',
                '${r['status']}',
                '${r['source']}',
                '${r['time_in'] ?? ''}',
                '${r['time_out'] ?? ''}',
                '${(((r['working_minutes'] as num?) ?? 0) / 60).toStringAsFixed(2)}',
                '${r['late_minutes'] ?? 0}',
                '${r['early_departure_minutes'] ?? 0}',
                '${r['notes'] ?? ''}',
              ]
          ],
          'Employee Attendance History - ${DateFormat('MMM yyyy').format(_month)}'
        );
      case 'salary':
        final rows = await SupabaseService.client
            .from('salary_records')
            .select('*, employees(employee_code, full_name)')
            .eq('salary_month', start)
            .order('salary_month');
        return (
          [
            'Employee ID',
            'Name',
            'Base Salary',
            'Present',
            'Absent',
            'Paid Holidays',
            'Paid Leave',
            'Unpaid Leave',
            'Absent Ded.',
            'Late Ded.',
            'Early Ded.',
            'Adjustments',
            'Overtime',
            'Final Payable'
          ],
          [
            for (final r in rows)
              [
                '${(r['employees'] as Map?)?['employee_code'] ?? ''}',
                '${(r['employees'] as Map?)?['full_name'] ?? ''}',
                '${r['base_salary']}',
                '${r['present_days']}',
                '${r['absent_days']}',
                '${r['paid_holidays']}',
                '${r['paid_leave_days']}',
                '${r['unpaid_leave_days']}',
                '${r['absent_deduction']}',
                '${r['late_deduction']}',
                '${r['early_departure_deduction']}',
                '${r['other_adjustments']}',
                '${r['overtime_amount']}',
                '${r['final_payable']}',
              ]
          ],
          'Salary Report - ${DateFormat('MMMM yyyy').format(_month)}'
        );
      case 'deductions':
        final rows = await SupabaseService.client
            .from('salary_deductions')
            .select('*, employees(employee_code, full_name)')
            .eq('salary_month', start)
            .order('salary_month');
        return (
          ['Employee ID', 'Name', 'Type', 'Amount', 'Formula / Breakdown', 'Created'],
          [
            for (final r in rows)
              [
                '${(r['employees'] as Map?)?['employee_code'] ?? ''}',
                '${(r['employees'] as Map?)?['full_name'] ?? ''}',
                '${r['deduction_type']}',
                '${r['amount']}',
                '${r['formula_text'] ?? ''}',
                '${r['created_at'] ?? ''}',
              ]
          ],
          'Deduction Report - ${DateFormat('MMMM yyyy').format(_month)}'
        );
      case 'holidays':
        final rows = await SupabaseService.client
            .from('holidays')
            .select('*, employees(employee_code, full_name)')
            .gte('holiday_date', start)
            .lte('holiday_date', end)
            .order('holiday_date');
        return (
          ['Date', 'Name', 'Type', 'Paid', 'Employee'],
          [
            for (final r in rows)
              [
                '${r['holiday_date']}',
                '${r['name']}',
                '${r['holiday_type']}',
                '${r['is_paid'] == true ? 'Paid' : 'Unpaid'}',
                '${(r['employees'] as Map?)?['employee_code'] ?? 'All employees'}',
              ]
          ],
          'Holiday Report - ${DateFormat('MMMM yyyy').format(_month)}'
        );
      default: // monthly_attendance
        final rows = await SupabaseService.client
            .from('attendance')
            .select('*, employees(employee_code, full_name)')
            .gte('attendance_date', start)
            .lte('attendance_date', end)
            .order('attendance_date');
        return (
          [
            'Date',
            'Employee ID',
            'Name',
            'Status',
            'Source',
            'Time In',
            'Time Out',
            'Working Hours',
            'Late (min)',
            'Early (min)'
          ],
          [
            for (final r in rows)
              [
                '${r['attendance_date']}',
                '${(r['employees'] as Map?)?['employee_code'] ?? ''}',
                '${(r['employees'] as Map?)?['full_name'] ?? ''}',
                '${r['status']}',
                '${r['source']}',
                '${r['time_in'] ?? ''}',
                '${r['time_out'] ?? ''}',
                '${(((r['working_minutes'] as num?) ?? 0) / 60).toStringAsFixed(2)}',
                '${r['late_minutes'] ?? 0}',
                '${r['early_departure_minutes'] ?? 0}',
              ]
          ],
          'Monthly Attendance - ${DateFormat('MMMM yyyy').format(_month)}'
        );
    }
  }

  Future<void> _generate() async {
    setState(() => _busy = true);
    try {
      final (headers, rows, title) = await _buildRows();
      if (rows.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No data for this selection.')));
        return;
      }
      late final File file;
      switch (_format) {
        case 'csv':
          file = await ExportService.toCsv('report.csv', headers, rows);
          break;
        case 'excel':
          file = await ExportService.toExcel('Report', headers, rows);
          break;
        default:
          file = await ExportService.toPdf(title, headers, rows);
      }
      await Share.shareXFiles([XFile(file.path)], text: title);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Export failed: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final employees =
        ref.watch(employeesProvider).valueOrNull ?? const <Employee>[];
    if (_employeeId == null && employees.isNotEmpty) {
      _employeeId = employees.first.id;
    }
    return ResponsiveCenter(
      maxWidth: 760,
      child: ListView(
        padding: const EdgeInsets.all(16),
      children: [
        DropdownButtonFormField<String>(
          value: _type,
          decoration: const InputDecoration(
              labelText: 'Report Type', border: OutlineInputBorder()),
          items: const [
            DropdownMenuItem(
                value: 'monthly_attendance', child: Text('Monthly Attendance')),
            DropdownMenuItem(
                value: 'employee_history',
                child: Text('Employee Attendance History')),
            DropdownMenuItem(value: 'salary', child: Text('Salary Report')),
            DropdownMenuItem(
                value: 'deductions', child: Text('Deduction Report')),
            DropdownMenuItem(value: 'holidays', child: Text('Holiday Report')),
          ],
          onChanged: (v) => setState(() => _type = v ?? _type),
        ),
        const SizedBox(height: 16),
        if (_type == 'employee_history') ...[
          DropdownButtonFormField<String?>(
            value: _employeeId,
            decoration: const InputDecoration(
                labelText: 'Employee', border: OutlineInputBorder()),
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
          const SizedBox(height: 16),
        ],
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Month'),
          subtitle: Text(DateFormat('MMMM yyyy').format(_month)),
          trailing: const Icon(Icons.calendar_month),
          onTap: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: _month,
              firstDate: DateTime(2020),
              lastDate: DateTime(2100),
            );
            if (picked != null) {
              setState(() =>
                  _month = DateTime(picked.year, picked.month, 1));
            }
          },
        ),
        const SizedBox(height: 8),
        const Text('Format'),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'pdf', label: Text('PDF'), icon: Icon(Icons.picture_as_pdf)),
            ButtonSegment(value: 'excel', label: Text('Excel'), icon: Icon(Icons.table_chart)),
            ButtonSegment(value: 'csv', label: Text('CSV'), icon: Icon(Icons.table_rows_outlined)),
          ],
          selected: {_format},
          onSelectionChanged: (s) => setState(() => _format = s.first),
        ),
        const SizedBox(height: 24),
        FilledButton.icon(
          onPressed: _busy ? null : _generate,
          icon: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.download),
          label: const Text('Generate & Share Report'),
          style:
              FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        ),
        const SizedBox(height: 16),
        const Text(
            'Exports always contain live database records for the selected month. Salary/deduction reports only exist after a salary calculation has been run for that month (Employees → Salary).'),
      ],
      ),
    );
  }
}
