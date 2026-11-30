import 'dart:io';

/// Client-side proof photo rules aligned with STI-PRISM uploads.
class ProofImage {
  ProofImage._();

  /// Reporter / campus report API: `max:10240` (KB).
  static const maxBytesReporter = 10 * 1024 * 1024;

  /// Maintenance status / history API: `max:5120` (KB).
  static const maxBytesMaintenance = 5 * 1024 * 1024;

  /// Default = reporter limit (public report flow).
  static const maxBytes = maxBytesReporter;

  static const allowedExtensions = {".jpg", ".jpeg", ".png", ".webp"};

  /// Returns null when valid; otherwise a user-facing reason.
  static Future<String?> validate(
    File? file, {
    int maxBytes = maxBytesReporter,
  }) async {
    if (file == null) return null;

    final path = file.path.trim();
    if (path.isEmpty) return "Could not read that image. Please try again.";

    final lower = path.toLowerCase();
    final dot = lower.lastIndexOf(".");
    final ext = dot >= 0 ? lower.substring(dot) : "";
    if (!allowedExtensions.contains(ext)) {
      return "Unsupported file format. Please use PNG, JPG, JPEG, or WEBP.";
    }

    final limitMb = (maxBytes / (1024 * 1024)).round();

    try {
      final length = await file.length();
      if (length <= 0) {
        return "That image looks empty. Please choose another photo.";
      }
      if (length > maxBytes) {
        return "File size exceeds the ${limitMb}MB limit. Please upload a smaller image.";
      }
    } catch (_) {
      return "Could not read that image. Please try again.";
    }

    return null;
  }

  /// Validates [file]; returns the same file when OK, otherwise null.
  static Future<File?> acceptOrNull(
    File? file, {
    int maxBytes = maxBytesReporter,
    void Function(String message)? onInvalid,
  }) async {
    final err = await validate(file, maxBytes: maxBytes);
    if (err != null) {
      onInvalid?.call(err);
      return null;
    }
    return file;
  }
}
