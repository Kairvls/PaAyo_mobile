import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/constants/api.dart';
import '../models/borrowing.dart';
import '../utils/api_errors.dart';

/// System Administrator (`role_id == 1`) borrowing release & bulk return API.
class AdminBorrowService {
  static const String baseUrl = Api.baseUrl;

  final Dio _dio = Dio(
    BaseOptions(
      headers: {"Accept": "application/json"},
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 30),
    ),
  );

  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  Future<Options> _authOptions({Duration? receiveTimeout}) async {
    final token = await _storage.read(key: "token");
    return Options(
      headers: {
        "Accept": "application/json",
        if (token != null && token.isNotEmpty) "Authorization": "Bearer $token",
      },
      receiveTimeout: receiveTimeout ?? const Duration(seconds: 30),
      validateStatus: (s) => s != null && s < 500,
    );
  }

  /// Fetches slips waiting for QR release and slips currently out for QR return.
  Future<
      ({
        bool success,
        String? message,
        List<AdminBorrowSlip> toRelease,
        List<AdminBorrowSlip> toReturn,
      })> getQueue() async {
    try {
      final response = await _dio.get(
        "$baseUrl/admin/borrowing/queue",
        options: await _authOptions(),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        List<AdminBorrowSlip> parseList(dynamic raw) {
          if (raw is! List) return const [];
          return raw
              .whereType<Map>()
              .map((e) => AdminBorrowSlip.fromJson(Map<String, dynamic>.from(e)))
              .toList();
        }

        return (
          success: true,
          message: null,
          toRelease: parseList(data["to_release"]),
          toReturn: parseList(data["to_return"]),
        );
      }
      return (
        success: false,
        message: ApiErrors.failureMessage(
          data,
          statusCode: response.statusCode,
          fallback: "Could not load borrowing queue.",
        ),
        toRelease: const <AdminBorrowSlip>[],
        toReturn: const <AdminBorrowSlip>[],
      );
    } on DioException catch (e) {
      return (
        success: false,
        message: e.response == null
            ? ApiErrors.noConnection
            : ApiErrors.failureMessage(
                e.response?.data,
                statusCode: e.response?.statusCode,
                fallback: "Could not load borrowing queue.",
              ),
        toRelease: const <AdminBorrowSlip>[],
        toReturn: const <AdminBorrowSlip>[],
      );
    } catch (_) {
      return (
        success: false,
        message: ApiErrors.noConnection,
        toRelease: const <AdminBorrowSlip>[],
        toReturn: const <AdminBorrowSlip>[],
      );
    }
  }

  /// Verifies a scanned QR code during System Admin releasing.
  Future<({bool success, String? message, int? lineId, AdminReleasedUnit? unit})>
      verifyReleaseQr({
    required String slipNo,
    required String qr,
  }) async {
    try {
      final response = await _dio.post(
        "$baseUrl/admin/borrowing/${Uri.encodeComponent(slipNo.trim())}/release/scan",
        data: {"qr": qr.trim()},
        options: await _authOptions(),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        final rawUnit = data["unit"] ?? data["equipment"];
        final unit = rawUnit is Map
            ? AdminReleasedUnit.fromJson(Map<String, dynamic>.from(rawUnit))
            : null;
        return (
          success: unit != null,
          message: unit == null ? "Unexpected unit data." : null,
          lineId: int.tryParse(data["line_id"]?.toString() ?? ""),
          unit: unit,
        );
      }
      return (
        success: false,
        message: ApiErrors.failureMessage(
          data,
          statusCode: response.statusCode,
          fallback: "QR code does not match any pending item in this request.",
        ),
        lineId: null,
        unit: null,
      );
    } on DioException catch (e) {
      return (
        success: false,
        message: e.response == null
            ? ApiErrors.noConnection
            : ApiErrors.failureMessage(
                e.response?.data,
                statusCode: e.response?.statusCode,
                fallback: "Could not verify QR code.",
              ),
        lineId: null,
        unit: null,
      );
    } catch (_) {
      return (
        success: false,
        message: ApiErrors.noConnection,
        lineId: null,
        unit: null,
      );
    }
  }

  /// Commits the scanned individual equipment IDs for release (full or partial).
  Future<
      ({
        bool success,
        String message,
        int releasedCount,
        int requestedCount,
        String? releasedAt,
        String? releasedByName,
        List<AdminReleasedUnit> releasedUnits,
      })> completeRelease({
    required String slipNo,
    required List<int> equipmentIds,
  }) async {
    try {
      final response = await _dio.post(
        "$baseUrl/admin/borrowing/${Uri.encodeComponent(slipNo.trim())}/release/complete",
        data: {"equipment_ids": equipmentIds},
        options: await _authOptions(receiveTimeout: const Duration(seconds: 45)),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        final rawUnits = data["released_units"];
        final units = rawUnits is List
            ? rawUnits
                .whereType<Map>()
                .map(
                  (e) => AdminReleasedUnit.fromJson(
                    Map<String, dynamic>.from(e),
                  ),
                )
                .toList()
            : const <AdminReleasedUnit>[];
        return (
          success: true,
          message: data["message"]?.toString() ?? "Equipment released.",
          releasedCount:
              int.tryParse(data["released_count"]?.toString() ?? "") ??
                  equipmentIds.length,
          requestedCount:
              int.tryParse(data["requested_count"]?.toString() ?? "") ??
                  equipmentIds.length,
          releasedAt: data["released_at"]?.toString().trim(),
          releasedByName: data["released_by_name"]?.toString().trim(),
          releasedUnits: units,
        );
      }
      return (
        success: false,
        message: ApiErrors.failureMessage(
          data,
          statusCode: response.statusCode,
          fallback: "Could not complete release.",
        ),
        releasedCount: 0,
        requestedCount: 0,
        releasedAt: null,
        releasedByName: null,
        releasedUnits: const <AdminReleasedUnit>[],
      );
    } on DioException catch (e) {
      return (
        success: false,
        message: e.response == null
            ? ApiErrors.noConnection
            : ApiErrors.failureMessage(
                e.response?.data,
                statusCode: e.response?.statusCode,
                fallback: "Could not complete release.",
              ),
        releasedCount: 0,
        requestedCount: 0,
        releasedAt: null,
        releasedByName: null,
        releasedUnits: const <AdminReleasedUnit>[],
      );
    } catch (_) {
      return (
        success: false,
        message: ApiErrors.noConnection,
        releasedCount: 0,
        requestedCount: 0,
        releasedAt: null,
        releasedByName: null,
        releasedUnits: const <AdminReleasedUnit>[],
      );
    }
  }

  /// Verifies a scanned QR code belongs to this slip's released units for return.
  Future<({bool success, String? message, AdminReleasedUnit? unit})>
      verifyReturnQr({
    required String slipNo,
    required String qr,
  }) async {
    try {
      final response = await _dio.post(
        "$baseUrl/admin/borrowing/${Uri.encodeComponent(slipNo.trim())}/return/scan",
        data: {"qr": qr.trim()},
        options: await _authOptions(),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        final rawUnit = data["unit"] ?? data["equipment"];
        final unit = rawUnit is Map
            ? AdminReleasedUnit.fromJson(Map<String, dynamic>.from(rawUnit))
            : null;
        return (
          success: unit != null,
          message: unit == null ? "Unexpected unit data." : null,
          unit: unit,
        );
      }
      return (
        success: false,
        message: ApiErrors.failureMessage(
          data,
          statusCode: response.statusCode,
          fallback: "QR code does not belong to this borrowed slip.",
        ),
        unit: null,
      );
    } on DioException catch (e) {
      return (
        success: false,
        message: e.response == null
            ? ApiErrors.noConnection
            : ApiErrors.failureMessage(
                e.response?.data,
                statusCode: e.response?.statusCode,
                fallback: "Could not verify return QR.",
              ),
        unit: null,
      );
    } catch (_) {
      return (success: false, message: ApiErrors.noConnection, unit: null);
    }
  }

  /// Submits final bulk return or partial/individual return statuses per unit.
  Future<
      ({
        bool success,
        String message,
        bool partialReturn,
        int remainingCount,
        int goodCount,
        int damagedCount,
        int missingCount,
        int lateDays,
        double lateFee,
        double damageFee,
        double missingFee,
        double totalFee,
        String? feeStatus,
      })> completeBulkReturn({
    required String slipNo,
    required List<AdminReleasedUnit> items,
    bool partialReturn = false,
  }) async {
    try {
      final payload = items
          .map(
            (u) => {
              "equipment_id": u.equipmentId,
              "status": u.returnStatus ?? "missing",
              if ((u.returnRemarks ?? "").trim().isNotEmpty)
                "remarks": u.returnRemarks!.trim(),
            },
          )
          .toList();
      final response = await _dio.post(
        "$baseUrl/admin/borrowing/${Uri.encodeComponent(slipNo.trim())}/return/complete",
        data: {
          "items": payload,
          if (partialReturn) "partial_return": true,
        },
        options: await _authOptions(receiveTimeout: const Duration(seconds: 45)),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        int n(dynamic v) => int.tryParse(v?.toString() ?? "") ?? 0;
        double d(dynamic v) => double.tryParse(v?.toString() ?? "") ?? 0.0;
        final fs = data["fee_status"]?.toString().trim();
        return (
          success: true,
          message: data["message"]?.toString() ?? "Bulk return completed.",
          partialReturn: data["partial_return"] == true,
          remainingCount: n(data["remaining_count"]),
          goodCount: n(data["good_count"]),
          damagedCount: n(data["damaged_count"]),
          missingCount: n(data["missing_count"]),
          lateDays: n(data["late_days"]),
          lateFee: d(data["late_fee"]),
          damageFee: d(data["damage_fee"]),
          missingFee: d(data["missing_fee"]),
          totalFee: d(data["total_fee"]),
          feeStatus: (fs == null || fs.isEmpty) ? null : fs,
        );
      }
      return (
        success: false,
        message: ApiErrors.failureMessage(
          data,
          statusCode: response.statusCode,
          fallback: "Could not complete return.",
        ),
        partialReturn: false,
        remainingCount: 0,
        goodCount: 0,
        damagedCount: 0,
        missingCount: 0,
        lateDays: 0,
        lateFee: 0.0,
        damageFee: 0.0,
        missingFee: 0.0,
        totalFee: 0.0,
        feeStatus: null,
      );
    } on DioException catch (e) {
      return (
        success: false,
        message: e.response == null
            ? ApiErrors.noConnection
            : ApiErrors.failureMessage(
                e.response?.data,
                statusCode: e.response?.statusCode,
                fallback: "Could not complete return.",
              ),
        partialReturn: false,
        remainingCount: 0,
        goodCount: 0,
        damagedCount: 0,
        missingCount: 0,
        lateDays: 0,
        lateFee: 0.0,
        damageFee: 0.0,
        missingFee: 0.0,
        totalFee: 0.0,
        feeStatus: null,
      );
    } catch (_) {
      return (
        success: false,
        message: ApiErrors.noConnection,
        partialReturn: false,
        remainingCount: 0,
        goodCount: 0,
        damagedCount: 0,
        missingCount: 0,
        lateDays: 0,
        lateFee: 0.0,
        damageFee: 0.0,
        missingFee: 0.0,
        totalFee: 0.0,
        feeStatus: null,
      );
    }
  }
}
