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

class BorrowCautionItem {
  final String name;
  final int qty;
  final int? days;
  final String daysLabel;

  const BorrowCautionItem({
    required this.name,
    required this.qty,
    this.days,
    required this.daysLabel,
  });

  factory BorrowCautionItem.fromJson(Map<String, dynamic> json) {
    return BorrowCautionItem(
      name: json["name"]?.toString() ?? "Equipment",
      qty: int.tryParse(json["qty"]?.toString() ?? "") ?? 1,
      days: int.tryParse(json["days"]?.toString() ?? ""),
      daysLabel: json["days_label"]?.toString() ?? "",
    );
  }
}

class BorrowCaution {
  final int overdue;
  final int open;
  final List<BorrowCautionItem> overdueItems;
  final List<BorrowCautionItem> borrowedItems;

  const BorrowCaution({
    required this.overdue,
    required this.open,
    required this.overdueItems,
    required this.borrowedItems,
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

    return BorrowCaution(
      overdue: int.tryParse(json["overdue"]?.toString() ?? "") ?? 0,
      open: int.tryParse(json["open"]?.toString() ?? "") ?? 0,
      overdueItems: list(json["overdue_items"]),
      borrowedItems: list(json["borrowed_items"]),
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
  final String name;
  final int qty;
  final String assetTag;
  final String serial;
  final String room;

  const BorrowSlipItem({
    required this.name,
    required this.qty,
    this.assetTag = "",
    this.serial = "",
    this.room = "",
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
    return BorrowSlipItem(
      name: json["name"]?.toString() ?? "Equipment",
      qty: int.tryParse(json["qty"]?.toString() ?? "") ?? 1,
      assetTag: json["asset_tag"]?.toString() ??
          json["assetTag"]?.toString() ??
          "",
      serial: json["serial"]?.toString() ?? "",
      room: json["room"]?.toString() ?? "",
    );
  }
}

class BorrowSlip {
  final String slipNo;
  final String status;
  final String statusLabel;
  final String? borrowFrom;
  final String? expectedReturn;
  final String? denialReason;
  final List<BorrowSlipItem> items;

  const BorrowSlip({
    required this.slipNo,
    required this.status,
    required this.statusLabel,
    this.borrowFrom,
    this.expectedReturn,
    this.denialReason,
    required this.items,
  });

  factory BorrowSlip.fromJson(Map<String, dynamic> json) {
    final rawItems = json["items"];
    final items = rawItems is List
        ? rawItems
            .whereType<Map>()
            .map((e) => BorrowSlipItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <BorrowSlipItem>[];

    return BorrowSlip(
      slipNo: json["slip_no"]?.toString() ?? "",
      status: json["status"]?.toString() ?? "",
      statusLabel: json["status_label"]?.toString() ??
          json["status"]?.toString() ??
          "",
      borrowFrom: json["borrow_from"]?.toString(),
      expectedReturn: json["expected_return"]?.toString(),
      denialReason: json["denial_reason"]?.toString(),
      items: items,
    );
  }
}
