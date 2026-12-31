import 'package:attendance_shared/attendance_shared.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../providers.dart';

/// Manual Attendance Entry — MANDATORY feature, no administrator approval.
///
/// Time In and Time Out are INDEPENDENT here: the employee can enter
/// Time In only (still at the office), Time Out only (forgot to clock
/// in), or both — using the two switches below. At least one of them
/// must be ON. The entry is saved straight to Supabase when online, or
/// into the local SQLite outbox when offline and synchronized
/// automatically. It appears in history immediately and is permanently
/// tagged source = MANUAL.
///
/// This screen has three modes:
///  * create        — brand-new manual entry,
///  * existingEvent — edit a not-yet-synced offline entry on this device,
///  * existingRecord— edit an already-synced MANUAL record on the server
///                    (date stays fixed; Times/notes can be corrected).
class ManualEntryScreen extends ConsumerStatefulWidget {
  final Employee employee;
  final AttendanceRecord? existingRecord;
  final PendingEvent? existingEvent;

  const ManualEntryScreen({
    super.key,
    required this.employee,
    this.existingRecord,
    this.existingEvent,
  });

  @override
  ConsumerState<ManualEntryScreen> createState() => _ManualEntryScreenState();
}

class _ManualEntryScreenState extends ConsumerState<ManualEntryScreen> {
  late DateTime _date;
  late TimeOfDay _timeIn;
  late TimeOfDay _timeOut;
  late bool _includeTimeIn;
  late bool _includeTimeOut;
  late final TextEditingController _notesCtrl;
  bool _busy = false;

  int _maxDaysBack = 30;
  bool _allowFuture = false;

  bool get _isRecordEdit => widget.existingRecord != null;
  bool get _isEventEdit => widget.existingEvent != null;
  bool get _isEdit => _isRecordEdit || _isEventEdit;

  TimeOfDay _tod(DateTime? d, int h, int m) =>
      d != null ? TimeOfDay(hour: d.hour, minute: d.minute) : TimeOfDay(hour: h, minute: m);

  @override
  void initState() {
    super.initState();
    final rec = widget.existingRecord;
    final ev = widget.existingEvent;
    if (rec != null) {
      _date = DateTime(rec.attendanceDate.year, rec.attendanceDate.month,
          rec.attendanceDate.day);
      _includeTimeIn = rec.timeIn != null;
      _includeTimeOut = rec.timeOut != null;
      _timeIn = _tod(rec.timeIn, 9, 0);
      _timeOut = _tod(rec.timeOut, 18, 0);
      _notesCtrl = TextEditingController(text: rec.notes ?? '');
    } else if (ev != null) {
      _date = DateTime(
          ev.attendanceDate.year, ev.attendanceDate.month, ev.attendanceDate.day);
      _includeTimeIn = ev.timeIn != null;
      _includeTimeOut = ev.timeOut != null;
      _timeIn = _tod(ev.timeIn, 9, 0);
      _timeOut = _tod(ev.timeOut, 18, 0);
      _notesCtrl = TextEditingController(text: ev.notes ?? '');
    } else {
      _date = DateTime.now();
      _includeTimeIn = true;
      _includeTimeOut = false;
      _timeIn = const TimeOfDay(hour: 9, minute: 0);
      _timeOut = const TimeOfDay(hour: 18, minute: 0);
      _notesCtrl = TextEditingController();
    }
    _loadOrgPolicy();
  }

  Future<void> _loadOrgPolicy() async {
    try {
      final row = await SupabaseService.client
          .from('organization_settings')
          .select('max_manual_entry_days_back, allow_future_manual_entry')
          .eq('organization_id', widget.employee.organizationId)
          .maybeSingle();
      if (row != null && mounted) {
        setState(() {
          _maxDaysBack =
              (row['max_manual_entry_days_back'] as num?)?.toInt() ?? 30;
          _allowFuture = row['allow_future_manual_entry'] == true;
        });
      }
    } catch (_) {/* keep defaults */}
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: _date.isAfter(today) ? today : _date,
      firstDate: today.subtract(Duration(days: _maxDaysBack)),
      lastDate: _allowFuture
          ? today.add(const Duration(days: 30))
          : today,
    );
    if (picked != null) {
      setState(() {
        _date = picked;
        final pickedDay = DateTime(picked.year, picked.month, picked.day);
        // Today -> may still be at office: Time In ON, Time Out OFF.
        // Past date -> day is complete: both ON. Both stay toggleable.
        _includeTimeIn = true;
        _includeTimeOut = pickedDay.isBefore(today);
      });
    }
  }

  Future<void> _pickTime(bool isIn) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: isIn ? _timeIn : _timeOut,
    );
    if (picked == null) return;
    setState(() {
      if (isIn) {
        _timeIn = picked;
      } else {
        _timeOut = picked;
      }
    });
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  String _hhmm(DateTime d) =>
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

  Future<bool> _isOnline() async {
    final conn = await Connectivity().checkConnectivity();
    return !conn.contains(ConnectivityResult.none);
  }

  Future<void> _save() async {
    if (!_includeTimeIn && !_includeTimeOut) {
      _snack('Turn ON Time In or Time Out — at least one of them is required.');
      return;
    }
    final inDt = _includeTimeIn
        ? combineDateTime(_date, TimeOfDayValue(_timeIn.hour, _timeIn.minute))
        : null;
    final outDt = _includeTimeOut
        ? combineDateTime(_date, TimeOfDayValue(_timeOut.hour, _timeOut.minute))
        : null;
    if (inDt != null && outDt != null && !outDt.isAfter(inDt)) {
      _snack('Time Out must be after Time In.');
      return;
    }
    setState(() => _busy = true);
    try {
      final notes = _notesCtrl.text.trim();
      if (_isRecordEdit) {
        await _saveRecordEdit(inDt, outDt, notes);
      } else if (_isEventEdit) {
        await _saveEventEdit(inDt, outDt, notes);
      } else {
        await _saveNew(inDt, outDt, notes);
      }
    } catch (e) {
      _snack(_isRecordEdit
          ? 'Could not update entry: ${_friendly(e)}'
          : 'Could not save: ${_friendly(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _friendly(Object e) =>
      e.toString().replaceFirst('Exception: ', '');

  Future<void> _saveNew(DateTime? inDt, DateTime? outDt, String notes) async {
    final online = await _isOnline();
    final now = DateTime.now();
    final event = PendingEvent(
      eventId: const Uuid().v4(),
      eventType: 'MANUAL_ENTRY',
      attendanceDate: _date,
      timeIn: inDt,
      timeOut: outDt,
      notes: notes.isEmpty ? null : notes,
      isOffline: !online,
      deviceTimestamp: now,
      submittedAt: now,
      originalEntryTime: _hhmm(inDt ?? outDt!),
    );
    await LocalAttendanceDb.instance.insertEvent(event);
    await SyncService.syncPendingSilently();
    bumpAttendance(ref);
    if (!mounted) return;
    _snack(online
        ? 'Manual attendance saved (source: MANUAL).'
        : 'Saved offline. It will sync automatically when internet returns.');
    Navigator.of(context).pop();
  }

  Future<void> _saveEventEdit(
      DateTime? inDt, DateTime? outDt, String notes) async {
    final ev = widget.existingEvent!;
    final online = await _isOnline();
    final now = DateTime.now();
    final updated = PendingEvent(
      eventId: ev.eventId, // same id -> server treats it as the same event
      eventType: 'MANUAL_ENTRY',
      attendanceDate: _date,
      timeIn: inDt,
      timeOut: outDt,
      notes: notes.isEmpty ? null : notes,
      isOffline: !online,
      deviceTimestamp: now,
      submittedAt: now,
      originalEntryTime: _hhmm(inDt ?? outDt!),
      syncStatus: 'pending',
      retryCount: 0,
    );
    await LocalAttendanceDb.instance.updateEvent(updated);
    await SyncService.syncPendingSilently();
    bumpAttendance(ref);
    if (!mounted) return;
    _snack('Entry updated on this device. It will sync automatically.');
    Navigator.of(context).pop();
  }

  Future<void> _saveRecordEdit(
      DateTime? inDt, DateTime? outDt, String notes) async {
    if (!await _isOnline()) {
      _snack('You are offline. Editing a saved entry needs internet — '
          'reconnect and try again. (Entries that have not synced yet can be edited offline.)');
      return;
    }
    await SupabaseService.client.rpc(
      'employee_edit_own_manual_attendance',
      params: {
        'p_attendance_id': widget.existingRecord!.id,
        'p_time_in': inDt?.toUtc().toIso8601String(),
        'p_time_out': outDt?.toUtc().toIso8601String(),
        'p_notes': notes,
      },
    );
    bumpAttendance(ref);
    if (!mounted) return;
    _snack('Manual entry updated.');
    Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this entry?'),
        content: Text(_isRecordEdit
            ? 'This manual entry will be removed permanently from the server. '
                'This cannot be undone. Recalculate of payroll is done by the administrator.'
            : 'This not-yet-synced entry will be removed from this device and will not sync.'),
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
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      if (_isRecordEdit) {
        await SupabaseService.client.rpc(
          'employee_delete_own_manual_attendance',
          params: {'p_attendance_id': widget.existingRecord!.id},
        );
      } else {
        await LocalAttendanceDb.instance
            .deleteEvent(widget.existingEvent!.eventId);
      }
      bumpAttendance(ref);
      if (!mounted) return;
      _snack('Entry deleted.');
      Navigator.of(context).pop();
    } catch (e) {
      _snack('Could not delete: ${_friendly(e)}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dateFmt = DateFormat('EEE, dd MMM yyyy');
    final outline = Theme.of(context).colorScheme.outline;
    final title = _isRecordEdit
        ? 'Edit Manual Entry'
        : _isEventEdit
            ? 'Edit Pending Entry'
            : 'Manual Attendance Entry';
    final intro = _isRecordEdit
        ? 'Correct your manual entry — Time In and Time Out can each be '
            'entered or cleared independently (at least one must stay ON). '
            'The date itself cannot be changed here; ask your administrator '
            'if the date is wrong.'
        : _isEventEdit
            ? 'This entry has not synced to the server yet, so you can edit '
                'it here even offline. Changes are saved on this device and '
                'sync automatically. Time In and Time Out are independent — '
                'enter either one alone or both.'
            : 'Forgot to clock in (or out)? Enter the attendance yourself — '
                'no administrator approval is required. Time In and Time Out '
                'are independent: use the switches below to enter either one '
                'alone or both together. The entry is saved immediately (or '
                'synced automatically when you are back online) and marked '
                'as MANUAL. You can edit it later from History.';

    ShapeBorder tileShape() => RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: outline));

    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: ResponsiveCenter(
        maxWidth: 640,
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(intro),
            const SizedBox(height: 20),
            ListTile(
              enabled: !_isRecordEdit,
              leading: const Icon(Icons.calendar_month),
              title: const Text('Attendance Date'),
              subtitle:
                  Text(_isRecordEdit ? '${dateFmt.format(_date)} (locked)' : dateFmt.format(_date)),
              trailing: Icon(_isRecordEdit ? Icons.lock_outline : Icons.edit),
              shape: tileShape(),
              onTap: _isRecordEdit ? null : _pickDate,
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Include Time In'),
              subtitle: Text(_includeTimeIn
                  ? 'Time In will be saved with this entry.'
                  : 'Forgot to clock in? Leave this OFF and enter Time Out only.'),
              value: _includeTimeIn,
              onChanged: (v) => setState(() => _includeTimeIn = v),
            ),
            ListTile(
              enabled: _includeTimeIn,
              leading: const Icon(Icons.login),
              title: const Text('Time In'),
              subtitle: Text(_includeTimeIn ? _timeIn.format(context) : 'Not included'),
              trailing: const Icon(Icons.edit),
              shape: tileShape(),
              onTap: _includeTimeIn ? () => _pickTime(true) : null,
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Include Time Out'),
              subtitle: Text(_includeTimeOut
                  ? 'Time Out will be saved with this entry.'
                  : 'Still at the office? Leave this OFF and save with Time In only.'),
              value: _includeTimeOut,
              onChanged: (v) => setState(() => _includeTimeOut = v),
            ),
            ListTile(
              enabled: _includeTimeOut,
              leading: const Icon(Icons.logout),
              title: const Text('Time Out'),
              subtitle: Text(_includeTimeOut ? _timeOut.format(context) : 'Not included'),
              trailing: const Icon(Icons.edit),
              shape: tileShape(),
              onTap: _includeTimeOut ? () => _pickTime(false) : null,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _notesCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Notes / Reason (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _busy ? null : _save,
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.save),
              label: Text(_isEdit ? 'Save Changes' : 'Save Attendance'),
              style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52)),
            ),
            if (_isEdit) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _busy ? null : _delete,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Delete this entry'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
