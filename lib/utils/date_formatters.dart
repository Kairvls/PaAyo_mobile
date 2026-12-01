import 'package:intl/intl.dart';

/// Shared human-readable date formatters (`Nov 30, 2026`).
class AppDateFormat {
  AppDateFormat._();

  static final DateFormat _date = DateFormat("MMM d, yyyy");
  static final DateFormat _dateTime = DateFormat("MMM d, yyyy · h:mm a");

  /// Formats a [DateTime] as `Nov 30, 2026`.
  static String date(DateTime d) => _date.format(d);

  /// Formats a raw date / ISO string (e.g. `2026-11-30` or `2026-11-30 17:00:00`)
  /// as `Nov 30, 2026` (or `Nov 30, 2026 · 5:00 PM` when [includeTimeIfPresent]
  /// is true and a non-midnight time is present).
  /// Returns [fallback] when empty/null/dash, or the original text if unparseable.
  static String formatRaw(
    String? raw, {
    String fallback = "—",
    bool includeTimeIfPresent = false,
  }) {
    final s = (raw ?? "").trim();
    if (s.isEmpty || s == "—" || s.toLowerCase() == "null") return fallback;

    final parsed = DateTime.tryParse(s);
    if (parsed == null) return s;

    final hasTime = includeTimeIfPresent &&
        (s.contains("T") || s.contains(":")) &&
        (parsed.hour != 0 || parsed.minute != 0);
    return hasTime ? _dateTime.format(parsed) : _date.format(parsed);
  }
}
