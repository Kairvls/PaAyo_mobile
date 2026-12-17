import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart';

import '../core/constants/api.dart';
import '../models/computer_set_scan.dart';
import '../models/equipment.dart';
import '../models/equipment_full_profile.dart';
import '../models/maintenance_report.dart';
import '../utils/report_status.dart';

/// Thrown when a scanned QR code has no matching equipment (HTTP 404).
class EquipmentNotFoundException implements Exception {
  final String message;
  const EquipmentNotFoundException([this.message = "Equipment not found."]);
  @override
  String toString() => message;
}

class MaintenanceService {
  static const String baseUrl = Api.baseUrl;

  final Dio dio = Dio(
    BaseOptions(
      headers: {"Accept": "application/json"},
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 20),
      validateStatus: (status) => status != null && status < 500,
    ),
  );

  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  Future<void> _attachToken() async {
    final token = await _storage.read(key: "token");
    if (token != null) {
      dio.options.headers["Authorization"] = "Bearer $token";
    }
  }

  void _throwIfUnauthorized(Response res) {
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw Exception("Session expired. Please sign in again.");
    }
  }

  /// GET /maintenance/equipment/{qr}
  /// Resolves either a single equipment QR or a computer-set QR.
  Future<MaintenanceQrResolve> resolveQr(String qr) async {
    await _attachToken();
    final encoded = Uri.encodeComponent(qr.trim());
    final res = await dio.get(
      "$baseUrl/maintenance/equipment/$encoded",
      options: Options(validateStatus: (s) => s != null && s < 500),
    );
    final data = res.data;

    if (res.statusCode == 404 ||
        (data is Map && data["success"] == false)) {
      throw const EquipmentNotFoundException();
    }

    if (res.statusCode == 200 && data is Map) {
      final type = data["type"]?.toString();
      if (type == "computer_set" &&
          data["computer_set"] is Map &&
          data["members"] is List) {
        return MaintenanceQrComputerSet(
          ComputerSetScan.fromJson(
            Map<String, dynamic>.from(data["computer_set"] as Map),
            data["members"] as List,
          ),
        );
      }

      if (data["equipment"] != null) {
        return MaintenanceQrEquipment(
          Equipment.fromJson(
            Map<String, dynamic>.from(data["equipment"] as Map),
          ),
        );
      }
    }

    throw Exception("Unable to load equipment.");
  }

  /// GET /maintenance/equipment/{qr} — single equipment only.
  Future<Equipment> getEquipmentByQr(String qr) async {
    final resolved = await resolveQr(qr);
    if (resolved is MaintenanceQrEquipment) return resolved.equipment;
    throw const EquipmentNotFoundException();
  }

  /// POST /maintenance/schedule/{id}/complete
  Future<Response> completeSchedule({
    required int scheduleId,
    required String findings,
    required String repairAction,
    required String maintenanceStatus,
    String? replacementRemarks,
    String? proofImagePath,
  }) async {
    await _attachToken();

    final form = FormData.fromMap({
      "findings": findings,
      "repair_action": repairAction,
      "maintenance_status": maintenanceStatus,
      if (replacementRemarks != null && replacementRemarks.trim().isNotEmpty)
        "replacement_remarks": replacementRemarks.trim(),
      if (proofImagePath != null && proofImagePath.isNotEmpty)
        "proof_image": await MultipartFile.fromFile(proofImagePath),
    });

    return await dio.post(
      "$baseUrl/maintenance/schedule/$scheduleId/complete",
      data: form,
      options: Options(validateStatus: (s) => s != null && s < 500),
    );
  }

  /// GET /maintenance/equipment/{id}/profile
  Future<EquipmentFullProfile> getEquipmentProfile(int id) async {
    await _attachToken();
    final res = await dio.get("$baseUrl/maintenance/equipment/$id/profile");
    final data = res.data;

    if (res.statusCode == 404 ||
        (data is Map && data["success"] == false)) {
      throw const EquipmentNotFoundException();
    }

    if (res.statusCode == 200 && data is Map && data["equipment"] != null) {
      return EquipmentFullProfile.fromJson(Map<String, dynamic>.from(data));
    }

    throw Exception("Unable to load equipment profile.");
  }

  /// GET /maintenance/equipments
  Future<List<Equipment>> listEquipment({String? search}) async {
    await _attachToken();
    final res = await dio.get(
      "$baseUrl/maintenance/equipments",
      queryParameters: {
        if (search != null && search.trim().isNotEmpty) "search": search.trim(),
      },
    );
    _throwIfUnauthorized(res);
    final data = res.data;

    if (res.statusCode == 200 && data is Map && data["equipment"] is List) {
      return (data["equipment"] as List)
          .whereType<Map>()
          .map((e) => Equipment.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }

    return [];
  }

  /// GET /maintenance/histories
  Future<List<MaintenanceRecord>> listHistory({int limit = 50}) async {
    await _attachToken();
    final res = await dio.get(
      "$baseUrl/maintenance/histories",
      queryParameters: {"limit": limit},
    );
    _throwIfUnauthorized(res);
    final data = res.data;

    if (res.statusCode == 200 && data is Map && data["history"] is List) {
      return (data["history"] as List)
          .whereType<Map>()
          .map((e) => MaintenanceRecord.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }

    return [];
  }

  /// GET /maintenance/schedules
  Future<List<MaintenanceSchedule>> listSchedules({int limit = 50}) async {
    await _attachToken();
    final res = await dio.get(
      "$baseUrl/maintenance/schedules",
      queryParameters: {"limit": limit},
    );
    _throwIfUnauthorized(res);
    final data = res.data;

    if (res.statusCode == 200 && data is Map && data["schedules"] is List) {
      return (data["schedules"] as List)
          .whereType<Map>()
          .map((e) =>
              MaintenanceSchedule.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }

    return [];
  }

  /// GET /maintenance/recent
  Future<MaintenanceRecent> getRecent() async {
    await _attachToken();
    final res = await dio.get("$baseUrl/maintenance/recent");
    _throwIfUnauthorized(res);
    final data = res.data;

    if (res.statusCode == 200 && data is Map && data["success"] == true) {
      return MaintenanceRecent.fromJson(Map<String, dynamic>.from(data));
    }

    throw Exception("Unable to load recent activity.");
  }

  /// GET /maintenance/history/{equipmentId}
  Future<List<MaintenanceRecord>> getHistory(int equipmentId) async {
    await _attachToken();
    final res = await dio.get("$baseUrl/maintenance/history/$equipmentId");
    _throwIfUnauthorized(res);
    final data = res.data;

    if (res.statusCode == 200 && data is Map && data["history"] is List) {
      return (data["history"] as List)
          .whereType<Map>()
          .map((e) => MaintenanceRecord.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }

    return [];
  }

  /// POST /maintenance/history
  Future<Response> storeHistory({
    required int equipmentId,
    required int personnelId,
    required String findings,
    required String status,
    String? repairAction,
    String? replacementRemarks,
    String? partsUsed,
    double? repairCost,
    double? downtimeHours,
    String? conditionStatus,
    int? reportId,
    File? proofImage,
  }) async {
    await _attachToken();

    final formData = FormData.fromMap({
      "equipment_id": equipmentId,
      "personnel_id": personnelId,
      "findings": findings,
      "status": status,
      if (reportId != null) "report_id": reportId,
      if (repairAction != null && repairAction.isNotEmpty)
        "repair_action": repairAction,
      if (replacementRemarks != null && replacementRemarks.isNotEmpty)
        "replacement_remarks": replacementRemarks,
      if (partsUsed != null && partsUsed.isNotEmpty)
        "parts_used": partsUsed,
      "repair_cost": ?repairCost,
      "downtime_hours": ?downtimeHours,
      if (conditionStatus != null && conditionStatus.isNotEmpty)
        "condition_status": conditionStatus,
      if (proofImage != null)
        "proof_image": await MultipartFile.fromFile(
          proofImage.path,
          filename: basename(proofImage.path),
        ),
    });

    return await dio.post("$baseUrl/maintenance/history", data: formData);
  }

  /// PUT /maintenance/equipment/{id}
  Future<Response> updateEquipment({
    required int id,
    String? assetTag,
    String? brandName,
    String? model,
    String? serialNumber,
    required String conditionStatus,
    required String inventoryStatus,
    String? currentLocation,
  }) async {
    await _attachToken();
    return await dio.put(
      "$baseUrl/maintenance/equipment/$id",
      data: {
        "asset_tag": assetTag,
        "brand_name": brandName,
        "model": model,
        "serial_number": serialNumber,
        "condition_status": conditionStatus,
        "inventory_status": inventoryStatus,
        if (currentLocation != null && currentLocation.trim().isNotEmpty)
          "current_location": currentLocation.trim(),
      },
    );
  }

  /// GET /maintenance/schedule/{equipmentId}
  Future<List<MaintenanceSchedule>> getSchedules(int equipmentId) async {
    await _attachToken();
    final res = await dio.get("$baseUrl/maintenance/schedule/$equipmentId");
    final data = res.data;

    if (res.statusCode == 200 && data is Map && data["schedules"] is List) {
      return (data["schedules"] as List)
          .whereType<Map>()
          .map((e) =>
              MaintenanceSchedule.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    }

    // 404 (no schedule) or unexpected shape → empty list.
    return [];
  }

  /// POST /maintenance/schedule
  Future<Response> createSchedule({
    required int equipmentId,
    required String title,
    String? description,
    required String frequency,
    required DateTime nextDate,
  }) async {
    await _attachToken();

    String fmt(DateTime d) =>
        "${d.year.toString().padLeft(4, '0')}-"
        "${d.month.toString().padLeft(2, '0')}-"
        "${d.day.toString().padLeft(2, '0')}";

    return await dio.post(
      "$baseUrl/maintenance/schedule",
      data: {
        "equipment_id": equipmentId,
        "title": title,
        "description": description,
        "frequency": frequency,
        "next_date": fmt(nextDate),
      },
    );
  }

  /// PUT /maintenance/schedule/{scheduleId}
  Future<Response> updateSchedule({
    required int scheduleId,
    required String title,
    String? description,
    required String frequency,
    required DateTime nextDate,
    DateTime? lastDate,
    required String status,
  }) async {
    await _attachToken();

    String fmt(DateTime d) =>
        "${d.year.toString().padLeft(4, '0')}-"
        "${d.month.toString().padLeft(2, '0')}-"
        "${d.day.toString().padLeft(2, '0')}";

    return await dio.put(
      "$baseUrl/maintenance/schedule/$scheduleId",
      data: {
        "title": title,
        "description": description,
        "frequency": frequency,
        "next_date": fmt(nextDate),
        "last_date": lastDate != null ? fmt(lastDate) : null,
        "status": status,
      },
    );
  }

  /// GET /maintenance/reports
  ///
  /// [priority] is Critical / High / Medium / Low. The API still accepts
  /// legacy `urgency` (Urgent / Non-Urgent); priority levels are refined
  /// client-side from each report's severity.
  Future<List<MaintenanceReport>> listReports({
    String? status,
    String? priority,
    @Deprecated("Use priority") String? urgency,
    String? search,
    bool archive = false,
    String sort = "priority",
    int limit = 50,
  }) async {
    await _attachToken();

    final normalizedSort = (sort == "newest" || sort == "oldest")
        ? sort
        : "priority";
    final requestedPriority = (priority != null && priority.isNotEmpty)
        ? priority
        : null;
    final legacyUrgency = (urgency != null && urgency.isNotEmpty)
        ? urgency
        : null;

    // Approximate server bucket so Critical/High and Medium/Low pull the
    // right urgency group, then refine by exact priority locally.
    String? serverUrgency = legacyUrgency;
    if (requestedPriority != null) {
      serverUrgency =
          (requestedPriority == "Critical" || requestedPriority == "High")
              ? "Urgent"
              : "Non-Urgent";
    }

    final res = await dio.get(
      "$baseUrl/maintenance/reports",
      queryParameters: {
        if (status != null && status.isNotEmpty) "status": status,
        if (serverUrgency != null && serverUrgency.isNotEmpty)
          "urgency": serverUrgency,
        if (search != null && search.trim().isNotEmpty) "search": search.trim(),
        if (archive) "archive": 1,
        "sort": normalizedSort,
        "limit": limit,
      },
    );
    _throwIfUnauthorized(res);
    final data = res.data;

    if (res.statusCode == 200 && data is Map && data["reports"] is List) {
      var reports = (data["reports"] as List)
          .whereType<Map>()
          .map((e) =>
              MaintenanceReport.fromJson(Map<String, dynamic>.from(e)))
          .toList();

      if (requestedPriority != null) {
        reports = reports
            .where((r) => r.priority == requestedPriority)
            .toList();
      }

      reports.sort((a, b) {
        if (normalizedSort == "newest" || normalizedSort == "oldest") {
          final aDate = a.submittedAt ??
              a.updatedAt ??
              DateTime.fromMillisecondsSinceEpoch(0);
          final bDate = b.submittedAt ??
              b.updatedAt ??
              DateTime.fromMillisecondsSinceEpoch(0);
          final byDate = normalizedSort == "newest"
              ? bDate.compareTo(aDate)
              : aDate.compareTo(bDate);
          if (byDate != 0) return byDate;
          return normalizedSort == "newest"
              ? b.id.compareTo(a.id)
              : a.id.compareTo(b.id);
        }

        final byPriority =
            ReportPriorities.rank(b.priority)
                .compareTo(ReportPriorities.rank(a.priority));
        if (byPriority != 0) return byPriority;

        final aDate = a.updatedAt ??
            a.submittedAt ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final bDate = b.updatedAt ??
            b.submittedAt ??
            DateTime.fromMillisecondsSinceEpoch(0);
        final byDate = bDate.compareTo(aDate);
        if (byDate != 0) return byDate;
        return b.id.compareTo(a.id);
      });

      return reports;
    }

    return [];
  }

  /// GET /maintenance/reports/{id}
  Future<MaintenanceReport?> getReport(int id) async {
    await _attachToken();
    final res = await dio.get("$baseUrl/maintenance/reports/$id");
    _throwIfUnauthorized(res);
    final data = res.data;

    if (res.statusCode == 200 &&
        data is Map &&
        data["success"] == true &&
        data["report"] is Map) {
      return MaintenanceReport.fromJson(
        Map<String, dynamic>.from(data["report"] as Map),
      );
    }

    return null;
  }

  /// POST /maintenance/reports/{id}/status
  Future<Response> updateReportStatus({
    required int reportId,
    String? status,
    String? remarks,
    List<int>? reportItemIds,
    Map<int, String>? itemStatuses,
    File? proofImage,
    bool undo = false,
  }) async {
    await _attachToken();

    final formData = FormData();
    if (status != null && status.isNotEmpty) {
      formData.fields.add(MapEntry("status", status));
    }
    if (remarks != null && remarks.isNotEmpty) {
      formData.fields.add(MapEntry("remarks", remarks));
    }
    if (undo) {
      formData.fields.add(const MapEntry("undo", "1"));
    }
    if (reportItemIds != null) {
      for (final itemId in reportItemIds) {
        formData.fields.add(MapEntry("report_item_ids[]", itemId.toString()));
      }
    }
    if (itemStatuses != null && itemStatuses.isNotEmpty) {
      for (final entry in itemStatuses.entries) {
        formData.fields.add(
          MapEntry("item_statuses[${entry.key}]", entry.value),
        );
      }
    }
    if (proofImage != null) {
      formData.files.add(
        MapEntry(
          "proof_image",
          await MultipartFile.fromFile(
            proofImage.path,
            filename: basename(proofImage.path),
          ),
        ),
      );
    }

    return await dio.post(
      "$baseUrl/maintenance/reports/$reportId/status",
      data: formData,
    );
  }

  /// GET /maintenance/reports/{id}/replacement-stock
  Future<Map<String, dynamic>?> getReplacementStock({
    required int reportId,
    List<int>? itemIds,
  }) async {
    await _attachToken();
    final res = await dio.get(
      "$baseUrl/maintenance/reports/$reportId/replacement-stock",
      queryParameters: {
        if (itemIds != null && itemIds.isNotEmpty)
          "item_ids": itemIds.map((e) => e.toString()).toList(),
      },
    );
    _throwIfUnauthorized(res);
    if (res.statusCode == 200 && res.data is Map) {
      return Map<String, dynamic>.from(res.data as Map);
    }
    return null;
  }
}
