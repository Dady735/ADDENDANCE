import 'package:attendance_shared/attendance_shared.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers.dart';

/// Audited attendance edit dialog (shared by the Attendance tab and the
/// employee detail Attendance tab).
///
/// Time In and Time Out are independently included/cleared: turn a time
/// OFF to clear it on the server, or ON and pick a time to set/change it.
/// Statuses absent/leave/holiday/weekly_off always clear both times.
Future<void> showEditAttendanceDialog(
    BuildContext context, WidgetRef ref, AttendanceRecord r) async {
  var date = r.attendanceDate;
  TimeOfDay inT = r.timeIn != null
      ? TimeOfDay(hour: r.timeIn!.hour, minute: r.timeIn!.minute)
      : const TimeOfDay(hour: 9, minute: 0);
  TimeOfDay outT = r.timeOut != null
      ? TimeOfDay(hour: r.timeOut!.hour, minute: r.timeOut!.minute)
      : const TimeOfDay(hour: 18, minute: 0);
  var includeIn = r.timeIn != null;
  var includeOut = r.timeOut != null;
  var status = r.status;
  var source = r.source;
  final notesC = TextEditingController(text: r.notes ?? '');
  final reasonC = TextEditingController();
  String? error;
  const statuses = ['present', 'absent', 'leave', 'holiday', 'weekly_off', 'half_day'];
  const sources = ['AUTOMATIC', 'MANUAL', 'ADMIN'];
  const clearStatuses = ['absent', 'leave', 'holiday', 'weekly_off'];

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final timesCleared = clearStatuses.contains(status);
        return AlertDialog(
          title: const Text('Edit Attendance (audited)'),
          content: ResponsiveDialogContent(
            maxWidth: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('${r.employeeName} (${r.employeeCode})'),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Attendance Date'),
                    subtitle: Text(fmtDate(date)),
                    trailing: const Icon(Icons.calendar_month),
                    onTap: () async {
                      final d = await showDatePicker(
                        context: ctx,
                        initialDate: date,
                        firstDate: DateTime(2015),
                        lastDate: DateTime(2100),
                      );
                      if (d != null) setLocal(() => date = d);
                    },
                  ),
                  DropdownButtonFormField<String>(
                    value: status,
                    decoration: const InputDecoration(
                        labelText: 'Status', border: OutlineInputBorder()),
                    items: [
                      for (final s in statuses)
                        DropdownMenuItem(value: s, child: Text(s.toUpperCase()))
                    ],
                    onChanged: (v) => setLocal(() => status = v ?? status),
                  ),
                  const SizedBox(height: 4),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Include Time In'),
                    subtitle: Text(timesCleared
                        ? 'Times are cleared for status ${status.toUpperCase()}'
                        : includeIn
                            ? 'Time In will be saved.'
                            : 'OFF clears Time In on this record.'),
                    value: includeIn && !timesCleared,
                    onChanged: timesCleared
                        ? null
                        : (v) => setLocal(() => includeIn = v),
                  ),
                  ListTile(
                    enabled: includeIn && !timesCleared,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Time In'),
                    subtitle: Text(includeIn && !timesCleared
                        ? inT.format(ctx)
                        : 'Not included'),
                    trailing: const Icon(Icons.schedule),
                    onTap: () async {
                      final t = await showTimePicker(
                          context: ctx, initialTime: inT);
                      if (t != null) setLocal(() => inT = t);
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Include Time Out'),
                    subtitle: Text(timesCleared
                        ? 'Times are cleared for status ${status.toUpperCase()}'
                        : includeOut
                            ? 'Time Out will be saved.'
                            : 'OFF clears Time Out on this record.'),
                    value: includeOut && !timesCleared,
                    onChanged: timesCleared
                        ? null
                        : (v) => setLocal(() => includeOut = v),
                  ),
                  ListTile(
                    enabled: includeOut && !timesCleared,
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Time Out'),
                    subtitle: Text(includeOut && !timesCleared
                        ? outT.format(ctx)
                        : 'Not included'),
                    trailing: const Icon(Icons.schedule),
                    onTap: () async {
                      final t = await showTimePicker(
                          context: ctx, initialTime: outT);
                      if (t != null) setLocal(() => outT = t);
                    },
                  ),
                  DropdownButtonFormField<String>(
                    value: source,
                    decoration: const InputDecoration(
                        labelText: 'Source', border: OutlineInputBorder()),
                    items: [
                      for (final s in sources)
                        DropdownMenuItem(value: s, child: Text(s))
                    ],
                    onChanged: (v) => setLocal(() => source = v ?? source),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: notesC,
                    decoration: const InputDecoration(
                        labelText: 'Notes', border: OutlineInputBorder()),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: reasonC,
                    decoration: const InputDecoration(
                      labelText: 'Reason for change (required, audited)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(error!,
                          style: TextStyle(
                              color: Theme.of(ctx).colorScheme.error)),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            FilledButton(
              onPressed: () async {
                if (reasonC.text.trim().isEmpty) {
                  setLocal(() => error = 'A modification reason is required.');
                  return;
                }
                final clearTimes = clearStatuses.contains(status);
                final useIn = !clearTimes && includeIn;
                final useOut = !clearTimes && includeOut;
                if (!clearTimes && !useIn && !useOut) {
                  setLocal(() => error =
                      'Enter Time In or Time Out (turn one ON), or pick a status like Absent/Leave.');
                  return;
                }
                final inDt = useIn
                    ? combineDateTime(
                        date, TimeOfDayValue(inT.hour, inT.minute))
                    : null;
                final outDt = useOut
                    ? combineDateTime(
                        date, TimeOfDayValue(outT.hour, outT.minute))
                    : null;
                if (inDt != null &&
                    outDt != null &&
                    !outDt.isAfter(inDt)) {
                  setLocal(() =>
                      error = 'Time Out must be after Time In.');
                  return;
                }
                try {
                  await SupabaseService.client
                      .rpc('admin_edit_attendance', params: {
                    'p_attendance_id': r.id,
                    'p_attendance_date': dateOnlyIso(date),
                    'p_time_in': inDt?.toUtc().toIso8601String(),
                    'p_time_out': outDt?.toUtc().toIso8601String(),
                    'p_clear_time_in': !useIn,
                    'p_clear_time_out': !useOut,
                    'p_status': status,
                    'p_source': source,
                    'p_notes': notesC.text.trim(),
                    'p_reason': reasonC.text.trim(),
                  });
                  ref.read(adminRefreshProvider.notifier).state++;
                  if (ctx.mounted) Navigator.pop(ctx);
                } catch (e) {
                  setLocal(() =>
                      error = e.toString().replaceFirst('Exception: ', ''));
                }
              },
              child: const Text('Save (audited)'),
            ),
          ],
        );
      },
    ),
  );
}
