import 'package:flutter/material.dart';

import 'equipment_status.dart';

export 'equipment_status.dart'
    show formatEquipmentAssetTag, normalizeEquipmentAssetTag;

/// Semester inspection item conditions — aligned with global
/// [EquipmentConditions] on STI-PRISM.
class SemesterInspectionConditions {
  static const good = EquipmentConditions.good;
  static const underMaintenance = EquipmentConditions.underMaintenance;
  static const defective = EquipmentConditions.defective;
  static const damaged = EquipmentConditions.damaged;

  static const List<String> all = EquipmentConditions.inspectable;

  /// Web mapping hint (inspect → equipment condition / inventory).
  static const applyStatusHint =
      "Good→Available · Under Maintenance→Under Maintenance · Defective/Damaged→For Replacement";
}

/// Badge / chip tones matching STI-PRISM global condition & inspection UI.
class SemesterInspectionTones {
  const SemesterInspectionTones({
    required this.foreground,
    required this.background,
    required this.border,
  });

  final Color foreground;
  final Color background;
  final Color border;

  /// Pending item status — amber.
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

  static SemesterInspectionTones _fromBadgeTone(EquipmentBadgeTone tone) {
    return SemesterInspectionTones(
      foreground: tone.foreground,
      background: tone.background,
      border: tone.border,
    );
  }

  /// Global condition tones for Good / Under Maintenance / Defective / Damaged / Disposed
  /// (with backward compatibility for legacy OK / Malfunctioning / Destroyed).
  static SemesterInspectionTones forCondition(String? condition) {
    return _fromBadgeTone(EquipmentBadgeTone.forCondition(condition));
  }

  static SemesterInspectionTones forItemStatus({
    required bool isPending,
    String? condition,
  }) {
    if (isPending) return pending;
    return forCondition(condition);
  }
}
