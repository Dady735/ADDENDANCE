import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';
import '../widgets/employee_dialogs.dart';
import 'employee_detail_screen.dart';

class EmployeesScreen extends ConsumerStatefulWidget {
  const EmployeesScreen({super.key});

  @override
  ConsumerState<EmployeesScreen> createState() => _EmployeesScreenState();
}

class _EmployeesScreenState extends ConsumerState<EmployeesScreen> {
  String _search = '';
  bool _onlyActive = true;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(employeesProvider);
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => showAddEmployeeDialog(context, ref),
        icon: const Icon(Icons.person_add),
        label: const Text('Add Employee'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: ResponsiveCenter(
              maxWidth: 980,
              child: Column(
              children: [
                TextField(
                  decoration: const InputDecoration(
                    labelText: 'Search employees',
                    prefixIcon: Icon(Icons.search),
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => setState(() => _search = v.toLowerCase()),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Active employees only'),
                  value: _onlyActive,
                  onChanged: (v) => setState(() => _onlyActive = v),
                ),
              ],
            ),
          ),
          ),
          Expanded(
            child: async.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => Center(child: Text('Error: $e')),
              data: (all) {
                final list = all.where((e) {
                  if (_onlyActive && e.employmentStatus != 'active') {
                    return false;
                  }
                  return e.fullName.toLowerCase().contains(_search) ||
                      e.employeeCode.toLowerCase().contains(_search);
                }).toList();
                if (list.isEmpty) {
                  return const Center(
                      child: Text('No employees found. Tap "Add Employee".'));
                }
                return ResponsiveCenter(
                  maxWidth: 980,
                  child: ListView.builder(
                  itemCount: list.length,
                  itemBuilder: (context, i) {
                    final e = list[i];
                    return Card(
                      margin: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 4),
                      child: ListTile(
                        leading: CircleAvatar(
                          child: Text(e.fullName.isEmpty
                              ? '?'
                              : e.fullName[0].toUpperCase()),
                        ),
                        title: Text('${e.fullName}  (${e.employeeCode})'),
                        subtitle: Text(
                            '${e.employmentStatus.toUpperCase()} • ${e.salaryType.toUpperCase()}'
                            '${e.salaryType == 'monthly' ? ' • ${fmtMoney(e.monthlySalary)}' : ''}'
                            '${e.phoneNumber != null ? ' • ${e.phoneNumber}' : ''}'),
                        trailing: PopupMenuButton<String>(
                          onSelected: (v) async {
                            if (v == 'edit') {
                              showEditEmployeeDialog(context, ref, e);
                            } else if (v == 'password') {
                              showResetPasswordDialog(context, ref, e);
                            } else if (v == 'toggle') {
                              final next = e.employmentStatus == 'active'
                                  ? 'inactive'
                                  : 'active';
                              await SupabaseService.client
                                  .rpc('admin_update_employee', params: {
                                'p_employee_id': e.id,
                                'p_employment_status': next,
                                'p_reason':
                                    'Administrator ${next == 'active' ? 'activated' : 'deactivated'} employee',
                              });
                              ref.read(adminRefreshProvider.notifier).state++;
                            }
                          },
                          itemBuilder: (_) => [
                            const PopupMenuItem(
                                value: 'edit', child: Text('Edit details')),
                            const PopupMenuItem(
                                value: 'password',
                                child: Text('Reset password')),
                            PopupMenuItem(
                                value: 'toggle',
                                child: Text(e.employmentStatus == 'active'
                                    ? 'Deactivate'
                                    : 'Activate')),
                          ],
                        ),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                              builder: (_) => EmployeeDetailScreen(employee: e)),
                        ),
                      ),
                    );
                  },
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
