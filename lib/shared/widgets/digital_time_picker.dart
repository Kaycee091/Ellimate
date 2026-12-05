import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

/// Digital time entry used everywhere in the app: separate hour and minute
/// fields with a numeric keyboard and an AM/PM switch, always in 12-hour
/// format (no analog clock face).
Future<TimeOfDay?> showDigitalTimePicker(
  BuildContext context, {
  required TimeOfDay initialTime,
  String? helpText,
}) {
  return showTimePicker(
    context: context,
    initialTime: initialTime,
    initialEntryMode: TimePickerEntryMode.inputOnly,
    helpText: helpText ?? 'Enter time',
    hourLabelText: 'Hour',
    minuteLabelText: 'Minute',
    errorInvalidText: 'Enter a valid time (hour 1–12, minute 0–59)',
    builder: (ctx, child) => MediaQuery(
      data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: false),
      child: child!,
    ),
  );
}

/// Picks a date then a time (local time zone). Returns null if cancelled.
/// When [mustBeFuture] is set, a time that has already passed is refused
/// with a message and the time is asked again.
Future<DateTime?> pickDateTime(
  BuildContext context, {
  DateTime? initial,
  DateTime? firstDate,
  DateTime? lastDate,
  String dateHelpText = 'Select date',
  String timeHelpText = 'Enter time',
  bool mustBeFuture = false,
}) async {
  final now = DateTime.now();
  final start = initial ?? now.add(const Duration(hours: 1));
  final date = await showDatePicker(
    context: context,
    initialDate: start,
    firstDate: firstDate ?? DateTime(now.year, now.month, now.day),
    lastDate: lastDate ?? now.add(const Duration(days: 365 * 2)),
    helpText: dateHelpText,
  );
  if (date == null || !context.mounted) return null;

  var time = TimeOfDay.fromDateTime(start);
  while (true) {
    final picked = await showDigitalTimePicker(
      context,
      initialTime: time,
      helpText: timeHelpText,
    );
    if (picked == null || !context.mounted) return null;
    final result =
        DateTime(date.year, date.month, date.day, picked.hour, picked.minute);
    if (!mustBeFuture || result.isAfter(DateTime.now())) return result;
    time = picked;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Choose a time later than now.')),
    );
  }
}

/// "3:05 PM" in the device's language.
String formatTime12(DateTime local) => DateFormat('h:mm a').format(local);

/// "Mon 4 Dec 2026, 3:05 PM" (local time zone).
String formatDateTime12(DateTime t) =>
    DateFormat('EEE d MMM yyyy, h:mm a').format(t.toLocal());
