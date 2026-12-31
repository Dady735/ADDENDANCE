import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Bump to reload admin lists after any mutation.
final adminRefreshProvider = StateProvider<int>((ref) => 0);

final myAdminOrgIdProvider = FutureProvider<String?>((ref) async {
  ref.watch(adminRefreshProvider);
  final user = SupabaseService.currentUser;
  if (user == null) return null;
  final row = await SupabaseService.client
      .from('profiles')
      .select('organization_id')
      .eq('id', user.id)
      .maybeSingle();
  return row?['organization_id']?.toString();
});

final employeesProvider = FutureProvider<List<Employee>>((ref) async {
  ref.watch(adminRefreshProvider);
  final rows = await SupabaseService.client
      .from('employees')
      .select()
      .order('full_name');
  return rows.map((r) => Employee.fromJson(r)).toList();
});
