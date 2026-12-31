import 'package:attendance_shared/attendance_shared.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';

import '../providers.dart';

/// Manual Attendance Entry — MANDATORY feature, no administrator approval.
///
/// The employee enters attendance date + TIME IN + TIME OUT (+ optional
/// notes). The record is saved straight to Supabase when online, or into
/// the local SQLite outbox when offline and synchronized automatically.
/// It appears in history immediately and is permanently tagged
/// source = MANUAL. Duplicates are rejected by the server instead of
/// silently overwriting an existing record.
class ManualEntryScreen extends ConsumerStatefulWidget {
  final Employee employee;
  const ManualEntryScreen({super.key, required this.employee});

  @override
  ConsumerState<ManualEntryScreen> createState() => _ManualEntryScreenState();
}

class _ManualEntryScreenState extends ConsumerState<ManualEntryScreen> {
  DateTime _date = DateTime.now();
  TimeOfDay _timeIn = const TimeOfDay(hour: 9, minute: 0);
  TimeOfDay _timeOut = const TimeOfDay(hour: 18, minute: 0);

  /// Time Out is OPTIONAL. An employee who is still at the office (or who
  /// only remembers their Time In) can save a manual entry with Time In
  /// only; the switch below adds Time Out when the employee has left.
  /// Defaults OFF for today; choosing a past date turns it ON (that day
  /// is presumably complete), and the employee can toggle it either way.
  bool _includeTimeOut = false;
  final _notesCtrl = TextEditingController();
  bool _busy = false;

  int _maxDaysBack = 30;
  bool _allowFuture = false;

  @override
  void initState() {
    super.initState();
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
        // Today -> employee may still be at office, Time Out OFF by default.
        // Past date -> day is complete, Time Out ON by default.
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

  Future<void> _save() async {
    final inDt = combineDateTime(
        _date, TimeOfDayValue(_timeIn.hour, _timeIn.minute));
    final DateTime? outDt = _includeTimeOut
        ? combineDateTime(
            _date, TimeOfDayValue(_timeOut.hour, _timeOut.minute))
        : null;
    if (outDt != null && !outDt.isAfter(inDt)) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Time Out must be after Time In.')));
      return;
    }
    setState(() => _busy = true);
    try {
      final conn = await Connectivity().checkConnectivity();
      final online = !conn.contains(ConnectivityResult.none);
      final now = DateTime.now();
      final event = PendingEvent(
        eventId: const Uuid().v4(),
        eventType: 'MANUAL_ENTRY',
        attendanceDate: _date,
        timeIn: inDt,
        timeOut: outDt,
        notes: _notesCtrl.text.trim().isEmpty
            ? null
            : _notesCtrl.text.trim(),
        isOffline: !online,
        deviceTimestamp: now,
        submittedAt: now,
        originalEntryTime:
            '${_timeIn.hour.toString().padLeft(2, '0')}:${_timeIn.minute.toString().padLeft(2, '0')}',
      );
      await LocalAttendanceDb.instance.insertEvent(event);
      await SyncService.syncPendingSilently();
      bumpAttendance(ref);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(online
            ? 'Manual attendance saved (source: MANUAL).'
            : 'Saved offline. It will sync automatically when internet returns.'),
      ));
      Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not save: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dateFmt = DateFormat('EEE, dd MMM yyyy');
    return Scaffold(
      appBar: AppBar(title: const Text('Manual Attendance Entry')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Text(
            'Forgot to clock in? Enter the attendance yourself — '
            'no administrator approval is required. The entry is saved '
            'immediately (or synced automatically when you are back online) '
            'and marked as MANUAL. Time In is enough if you are still at '
            'the office — Time Out is optional (switch below).',
          ),
          const SizedBox(height: 20),
          ListTile(
            leading: const Icon(Icons.calendar_month),
            title: const Text('Attendance Date'),
            subtitle: Text(dateFmt.format(_date)),
            trailing: const Icon(Icons.edit),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                    color: Theme.of(context).colorScheme.outline)),
            onTap: _pickDate,
          ),
          const SizedBox(height: 12),
          ListTile(
            leading: const Icon(Icons.login),
            title: const Text('Time In'),
            subtitle: Text(_timeIn.format(context)),
            trailing: const Icon(Icons.edit),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                    color: Theme.of(context).colorScheme.outline)),
            onTap: () => _pickTime(true),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Include Time Out'),
            subtitle: Text(_includeTimeOut
                ? 'You have left — Time Out will be saved with this entry.'
                : 'Still at the office? Leave this OFF and save with Time In only.'),
            value: _includeTimeOut,
            onChanged: (v) => setState(() => _includeTimeOut = v),
          ),
          ListTile(
            enabled: _includeTimeOut,
            leading: const Icon(Icons.logout),
            title: const Text('Time Out (optional)'),
            subtitle: Text(_includeTimeOut
                ? _timeOut.format(context)
                : 'Not included'),
            trailing: const Icon(Icons.edit),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(
                    color: Theme.of(context).colorScheme.outline)),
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
            label: const Text('Save Attendance'),
            style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52)),
          ),
        ],
      ),
    );
  }
}
