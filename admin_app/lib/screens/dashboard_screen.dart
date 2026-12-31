import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../providers.dart';

/// Dashboard statistics come from the `admin_dashboard_stats` RPC, which
/// aggregates real database records — nothing is hardcoded.
class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  DateTime _date = DateTime.now();

  Future<Map<String, dynamic>> _load() async {
    final res = await SupabaseService.client.rpc('admin_dashboard_stats',
        params: {'p_date': dateOnlyIso(_date)});
    if (res is Map) return Map<String, dynamic>.from(res);
    return <String, dynamic>{};
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(adminRefreshProvider);
    return RefreshIndicator(
      onRefresh: () async => setState(() {}),
      child: FutureBuilder<Map<String, dynamic>>(
        future: _load(),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snap.hasError) {
            return ListView(children: [
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Could not load dashboard: ${snap.error}'),
              ),
            ]);
          }
          final s = snap.data ?? <String, dynamic>{};
          int asInt(String k) => (s[k] as num?)?.toInt() ?? 0;
          final breakdown = s['attendance_breakdown'] is Map
              ? Map<String, dynamic>.from(s['attendance_breakdown'] as Map)
              : <String, dynamic>{};
          final totalMonth = breakdown.values.fold<int>(
              0, (acc, v) => acc + ((v as num?)?.toInt() ?? 0));

          final cards = <(String, IconData, String)>[
            ('Total Employees', Icons.people, '${asInt('total_employees')}'),
            ('Present Today', Icons.check_circle, '${asInt('present_today')}'),
            ('Absent Today', Icons.cancel, '${asInt('absent_today')}'),
            ('On Leave', Icons.sick, '${asInt('on_leave')}'),
            ('On Holiday / Off', Icons.beach_access, '${asInt('on_holiday')}'),
            ('Late Arrivals', Icons.schedule, '${asInt('late_arrivals')}'),
            ('Early Departures', Icons.logout, '${asInt('early_departures')}'),
            ('Currently Working', Icons.work, '${asInt('currently_working')}'),
            ('Manual Entries Today', Icons.edit_note, '${asInt('manual_entries_today')}'),
            (
              'Monthly Payroll (calculated)',
              Icons.payments,
              fmtMoney((s['monthly_payroll_calculated'] as num?) ?? 0)
            ),
            (
              'Monthly Payroll (projected)',
              Icons.trending_up,
              fmtMoney((s['monthly_payroll_projected'] as num?) ?? 0)
            ),
          ];

          return ResponsiveCenter(
            maxWidth: 1100,
            child: ListView(
              padding: const EdgeInsets.all(16),
            children: [
              Row(
                children: [
                  Text(DateFormat('EEE, dd MMM yyyy').format(_date),
                      style: Theme.of(context).textTheme.titleMedium),
                  const Spacer(),
                  IconButton(
                    icon: const Icon(Icons.calendar_month),
                    onPressed: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: _date,
                        firstDate: DateTime(2020),
                        lastDate: DateTime.now(),
                      );
                      if (picked != null) setState(() => _date = picked);
                    },
                  ),
                  IconButton(
                    icon: const Icon(Icons.refresh),
                    onPressed: () => setState(() {}),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              GridView.count(
                crossAxisCount: Responsive.statColumns(context),
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 1.55,
                children: [
                  for (final (label, icon, value) in cards)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(icon,
                                color: Theme.of(context).colorScheme.primary),
                            const SizedBox(height: 8),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(value,
                                  style: Theme.of(context)
                                      .textTheme
                                      .titleLarge
                                      ?.copyWith(
                                          fontWeight: FontWeight.bold)),
                            ),
                            Text(label,
                                style: Theme.of(context).textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 20),
              Text('Attendance Overview (this month)',
                  style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              if (breakdown.isEmpty)
                const Card(
                  child: ListTile(
                      title: Text('No attendance records this month yet.')),
                )
              else
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        for (final e in breakdown.entries)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                SizedBox(
                                    width: 110,
                                    child: Text(e.key.toUpperCase())),
                                Expanded(
                                  child: LinearProgressIndicator(
                                    value: totalMonth == 0
                                        ? 0
                                        : ((e.value as num).toDouble() /
                                            totalMonth),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text('${e.value}'),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
            ),
          );
        },
      ),
    );
  }
}
