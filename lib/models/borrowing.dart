class BorrowCatalogItem {
  final int id;
  final String name;
  final String room;
  final int roomId;
  final String assetTag;
  final String serial;
  final String brand;
  final String model;
  final String tracking;
  final int stock;
  final int available;
  final int pending;

  const BorrowCatalogItem({
    required this.id,
    required this.name,
    required this.room,
    required this.roomId,
    required this.assetTag,
    this.serial = "",
    this.brand = "",
    this.model = "",
    required this.tracking,
    required this.stock,
    required this.available,
    required this.pending,
  });

  factory BorrowCatalogItem.fromJson(Map<String, dynamic> json) {
    int n(dynamic v) => int.tryParse(v?.toString() ?? "") ?? 0;
    return BorrowCatalogItem(
      id: n(json["id"] ?? json["equipment_id"]),
      name: json["name"]?.toString() ??
          json["equipment_name"]?.toString() ??
          "Equipment",
      room: json["room"]?.toString() ??
          json["room_name"]?.toString() ??
          "",
      roomId: n(json["roomId"] ?? json["room_id"]),
      assetTag: json["assetTag"]?.toString() ??
          json["asset_tag"]?.toString() ??
          json["equipment_asset_tag"]?.toString() ??
          "",
      serial: json["serial"]?.toString() ??
          json["equipment_serial_number"]?.toString() ??
          "",
      brand: json["brand"]?.toString() ??
          json["equipment_brand_name"]?.toString() ??
          "",
      model: json["model"]?.toString() ??
          json["equipment_model"]?.toString() ??
          "",
      tracking: json["tracking"]?.toString() ?? "Individual",
      stock: n(json["stock"] ?? json["equipment_quantity"]),
      available: n(json["available"]),
      pending: n(json["pending"]),
    );
  }
}

class BorrowUpcomingReservation {
  final String equipment;
  final int qty;
  final String status;
  final String window;

  const BorrowUpcomingReservation({
    required this.equipment,
    required this.qty,
    required this.status,
    required this.window,
  });

  factory BorrowUpcomingReservation.fromJson(Map<String, dynamic> json) {
    return BorrowUpcomingReservation(
      equipment: (json["equipment"] ?? "Equipment").toString().trim(),
      qty: int.tryParse(json["qty"]?.toString() ?? "") ?? 1,
      status: (json["status"] ?? "Pending").toString().trim(),
      window: (json["window"] ?? "").toString().trim(),
    );
  }
}

class BorrowCautionItem {
  final String name;
  final String assetTag;
  final int qty;
  final int? days;
  final String daysLabel;
  final double estimatedLateFee;

  const BorrowCautionItem({
    required this.name,
    this.assetTag = "",
    required this.qty,
    this.days,
    required this.daysLabel,
    this.estimatedLateFee = 0.0,
  });

  factory BorrowCautionItem.fromJson(Map<String, dynamic> json) {
    return BorrowCautionItem(
      name: json["name"]?.toString() ?? "Equipment",
      assetTag: json["asset_tag"]?.toString() ??
          json["assetTag"]?.toString() ??
          "",
      qty: int.tryParse(json["qty"]?.toString() ?? "") ?? 1,
      days: int.tryParse(json["days"]?.toString() ?? ""),
      daysLabel: json["days_label"]?.toString() ?? "",
      estimatedLateFee:
          double.tryParse(json["estimated_late_fee"]?.toString() ?? "") ?? 0.0,
    );
  }
}

class BorrowCaution {
  final int overdue;
  final int open;
  final List<BorrowCautionItem> overdueItems;
  final List<BorrowCautionItem> borrowedItems;
  final double lateFeePerDay;
  final double totalAccruedLateFee;
  final double totalUnpaidFees;

  const BorrowCaution({
    required this.overdue,
    required this.open,
    required this.overdueItems,
    required this.borrowedItems,
    this.lateFeePerDay = 0.0,
    this.totalAccruedLateFee = 0.0,
    this.totalUnpaidFees = 0.0,
  });

  bool get hasAny => open > 0 || overdue > 0;

  factory BorrowCaution.fromJson(Map<String, dynamic>? json) {
    json ??= const {};
    List<BorrowCautionItem> list(dynamic raw) {
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map((e) => BorrowCautionItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }

    double dbl(dynamic v) => double.tryParse(v?.toString() ?? "") ?? 0.0;

    return BorrowCaution(
      overdue: int.tryParse(json["overdue"]?.toString() ?? "") ?? 0,
      open: int.tryParse(json["open"]?.toString() ?? "") ?? 0,
      overdueItems: list(json["overdue_items"]),
      borrowedItems: list(json["borrowed_items"]),
      lateFeePerDay: dbl(json["late_fee_per_day"]),
      totalAccruedLateFee: dbl(json["total_accrued_late_fee"]),
      totalUnpaidFees: dbl(json["total_unpaid_fees"]),
    );
  }
}

class BorrowPendingOverride {
  final int overrideId;
  final String urgentPurpose;
  final String createdAt;

  const BorrowPendingOverride({
    required this.overrideId,
    required this.urgentPurpose,
    required this.createdAt,
  });

  factory BorrowPendingOverride.fromJson(Map<String, dynamic> json) {
    return BorrowPendingOverride(
      overrideId: int.tryParse(json["override_id"]?.toString() ?? "") ?? 0,
      urgentPurpose: json["urgent_purpose"]?.toString().trim() ?? "",
      createdAt: json["created_at"]?.toString().trim() ?? "",
    );
  }
}

class BorrowRejectedOverride {
  final String reviewRemarks;
  final String reviewedAt;

  const BorrowRejectedOverride({
    required this.reviewRemarks,
    required this.reviewedAt,
  });

  factory BorrowRejectedOverride.fromJson(Map<String, dynamic> json) {
    return BorrowRejectedOverride(
      reviewRemarks: json["review_remarks"]?.toString().trim() ?? "",
      reviewedAt: json["reviewed_at"]?.toString().trim() ?? "",
    );
  }
}

class BorrowBlockStatus {
  final bool blocked;
  final int? blockId;
  final String reason;
  final String blockedAt;
  final bool hasActivePass;
  final int? passOverrideId;
  final String? passExpiresAt;
  final String? passExpiresTime;
  final int passRemainingMinutes;
  final int passRemainingSeconds;
  final BorrowPendingOverride? pendingRequest;
  final BorrowRejectedOverride? latestRejected;

  const BorrowBlockStatus({
    this.blocked = false,
    this.blockId,
    this.reason = "",
    this.blockedAt = "",
    this.hasActivePass = false,
    this.passOverrideId,
    this.passExpiresAt,
    this.passExpiresTime,
    this.passRemainingMinutes = 0,
    this.passRemainingSeconds = 0,
    this.pendingRequest,
    this.latestRejected,
  });

  bool get isRestricted => blocked && !hasActivePass;

  factory BorrowBlockStatus.fromJson(Map<String, dynamic>? json) {
    if (json == null || json["blocked"] != true) {
      return const BorrowBlockStatus();
    }
    return BorrowBlockStatus(
      blocked: true,
      blockId: int.tryParse(json["block_id"]?.toString() ?? ""),
      reason: json["reason"]?.toString().trim() ?? "",
      blockedAt: json["blocked_at"]?.toString().trim() ?? "",
      hasActivePass: json["has_active_pass"] == true,
      passOverrideId: int.tryParse(json["pass_override_id"]?.toString() ?? ""),
      passExpiresAt: json["pass_expires_at_iso"]?.toString().trim() ??
          json["pass_expires_at"]?.toString().trim(),
      passExpiresTime: json["pass_expires_time"]?.toString().trim(),
      passRemainingMinutes:
          int.tryParse(json["pass_remaining_minutes"]?.toString() ?? "") ?? 0,
      passRemainingSeconds:
          int.tryParse(json["pass_remaining_seconds"]?.toString() ?? "") ?? 0,
      pendingRequest: json["pending_request"] is Map
          ? BorrowPendingOverride.fromJson(
              Map<String, dynamic>.from(json["pending_request"] as Map),
            )
          : null,
      latestRejected: json["latest_rejected"] is Map
          ? BorrowRejectedOverride.fromJson(
              Map<String, dynamic>.from(json["latest_rejected"] as Map),
            )
          : null,
    );
  }
}

class BorrowBorrower {
  final String name;
  final String employeeId;
  final String department;
  final int? custodianId;

  const BorrowBorrower({
    required this.name,
    required this.employeeId,
    required this.department,
    this.custodianId,
  });

  factory BorrowBorrower.fromJson(Map<String, dynamic>? json) {
    json ??= const {};
    return BorrowBorrower(
      name: json["name"]?.toString() ?? "",
      employeeId: json["employee_id"]?.toString() ?? "",
      department: json["department"]?.toString() ?? "",
      custodianId: int.tryParse(json["custodian_id"]?.toString() ?? ""),
    );
  }
}

class BorrowSubmitResult {
  final String message;
  final String slipNo;
  final int lineCount;
  final String status;
  final String? borrowFrom;
  final String? expectedReturn;
  final String nextStep;

  const BorrowSubmitResult({
    required this.message,
    required this.slipNo,
    required this.lineCount,
    required this.status,
    this.borrowFrom,
    this.expectedReturn,
    required this.nextStep,
  });

  factory BorrowSubmitResult.fromJson(Map<String, dynamic> json) {
    return BorrowSubmitResult(
      message: json["message"]?.toString() ?? "Request submitted.",
      slipNo: json["slip_no"]?.toString() ?? "",
      lineCount: int.tryParse(json["line_count"]?.toString() ?? "") ?? 0,
      status: json["status"]?.toString() ?? "Pending",
      borrowFrom: json["borrow_from"]?.toString(),
      expectedReturn: json["expected_return"]?.toString(),
      nextStep: json["next_step"]?.toString() ?? "",
    );
  }
}

class BorrowSlipItem {
  final int equipmentId;
  final String name;
  final int qty;
  final String assetTag;
  final String serial;
  final String room;
  final String? returnCondition;
  final double lateFee;
  final double damageFee;

  const BorrowSlipItem({
    this.equipmentId = 0,
    required this.name,
    required this.qty,
    this.assetTag = "",
    this.serial = "",
    this.room = "",
    this.returnCondition,
    this.lateFee = 0.0,
    this.damageFee = 0.0,
  });

  String get uniquenessLabel {
    final bits = <String>[
      if (assetTag.trim().isNotEmpty) assetTag.trim(),
      if (serial.trim().isNotEmpty) "SN ${serial.trim()}",
      if (room.trim().isNotEmpty) room.trim(),
    ];
    return bits.join(" · ");
  }

  factory BorrowSlipItem.fromJson(Map<String, dynamic> json) {
    final cond = json["return_condition"]?.toString().trim();
    return BorrowSlipItem(
      equipmentId: int.tryParse(
            (json["equipment_id"] ?? json["id"])?.toString() ?? "",
          ) ??
          0,
      name: json["name"]?.toString() ?? "Equipment",
      qty: int.tryParse(json["qty"]?.toString() ?? "") ?? 1,
      assetTag: json["asset_tag"]?.toString() ??
          json["assetTag"]?.toString() ??
          "",
      serial: json["serial"]?.toString() ?? "",
      room: json["room"]?.toString() ?? "",
      returnCondition: (cond == null || cond.isEmpty) ? null : cond,
      lateFee: double.tryParse(json["late_fee"]?.toString() ?? "") ?? 0.0,
      damageFee: double.tryParse(json["damage_fee"]?.toString() ?? "") ?? 0.0,
    );
  }
}

class BorrowSlip {
  final String slipNo;
  final String status;
  final String statusLabel;
  final String? borrowFrom;
  final String? borrowFromIso;
  final String? expectedReturn;
  final String? expectedReturnIso;
  final String? releasedAt;
  final String? releasedByName;
  final String? actualReturnAt;
  final String location;
  final String purpose;
  final bool canEdit;
  final bool canCancel;
  final String? denialReason;
  final int lateDays;
  final double lateFee;
  final double damageFee;
  final double totalFee;
  final String? feeStatus;
  final String? feeOrNumber;
  final String? feeSettlementNotes;
  final int daysOverdue;
  final double estimatedLateFee;
  final double lateFeePerDay;
  final List<BorrowSlipItem> items;

  const BorrowSlip({
    required this.slipNo,
    required this.status,
    required this.statusLabel,
    this.borrowFrom,
    this.borrowFromIso,
    this.expectedReturn,
    this.expectedReturnIso,
    this.releasedAt,
    this.releasedByName,
    this.actualReturnAt,
    this.location = "",
    this.purpose = "",
    this.canEdit = false,
    this.canCancel = false,
    this.denialReason,
    this.lateDays = 0,
    this.lateFee = 0.0,
    this.damageFee = 0.0,
    this.totalFee = 0.0,
    this.feeStatus,
    this.feeOrNumber,
    this.feeSettlementNotes,
    this.daysOverdue = 0,
    this.estimatedLateFee = 0.0,
    this.lateFeePerDay = 0.0,
    required this.items,
  });

  bool get isPending => status.trim().toLowerCase() == "pending";
  bool get isOverdue => status.trim().toLowerCase() == "overdue";
  double get effectiveLateFee => lateFee > 0 ? lateFee : estimatedLateFee;
  double get effectiveTotalFee =>
      totalFee > 0 ? totalFee : (effectiveLateFee + damageFee);
  bool get hasPenalties =>
      effectiveLateFee > 0 || damageFee > 0 || totalFee > 0;

  factory BorrowSlip.fromJson(Map<String, dynamic> json) {
    final rawItems = json["items"];
    final items = rawItems is List
        ? rawItems
            .whereType<Map>()
            .map((e) => BorrowSlipItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <BorrowSlipItem>[];

    final status = json["status"]?.toString() ?? "";
    final pending = status.trim().toLowerCase() == "pending";
    bool parseFlag(dynamic raw, bool fallback) {
      if (raw is bool) return raw;
      if (raw is num) return raw != 0;
      if (raw is String) {
        final v = raw.trim().toLowerCase();
        if (v == "true" || v == "1") return true;
        if (v == "false" || v == "0") return false;
      }
      return fallback;
    }

    String? optStr(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty || s == "null") ? null : s;
    }

    double dbl(dynamic v) => double.tryParse(v?.toString() ?? "") ?? 0.0;
    int numInt(dynamic v) => int.tryParse(v?.toString() ?? "") ?? 0;

    final parsedLateFee = dbl(json["late_fee"]);
    final parsedDamageFee = dbl(json["damage_fee"]);
    final parsedTotal = dbl(json["total_fee"]);

    return BorrowSlip(
      slipNo: json["slip_no"]?.toString() ?? "",
      status: status,
      statusLabel: json["status_label"]?.toString() ?? status,
      borrowFrom: json["borrow_from"]?.toString(),
      borrowFromIso: json["borrow_from_iso"]?.toString() ??
          json["borrowing_date"]?.toString(),
      expectedReturn: json["expected_return"]?.toString(),
      expectedReturnIso: json["expected_return_iso"]?.toString() ??
          json["borrowing_expected_return_date"]?.toString(),
      releasedAt: optStr(json["released_at"]),
      releasedByName: optStr(json["released_by_name"]),
      actualReturnAt: optStr(json["actual_return_at"]),
      location: (json["location"] ??
              json["borrowing_event_location"] ??
              "")
          .toString()
          .trim(),
      purpose: (json["purpose"] ?? json["borrowing_purpose"] ?? "")
          .toString()
          .trim(),
      canEdit: parseFlag(json["can_edit"], pending),
      canCancel: parseFlag(json["can_cancel"], pending),
      denialReason: json["denial_reason"]?.toString(),
      lateDays: numInt(json["late_days"]),
      lateFee: parsedLateFee,
      damageFee: parsedDamageFee,
      totalFee:
          parsedTotal > 0 ? parsedTotal : (parsedLateFee + parsedDamageFee),
      feeStatus: optStr(json["fee_status"]),
      feeOrNumber: optStr(json["fee_or_number"]),
      feeSettlementNotes: optStr(json["fee_settlement_notes"]),
      daysOverdue: numInt(json["days_overdue"]),
      estimatedLateFee: dbl(json["estimated_late_fee"]),
      lateFeePerDay: dbl(json["late_fee_per_day"]),
      items: items,
    );
  }
}

/// Groups same-kind borrowable units in the same room into one editable-quantity set.
class BorrowSetSelection {
  final String groupKey;
  final String name;
  final int roomId;
  final String room;
  final List<BorrowCatalogItem> units;
  int requestedQty;

  BorrowSetSelection({
    required this.groupKey,
    required this.name,
    required this.roomId,
    required this.room,
    required this.units,
    this.requestedQty = 1,
  });

  static String keyFor(int roomId, String name) =>
      "${roomId}_${name.trim().toLowerCase()}";

  int get maxSelectable {
    if (units.isEmpty) return 1;
    var total = 0;
    for (final u in units) {
      total += u.available > 0 ? u.available : 1;
    }
    return total > 0 ? total : units.length;
  }
}

class AdminReleasedUnit {
  final int equipmentId;
  final String assetTag;
  final String qrId;
  final String name;
  final String serial;
  final String room;
  String? returnStatus;
  String? returnRemarks;

  AdminReleasedUnit({
    required this.equipmentId,
    required this.assetTag,
    this.qrId = "",
    required this.name,
    this.serial = "",
    this.room = "",
    this.returnStatus,
    this.returnRemarks,
  });

  factory AdminReleasedUnit.fromJson(Map<String, dynamic> json) {
    return AdminReleasedUnit(
      equipmentId: int.tryParse(
            (json["equipment_id"] ?? json["id"])?.toString() ?? "",
          ) ??
          0,
      assetTag: (json["asset_tag"] ??
              json["assetTag"] ??
              json["equipment_asset_tag"] ??
              "")
          .toString()
          .trim(),
      qrId: (json["qr_id"] ?? json["qr"] ?? "").toString().trim(),
      name: (json["name"] ?? json["equipment_name"] ?? "Equipment")
          .toString()
          .trim(),
      serial: (json["serial"] ?? json["equipment_serial_number"] ?? "")
          .toString()
          .trim(),
      room: (json["room"] ?? json["room_name"] ?? "").toString().trim(),
      returnStatus: json["return_status"]?.toString().trim(),
      returnRemarks: json["return_remarks"]?.toString().trim(),
    );
  }
}

class AdminBorrowLine {
  final int lineId;
  final String equipmentName;
  final int roomId;
  final String roomName;
  final int requestedQty;
  final int availableUnits;
  final List<AdminReleasedUnit> scannedUnits;

  AdminBorrowLine({
    required this.lineId,
    required this.equipmentName,
    required this.roomId,
    required this.roomName,
    required this.requestedQty,
    this.availableUnits = 0,
    List<AdminReleasedUnit>? scannedUnits,
  }) : scannedUnits = scannedUnits ?? <AdminReleasedUnit>[];

  bool get isFilled => scannedUnits.length >= requestedQty;

  factory AdminBorrowLine.fromJson(Map<String, dynamic> json) {
    int n(dynamic v) => int.tryParse(v?.toString() ?? "") ?? 0;
    final rawScanned = json["scanned_units"] ?? json["released_units"];
    final scanned = rawScanned is List
        ? rawScanned
            .whereType<Map>()
            .map((e) => AdminReleasedUnit.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <AdminReleasedUnit>[];

    return AdminBorrowLine(
      lineId: n(json["line_id"] ?? json["id"]),
      equipmentName:
          (json["equipment_name"] ?? json["name"] ?? "Equipment").toString().trim(),
      roomId: n(json["room_id"] ?? json["roomId"]),
      roomName: (json["room_name"] ?? json["room"] ?? "").toString().trim(),
      requestedQty: n(json["requested_qty"] ?? json["quantity"] ?? json["qty"]) > 0
          ? n(json["requested_qty"] ?? json["quantity"] ?? json["qty"])
          : 1,
      availableUnits: n(json["available_units"] ?? json["available"]),
      scannedUnits: scanned,
    );
  }
}

class AdminBorrowSlip {
  final String slipNo;
  final String status;
  final String statusLabel;
  final String borrowerName;
  final String borrowerEmployeeId;
  final String? borrowFrom;
  final String? borrowFromIso;
  final String? expectedReturn;
  final String? expectedReturnIso;
  final String? releasedAt;
  final String? releasedByName;
  final int daysOverdue;
  final double estimatedLateFee;
  final double lateFeePerDay;
  final String location;
  final String purpose;
  final List<AdminBorrowLine> lines;
  final List<AdminReleasedUnit> releasedUnits;

  const AdminBorrowSlip({
    required this.slipNo,
    required this.status,
    required this.statusLabel,
    required this.borrowerName,
    required this.borrowerEmployeeId,
    this.borrowFrom,
    this.borrowFromIso,
    this.expectedReturn,
    this.expectedReturnIso,
    this.releasedAt,
    this.releasedByName,
    this.daysOverdue = 0,
    this.estimatedLateFee = 0.0,
    this.lateFeePerDay = 0.0,
    this.location = "",
    this.purpose = "",
    required this.lines,
    required this.releasedUnits,
  });

  int get totalRequested =>
      lines.fold<int>(0, (sum, l) => sum + l.requestedQty);

  factory AdminBorrowSlip.fromJson(Map<String, dynamic> json) {
    final rawLines = json["lines"] ?? json["items"];
    final lines = rawLines is List
        ? rawLines
            .whereType<Map>()
            .map((e) => AdminBorrowLine.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <AdminBorrowLine>[];

    final rawReleased = json["released_units"];
    final released = rawReleased is List
        ? rawReleased
            .whereType<Map>()
            .map((e) => AdminReleasedUnit.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <AdminReleasedUnit>[];

    String? optStr(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty || s == "null") ? null : s;
    }

    final status = (json["status"] ?? "").toString().trim();
    return AdminBorrowSlip(
      slipNo: (json["slip_no"] ?? "").toString().trim(),
      status: status,
      statusLabel: (json["status_label"] ?? status).toString().trim(),
      borrowerName: (json["borrower_name"] ?? json["borrower"]?["name"] ?? "")
          .toString()
          .trim(),
      borrowerEmployeeId: (json["borrower_employee_id"] ??
              json["borrower"]?["employee_id"] ??
              "")
          .toString()
          .trim(),
      borrowFrom: json["borrow_from"]?.toString(),
      borrowFromIso: json["borrow_from_iso"]?.toString(),
      expectedReturn: json["expected_return"]?.toString(),
      expectedReturnIso: json["expected_return_iso"]?.toString(),
      releasedAt: optStr(json["released_at"]),
      releasedByName: optStr(json["released_by_name"]),
      daysOverdue: int.tryParse(json["days_overdue"]?.toString() ?? "") ?? 0,
      estimatedLateFee:
          double.tryParse(json["estimated_late_fee"]?.toString() ?? "") ?? 0.0,
      lateFeePerDay:
          double.tryParse(json["late_fee_per_day"]?.toString() ?? "") ?? 0.0,
      location: (json["location"] ?? json["borrowing_event_location"] ?? "")
          .toString()
          .trim(),
      purpose: (json["purpose"] ?? json["borrowing_purpose"] ?? "")
          .toString()
          .trim(),
      lines: lines,
      releasedUnits: released,
    );
  }
}

/// Computes the final bulk-return payload, revealing every unscanned released
/// unit as `missing` while preserving `good` / `damaged` statuses for scanned units.
List<AdminReleasedUnit> buildFinalReturnSummary({
  required List<AdminReleasedUnit> releasedUnits,
  required Map<int, ({String status, String? remarks})> scannedResults,
}) {
  return releasedUnits.map((u) {
    final scanned = scannedResults[u.equipmentId];
    return AdminReleasedUnit(
      equipmentId: u.equipmentId,
      assetTag: u.assetTag,
      qrId: u.qrId,
      name: u.name,
      serial: u.serial,
      room: u.room,
      returnStatus: scanned?.status ?? "missing",
      returnRemarks: scanned?.remarks,
    );
  }).toList();
}

/// Computes an individual/partial return payload containing ONLY scanned units
/// (`good` / `damaged`), leaving unscanned units out on loan.
List<AdminReleasedUnit> buildPartialReturnSummary({
  required List<AdminReleasedUnit> releasedUnits,
  required Map<int, ({String status, String? remarks})> scannedResults,
}) {
  final out = <AdminReleasedUnit>[];
  for (final u in releasedUnits) {
    final scanned = scannedResults[u.equipmentId];
    if (scanned == null) continue;
    out.add(
      AdminReleasedUnit(
        equipmentId: u.equipmentId,
        assetTag: u.assetTag,
        qrId: u.qrId,
        name: u.name,
        serial: u.serial,
        room: u.room,
        returnStatus: scanned.status,
        returnRemarks: scanned.remarks,
      ),
    );
  }
  return out;
}
