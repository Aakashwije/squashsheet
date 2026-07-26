/// Display formatting for dates and durations.
library;

import 'package:intl/intl.dart';

/// `26 Jul 2026, 10:14` — medium date with a short time, in device locale.
String formatDateTime(DateTime value) {
  final local = value.toLocal();
  return '${DateFormat.yMMMd().format(local)}, ${DateFormat.jm().format(local)}';
}

/// Elapsed time as `"48m"` or `"1h 12m"`, or null if either end is missing.
String? formatDuration(DateTime? start, DateTime? end) {
  if (start == null || end == null) return null;

  final delta = end.difference(start);
  if (delta.isNegative) return null;

  final totalMinutes = (delta.inSeconds / 60).round();
  final hours = totalMinutes ~/ 60;
  final minutes = totalMinutes % 60;

  return hours > 0 ? '${hours}h ${minutes}m' : '${minutes}m';
}

/// `05:37` — the running match clock on the scoring screen.
String formatClock(Duration elapsed) {
  final seconds = elapsed.inSeconds < 0 ? 0 : elapsed.inSeconds;
  final minutes = (seconds ~/ 60).toString().padLeft(2, '0');
  return '$minutes:${(seconds % 60).toString().padLeft(2, '0')}';
}
