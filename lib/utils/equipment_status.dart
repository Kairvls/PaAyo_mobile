import 'package:flutter/material.dart';

/// Canonical global equipment condition values (matches STI-PRISM web).
class EquipmentConditions {
  static const good = "Good";
  static const underMaintenance = "Under Maintenance";
  static const defective = "Defective";
  static const damaged = "Damaged";
  static const disposed = "Disposed";

  static const List<String> all = [
    good,
    underMaintenance,
    defective,
    damaged,
    disposed,
  ];

  /// Inspection conditions (excludes Disposed).
  static const List<String> inspectable = [
    good,
    underMaintenance,
    defective,
    damaged,
  ];

  /// Maps legacy inspection/equipment condition labels to global canonical values.
  static String normalize(String? raw) {
    final c = (raw ?? "").trim();
    switch (c.toLowerCase()) {
      case "ok":
      case "good":
        return good;
      case "malfunctioning":
      case "under maintenance":
        return underMaintenance;
      case "defective":
        return defective;
      case "destroyed":
      case "damaged":
        return damaged;
      case "disposed":
        return disposed;
      default:
        return c;
    }
  }
}

/// Canonical global equipment inventory status values (matches STI-PRISM web).
class EquipmentInventoryStatuses {
  static const active = "Active";
  static const borrowed = "Borrowed";
  static const underMaintenance = "Under Maintenance";
  static const forReplacement = "For Replacement";
  static const disposed = "Disposed";

  static const List<String> all = [
    active,
    borrowed,
    underMaintenance,
    forReplacement,
    disposed,
  ];

  /// User-facing label matching STI-PRISM web (`Active` / `In Stock` → `Available`).
  static String label(String? status) {
    final s = (status ?? "").trim();
    final lower = s.toLowerCase();
    if (lower == "active" || lower == "in stock" || lower == "available") {
      return "Available";
    }
    return s;
  }

  /// Normalizes incoming display/legacy labels back to canonical API values.
  static String normalize(String? status) {
    final s = (status ?? "").trim();
    final lower = s.toLowerCase();
    if (lower == "active" || lower == "in stock" || lower == "available") {
      return active;
    }
    return s;
  }
}

/// Unified badge / pill color tokens for equipment conditions and statuses
/// (matches STI-PRISM web Tailwind emerald / sky / amber / orange / rose / slate).
class EquipmentBadgeTone {
  const EquipmentBadgeTone({
    required this.foreground,
    required this.background,
    required this.border,
  });

  final Color foreground;
  final Color background;
  final Color border;

  static const emerald = EquipmentBadgeTone(
    foreground: Color(0xFF047857),
    background: Color(0xFFECFDF5),
    border: Color(0xFFA7F3D0),
  );

  static const sky = EquipmentBadgeTone(
    foreground: Color(0xFF0369A1),
    background: Color(0xFFF0F9FF),
    border: Color(0xFFBAE6FD),
  );

  static const amber = EquipmentBadgeTone(
    foreground: Color(0xFFB45309),
    background: Color(0xFFFFFBEB),
    border: Color(0xFFFDE68A),
  );

  static const orange = EquipmentBadgeTone(
    foreground: Color(0xFFC2410C),
    background: Color(0xFFFFF7ED),
    border: Color(0xFFFDBA74),
  );

  static const rose = EquipmentBadgeTone(
    foreground: Color(0xFFBE123C),
    background: Color(0xFFFFF1F2),
    border: Color(0xFFFECDD3),
  );

  static const slate = EquipmentBadgeTone(
    foreground: Color(0xFF475569),
    background: Color(0xFFF8FAFC),
    border: Color(0xFFE2E8F0),
  );

  static EquipmentBadgeTone forCondition(String? condition) {
    switch (EquipmentConditions.normalize(condition)) {
      case EquipmentConditions.good:
        return emerald;
      case EquipmentConditions.underMaintenance:
        return amber;
      case EquipmentConditions.defective:
        return orange;
      case EquipmentConditions.damaged:
        return rose;
      case EquipmentConditions.disposed:
        return slate;
      default:
        return slate;
    }
  }

  static EquipmentBadgeTone forInventoryStatus(String? status) {
    final s = (status ?? "").trim().toLowerCase();
    if (s == "active" || s == "available" || s == "in stock" || s == "good") {
      return emerald;
    }
    if (s.contains("borrow")) return sky;
    if (s.contains("maintenance")) return amber;
    if (s.contains("replace")) return orange;
    if (s.contains("dispos")) return rose;
    return slate;
  }
}

/// Normalizes an equipment asset tag to uppercase `CLASSIFICATION-NAME-5DIGITS`
/// (e.g. `CEQ-KEYBOARD-00005`), stripping any leading `Tag` / `Tag:` prefix.
String normalizeEquipmentAssetTag(String? raw) {
  var tag = (raw ?? "").trim();
  if (tag.isEmpty || tag == "—" || tag.toLowerCase() == "null") return "";
  tag = tag.toUpperCase();
  if (tag.startsWith("TAG:") || tag.startsWith("TAG ")) {
    tag = tag.substring(4).trim();
  }
  return tag;
}

/// Display asset tags like STI-PRISM: `Tag CEQ-KEYBOARD-00005`.
String formatEquipmentAssetTag(String? raw, {bool withPrefix = true}) {
  final tag = normalizeEquipmentAssetTag(raw);
  if (tag.isEmpty) return "";
  return withPrefix ? "Tag $tag" : tag;
}
