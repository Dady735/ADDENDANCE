import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Bump this counter to force every attendance-related provider to reload
/// (after TIME IN / TIME OUT / manual entry / sync).
final attendanceRefreshProvider = StateProvider<int>((ref) => 0);

void bumpAttendance(WidgetRef ref) {
  ref.read(attendanceRefreshProvider.notifier).state++;
}

/// Signed-in employee row (employees.profile_id = auth user id).
final myEmployeeProvider = FutureProvider<Employee?>((ref) async {
  final user = SupabaseService.currentUser;
  if (user == null) return null;
  final row = await SupabaseService.client
      .from('employees')
      .select()
      .eq('profile_id', user.id)
      .maybeSingle();
  if (row == null) return null;
  return Employee.fromJson(row);
});

/// Remote attendance for the signed-in employee (newest first).
final myAttendanceProvider =
    FutureProvider<List<AttendanceRecord>>((ref) async {
  ref.watch(attendanceRefreshProvider);
  final emp = await ref.watch(myEmployeeProvider.future);
  if (emp == null) return const [];
  final rows = await SupabaseService.client
      .from('attendance')
      .select('*, employees(employee_code, full_name)')
      .eq('employee_id', emp.id)
      .order('attendance_date', ascending: false)
      .limit(200);
  return rows.map((r) => AttendanceRecord.fromJson(r)).toList();
});

/// Number of events still waiting in the offline SQLite outbox.
final pendingCountProvider = FutureProvider<int>((ref) async {
  ref.watch(attendanceRefreshProvider);
  return LocalAttendanceDb.instance.pendingCount();
});

/// Local (not yet synced) events, newest first — used to display
/// offline records in history immediately.
final localEventsProvider = FutureProvider<List<PendingEvent>>((ref) async {
  ref.watch(attendanceRefreshProvider);
  return LocalAttendanceDb.instance.allEvents();
});
