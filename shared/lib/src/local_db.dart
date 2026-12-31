import 'dart:convert';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// One attendance event queued in SQLite before it reaches Supabase.
/// The row is written *first* (offline-safe), then submitted through the
/// idempotent `submit_attendance_event` RPC and removed on success.
class PendingEvent {
  final String eventId;
  final String eventType; // TIME_IN, TIME_OUT, MANUAL_ENTRY
  final DateTime attendanceDate;
  final DateTime? timeIn;
  final DateTime? timeOut;
  final String? notes;
  final bool isOffline;
  final DateTime deviceTimestamp;
  final DateTime submittedAt;
  final String? originalEntryTime;
  String syncStatus; // pending, synced, conflict, failed
  int retryCount;
  String? lastError;

  PendingEvent({
    required this.eventId,
    required this.eventType,
    required this.attendanceDate,
    this.timeIn,
    this.timeOut,
    this.notes,
    required this.isOffline,
    required this.deviceTimestamp,
    required this.submittedAt,
    this.originalEntryTime,
    this.syncStatus = 'pending',
    this.retryCount = 0,
    this.lastError,
  });

  Map<String, dynamic> toRow() => {
        'event_id': eventId,
        'event_type': eventType,
        'attendance_date': _dateOnly(attendanceDate),
        'time_in': timeIn?.toUtc().toIso8601String(),
        'time_out': timeOut?.toUtc().toIso8601String(),
        'notes': notes,
        'is_offline': isOffline ? 1 : 0,
        'device_timestamp': deviceTimestamp.toUtc().toIso8601String(),
        'submitted_at': submittedAt.toUtc().toIso8601String(),
        'original_entry_time': originalEntryTime,
        'sync_status': syncStatus,
        'retry_count': retryCount,
        'last_error': lastError,
        'payload': jsonEncode(toPayload()),
        'created_at': DateTime.now().toUtc().toIso8601String(),
      };

  Map<String, dynamic> toPayload() => {
        'p_event_id': eventId,
        'p_event_type': eventType,
        'p_attendance_date': _dateOnly(attendanceDate),
        'p_time_in': timeIn?.toUtc().toIso8601String(),
        'p_time_out': timeOut?.toUtc().toIso8601String(),
        'p_notes': notes,
        'p_is_offline': isOffline,
        'p_device_timestamp': deviceTimestamp.toUtc().toIso8601String(),
        'p_submitted_at': submittedAt.toUtc().toIso8601String(),
        'p_original_entry_time': originalEntryTime,
      };

  /// Sentinel so copyWith can explicitly set nullable fields back to null.
  static const Object _unset = Object();

  PendingEvent copyWith({
    Object? timeIn = _unset,
    Object? timeOut = _unset,
    Object? notes = _unset,
    bool? isOffline,
    DateTime? deviceTimestamp,
    DateTime? submittedAt,
    String? originalEntryTime,
    String? syncStatus,
    int? retryCount,
    Object? lastError = _unset,
  }) =>
      PendingEvent(
        eventId: eventId,
        eventType: eventType,
        attendanceDate: attendanceDate,
        timeIn: identical(timeIn, _unset) ? this.timeIn : timeIn as DateTime?,
        timeOut:
            identical(timeOut, _unset) ? this.timeOut : timeOut as DateTime?,
        notes: identical(notes, _unset) ? this.notes : notes as String?,
        isOffline: isOffline ?? this.isOffline,
        deviceTimestamp: deviceTimestamp ?? this.deviceTimestamp,
        submittedAt: submittedAt ?? this.submittedAt,
        originalEntryTime: originalEntryTime ?? this.originalEntryTime,
        syncStatus: syncStatus ?? this.syncStatus,
        retryCount: retryCount ?? this.retryCount,
        lastError:
            identical(lastError, _unset) ? this.lastError : lastError as String?,
      );

  factory PendingEvent.fromRow(Map<String, dynamic> r) => PendingEvent(
        eventId: r['event_id'].toString(),
        eventType: r['event_type'].toString(),
        attendanceDate: DateTime.parse(r['attendance_date'].toString()),
        timeIn: r['time_in'] == null
            ? null
            : DateTime.parse(r['time_in'].toString()).toLocal(),
        timeOut: r['time_out'] == null
            ? null
            : DateTime.parse(r['time_out'].toString()).toLocal(),
        notes: r['notes']?.toString(),
        isOffline: r['is_offline'] == 1,
        deviceTimestamp:
            DateTime.parse(r['device_timestamp'].toString()).toLocal(),
        submittedAt: DateTime.parse(r['submitted_at'].toString()).toLocal(),
        originalEntryTime: r['original_entry_time']?.toString(),
        syncStatus: (r['sync_status'] ?? 'pending').toString(),
        retryCount: (r['retry_count'] as num?)?.toInt() ?? 0,
        lastError: r['last_error']?.toString(),
      );

  static String _dateOnly(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// SQLite store for offline attendance events and small key/value state
/// (organization code, employee code, employee id cache).
class LocalAttendanceDb {
  LocalAttendanceDb._();
  static final LocalAttendanceDb instance = LocalAttendanceDb._();

  Database? _db;

  Future<Database> get db async {
    if (_db != null) return _db!;
    final dir = await getApplicationDocumentsDirectory();
    _db = await openDatabase(
      p.join(dir.path, 'attendance_offline.db'),
      version: 1,
      onCreate: (Database db, int version) async {
        await db.execute('''
          CREATE TABLE pending_events (
            event_id TEXT PRIMARY KEY,
            event_type TEXT NOT NULL,
            attendance_date TEXT NOT NULL,
            time_in TEXT,
            time_out TEXT,
            notes TEXT,
            is_offline INTEGER NOT NULL DEFAULT 0,
            device_timestamp TEXT NOT NULL,
            submitted_at TEXT NOT NULL,
            original_entry_time TEXT,
            sync_status TEXT NOT NULL DEFAULT 'pending',
            retry_count INTEGER NOT NULL DEFAULT 0,
            last_error TEXT,
            payload TEXT NOT NULL,
            created_at TEXT NOT NULL
          )''');
        await db.execute('''
          CREATE TABLE meta (
            key TEXT PRIMARY KEY,
            value TEXT
          )''');
      },
    );
    return _db!;
  }

  Future<void> insertEvent(PendingEvent e) async {
    final d = await db;
    await d.insert(
      'pending_events',
      e.toRow(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  Future<List<PendingEvent>> pendingEvents({bool onlyPending = true}) async {
    final d = await db;
    final rows = onlyPending
        ? await d.query('pending_events',
            where: "sync_status IN ('pending','failed')",
            orderBy: 'created_at ASC')
        : await d.query('pending_events', orderBy: 'created_at ASC');
    return rows.map(PendingEvent.fromRow).toList();
  }

  Future<List<PendingEvent>> allEvents() async {
    final d = await db;
    final rows =
        await d.query('pending_events', orderBy: 'created_at DESC');
    return rows.map(PendingEvent.fromRow).toList();
  }

  /// Overwrite a queued event (used when the employee edits a not-yet-synced
  /// entry). The payload JSON is rebuilt from the event fields.
  Future<void> updateEvent(PendingEvent e) async {
    final d = await db;
    final row = e.toRow()..remove('created_at');
    await d.update(
      'pending_events',
      row,
      where: 'event_id = ?',
      whereArgs: [e.eventId],
    );
  }

  /// Remove a queued event without syncing it (employee discards/corrects
  /// an entry before it reaches the server).
  Future<void> deleteEvent(String eventId) async {
    final d = await db;
    await d.delete('pending_events',
        where: 'event_id = ?', whereArgs: [eventId]);
  }

  Future<void> markSynced(String eventId) async {
    final d = await db;
    await d.delete('pending_events', where: 'event_id = ?', whereArgs: [eventId]);
  }

  Future<void> markConflict(String eventId, String message) async {
    final d = await db;
    await d.update(
      'pending_events',
      {'sync_status': 'conflict', 'last_error': message},
      where: 'event_id = ?',
      whereArgs: [eventId],
    );
  }

  Future<void> markFailed(String eventId, String message) async {
    final d = await db;
    await d.rawUpdate(
      'UPDATE pending_events SET sync_status=?, retry_count=retry_count+1, '
      'last_error=? WHERE event_id=?',
      ['failed', message, eventId],
    );
  }

  Future<int> pendingCount() async {
    final d = await db;
    final r = await d.rawQuery(
        "SELECT COUNT(*) AS c FROM pending_events WHERE sync_status IN ('pending','failed','conflict')");
    return (r.first['c'] as num?)?.toInt() ?? 0;
  }

  Future<void> setMeta(String key, String value) async {
    final d = await db;
    await d.insert('meta', {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getMeta(String key) async {
    final d = await db;
    final rows =
        await d.query('meta', where: 'key = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return null;
    return rows.first['value']?.toString();
  }

  Future<void> clearAll() async {
    final d = await db;
    await d.delete('pending_events');
    await d.delete('meta');
  }
}
