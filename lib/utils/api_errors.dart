import 'dart:math';

/// Shared helpers for Laravel-style JSON error payloads.
class ApiErrors {
  ApiErrors._();

  /// Prefer top-level `message`, then first field in `errors` bag.
  static String? messageFrom(dynamic data, {String? fallback}) {
    if (data is! Map) return fallback;
    final map = Map<String, dynamic>.from(data);
    final top = sanitize(map["message"]?.toString());
    if (top != null && top.isNotEmpty) return top;
    final field = sanitize(firstValidationError(map));
    if (field != null && field.isNotEmpty) return field;
    return fallback;
  }

  /// Hide raw SQL / stack dumps from end users.
  static String? sanitize(String? raw) {
    if (raw == null) return null;
    final text = raw.trim();
    if (text.isEmpty) return null;
    final lower = text.toLowerCase();
    if (lower.contains("sqlstate") ||
        lower.contains("column not found") ||
        lower.contains("unknown column") ||
        lower.contains("integrity constraint") ||
        text.length > 280) {
      return "Something went wrong on the server. Please try again.";
    }
    return text;
  }

  /// First entry from Laravel `errors: { field: ["…"] }`.
  static String? firstValidationError(Map<String, dynamic> data) {
    final errors = data["errors"];
    if (errors is! Map) return null;
    for (final value in errors.values) {
      if (value is List && value.isNotEmpty) return value.first.toString();
      if (value != null) {
        final s = value.toString().trim();
        if (s.isNotEmpty) return s;
      }
    }
    return null;
  }

  /// No reply from the server (offline, DNS, timeout). Submissions keep the
  /// user's work, so the copy says so.
  static const noConnection =
      "No connection. Your list is kept, try again.";

  /// Random id per submit attempt; the server replays the first result for
  /// the same id, so retries after a lost reply can't double-submit.
  static String newSubmissionId() {
    final rand = Random.secure();
    final bytes = List<int>.generate(16, (_) => rand.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, "0")).join();
  }

  /// Normalize a Dio/Map response into a user-facing failure string.
  static String failureMessage(
    dynamic data, {
    int? statusCode,
    String fallback = "Something went wrong. Please try again.",
  }) {
    if (statusCode == 429) {
      return messageFrom(data) ??
          "Too many requests. Please wait a minute and try again.";
    }
    return sanitize(messageFrom(data, fallback: fallback)) ?? fallback;
  }
}
