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
