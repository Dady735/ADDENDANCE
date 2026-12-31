import 'local_db.dart';
import 'supabase_service.dart';

class SyncReport {
  final int applied;
  final int conflicts;
  final int failed;
  const SyncReport({
    required this.applied,
    required this.conflicts,
    required this.failed,
  });
}

/// Idempotent synchronization of the SQLite outbox to Supabase.
///
/// Every event carries a client-generated UUID (`p_event_id`). Re-sending
/// the same event returns `DUPLICATE` from the database instead of creating
/// a second record, so retries are always safe. `CONFLICT` means the server
/// already holds a different value for that date — the local event is kept
/// flagged for the employee/admin to resolve, never silently overwritten.
class SyncService {
  /// Push all pending events for the signed-in employee.
  /// Returns null when there is nothing to do (signed out / no pairing).
  static Future<SyncReport?> syncPending() async {
    if (!SupabaseService.isSignedIn) return null;
    final orgCode = await LocalAttendanceDb.instance.getMeta('org_code');
    final empCode = await LocalAttendanceDb.instance.getMeta('employee_code');
    if (orgCode == null || empCode == null) return null;

    final events =
        await LocalAttendanceDb.instance.pendingEvents();
    var applied = 0;
    var conflicts = 0;
    var failed = 0;

    for (final e in events) {
      try {
        final params = e.toPayload()
          ..['p_org_code'] = orgCode
          ..['p_employee_code'] = empCode;
        final res = await SupabaseService.client
            .rpc('submit_attendance_event', params: params);
        final status =
            (res is Map ? res['status'] : null)?.toString() ?? '';
        if (status == 'APPLIED' || status == 'DUPLICATE') {
          await LocalAttendanceDb.instance.markSynced(e.eventId);
          applied++;
        } else if (status == 'CONFLICT') {
          await LocalAttendanceDb.instance.markConflict(
            e.eventId,
            (res is Map ? res['message'] : null)?.toString() ??
                'Server already has a record for this date.',
          );
          conflicts++;
        } else {
          await LocalAttendanceDb.instance
              .markFailed(e.eventId, 'Unexpected server response: $status');
          failed++;
        }
      } catch (err) {
        // Network failure or server validation error: keep the event queued
        // with its retry count incremented; a later sync will retry it.
        await LocalAttendanceDb.instance.markFailed(e.eventId, err.toString());
        failed++;
      }
    }
    return SyncReport(applied: applied, conflicts: conflicts, failed: failed);
  }

  /// Try to push one freshly-created event immediately (online path).
  /// Callers always persist to SQLite first, so a failure here is safe.
  static Future<SyncReport?> syncPendingSilently() async {
    try {
      return await syncPending();
    } catch (_) {
      return null;
    }
  }
}
