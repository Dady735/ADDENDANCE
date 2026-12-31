import 'package:intl/intl.dart';

final DateFormat dateFormat = DateFormat('dd MMM yyyy');
final DateFormat dateShort = DateFormat('dd/MM/yyyy');
final DateFormat timeFormat = DateFormat('hh:mm a');
final DateFormat dateTimeFormat = DateFormat('dd MMM yyyy, hh:mm a');

String fmtDate(DateTime? d) => d == null ? '—' : dateFormat.format(d);
String fmtTime(DateTime? d) => d == null ? '—' : timeFormat.format(d);
String fmtDateTime(DateTime? d) => d == null ? '—' : dateTimeFormat.format(d);

String fmtMoney(num v, [String currency = 'PKR']) {
  final f = NumberFormat('#,##0.00', 'en_US');
  return '$currency ${f.format(v)}';
}

String fmtDurationMinutes(int minutes) {
  final h = minutes ~/ 60;
  final m = minutes % 60;
  if (h == 0) return '${m}m';
  return '${h}h ${m}m';
}

String timeOfDayToHHmm(TimeOfDayValue t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// Minimal stand-in so this package does not need to import material
/// everywhere; screens convert their TimeOfDay into this.
class TimeOfDayValue {
  final int hour;
  final int minute;
  const TimeOfDayValue(this.hour, this.minute);
}

String dateOnlyIso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

DateTime combineDateTime(DateTime date, TimeOfDayValue t) =>
    DateTime(date.year, date.month, date.day, t.hour, t.minute);

String weekdayName(int weekday) {
  // Dart: Monday=1 .. Sunday=7. Database weekly_off uses Postgres dow: Sunday=0.
  const names = {
    1: 'Monday',
    2: 'Tuesday',
    3: 'Wednesday',
    4: 'Thursday',
    5: 'Friday',
    6: 'Saturday',
    7: 'Sunday',
  };
  return names[weekday] ?? '';
}

int postgresDow(DateTime d) => d.weekday % 7; // Sunday 7 -> 0
