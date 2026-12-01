import 'package:flutter/material.dart';

/// Semester inspection item conditions — keep in sync with
/// `App\Support\SemesterInspections::CONDITIONS` on STI-PRISM.
class SemesterInspectionConditions {
  static const ok = "OK";
  static const malfunctioning = "Malfunctioning";
  static const defective = "Defective";
  static const destroyed = "Destroyed";

  static const List<String> all = [
    ok,
    malfunctioning,
    defective,
    destroyed,
  ];

  /// Web mapping hint (inspect → equipment condition / inventory).
  static const applyStatusHint =
      "OK→Good · Malfunctioning→Under Maintenance · Defective/Destroyed→For Replacement";
}

/// Badge / chip tones matching STI-PRISM semester inspection UI.
class SemesterInspectionTones {
  const SemesterInspectionTones({
    required this.foreground,
    required this.background,
    required this.border,
  });

  final Color foreground;
  final Color background;
  final Color border;

  /// Pending item status — amber (same family as other mobile pending badges).
  static const pending = SemesterInspectionTones(
    foreground: Color(0xFFB45309),
    background: Color(0xFFFFFBEB),
    border: Color(0xFFFDE68A),
  );

  /// Inspected without a condition — emerald.
  static const inspected = SemesterInspectionTones(
    foreground: Color(0xFF047857),
    background: Color(0xFFECFDF5),
    border: Color(0xFFA7F3D0),
  );

  /// Web `$conditionTone` for OK / Malfunctioning / Defective / Destroyed.
  static SemesterInspectionTones forCondition(String? condition) {
    switch ((condition ?? "").trim()) {
      case SemesterInspectionConditions.ok:
        return inspected;
      case SemesterInspectionConditions.malfunctioning:
        return const SemesterInspectionTones(
          foreground: Color(0xFFB45309),
          background: Color(0xFFFFFBEB),
          border: Color(0xFFFDE68A),
        );
      case SemesterInspectionConditions.defective:
        return const SemesterInspectionTones(
          foreground: Color(0xFFC2410C),
          background: Color(0xFFFFF7ED),
          border: Color(0xFFFDBA74),
        );
      case SemesterInspectionConditions.destroyed:
        return const SemesterInspectionTones(
          foreground: Color(0xFFBE123C),
          background: Color(0xFFFFF1F2),
          border: Color(0xFFFECDD3),
        );
      default:
        return const SemesterInspectionTones(
          foreground: Color(0xFF475569),
          background: Color(0xFFF8FAFC),
          border: Color(0xFFE2E8F0),
        );
    }
  }

  static SemesterInspectionTones forItemStatus({
    required bool isPending,
    String? condition,
  }) {
    if (isPending) return pending;
    return forCondition(condition);
  }
}

/// Display asset tags like STI-PRISM: `Tag CEQ-KEYBOARD-00013`.
String formatEquipmentAssetTag(String? raw) {
  var tag = (raw ?? "").trim().toUpperCase();
  if (tag.isEmpty) return "";
  if (tag.startsWith("TAG:") || tag.startsWith("TAG ")) {
    tag = tag.substring(4).trim();
  }
  if (tag.isEmpty) return "";
  return "Tag $tag";
}
