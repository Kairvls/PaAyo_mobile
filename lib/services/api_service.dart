import 'package:dio/dio.dart';
import 'dart:io';
import 'package:path/path.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../core/constants/api.dart';
import '../utils/api_errors.dart';

class ApiService {
  static const String baseUrl = Api.baseUrl;

  final Dio dio = Dio(
    BaseOptions(
      headers: {
        "Accept": "application/json",
      },
      connectTimeout: const Duration(seconds: 30),
      receiveTimeout: const Duration(seconds: 30),
    ),
  );

  final FlutterSecureStorage storage = const FlutterSecureStorage();

  Future<void> loadToken() async {
    final token = await storage.read(
      key: "token",
    );

    if (token != null) {
      dio.options.headers["Authorization"] = "Bearer $token";
    }
  }

  /// Short-lived token from [verifyReporterPin]; sent as `X-Reporter-Token`.
  /// Static so Report ↔ Borrow handoff keeps the same session across screens
  /// (each screen constructs its own [ApiService] instance).
  static String? _reporterToken;
  static DateTime? _reporterTokenExpiresAt;

  bool get hasReporterToken => _reporterToken != null;

  /// True once the server-issued verification lifetime (`expires_in`) is up.
  bool get reporterTokenExpired {
    final expires = _reporterTokenExpiresAt;
    return _reporterToken != null &&
        expires != null &&
        DateTime.now().isAfter(expires);
  }

  Options _reporterOptions({Options? base}) {
    final options = base ?? Options();
    return options.copyWith(
      headers: {
        ...?options.headers,
        if (_reporterToken != null) "X-Reporter-Token": _reporterToken,
      },
    );
  }

  void clearReporterToken() {
    _reporterToken = null;
    _reporterTokenExpiresAt = null;
  }

  /// Phase 1 of reporting: employee ID + 6-digit PIN.
  /// Returns the server body (`success`, `reporter`, or `code` + `message`);
  /// never throws for 4xx responses.
  Future<Map<String, dynamic>> verifyReporterPin(
    String employeeId,
    String pin,
  ) async {
    try {
      final response = await dio.post(
        "$baseUrl/reporter/verify",
        data: {"employee_id": employeeId.trim(), "pin": pin.trim()},
        options: Options(validateStatus: (s) => s != null && s < 500),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};

      if (response.statusCode == 200 && data["success"] == true) {
        _reporterToken = data["token"]?.toString();
        final seconds = int.tryParse(data["expires_in"]?.toString() ?? "");
        // Small margin so we re-verify before the server rejects the token.
        _reporterTokenExpiresAt = seconds != null && seconds > 0
            ? DateTime.now().add(Duration(seconds: seconds - 30))
            : null;
        return data;
      }

      if (response.statusCode == 429 && data["message"] == null) {
        data["message"] = "Too many attempts. Please wait and try again.";
      }
      data["success"] = false;
      data["message"] ??= _firstValidationError(data) ??
          "Could not verify. Please try again.";
      return data;
    } on DioException catch (e) {
      final data = e.response?.data;
      return {
        "success": false,
        "message": ApiErrors.failureMessage(
          data,
          statusCode: e.response?.statusCode,
          fallback: e.response == null
              ? "Network error. Check your connection and try again."
              : "Server error (${e.response?.statusCode}). Please try again.",
        ),
      };
    } catch (_) {
      return {
        "success": false,
        "message": "Network error. Check your connection and try again.",
      };
    }
  }

  /// Ends the reporter verification on the server and locally.
  Future<void> logoutReporter() async {
    final token = _reporterToken;
    clearReporterToken();
    if (token == null) return;
    try {
      await dio.post(
        "$baseUrl/reporter/logout",
        options: Options(
          headers: {"X-Reporter-Token": token},
          validateStatus: (s) => s != null && s < 500,
        ),
      );
    } catch (_) {}
  }

  /// Emails a PIN reset link. The reply is the same whether or not the ID exists.
  Future<Map<String, dynamic>> forgotReporterPin(String employeeId) async {
    try {
      final response = await dio.post(
        "$baseUrl/reporter/forgot-pin",
        data: {"employee_id": employeeId.trim()},
        options: Options(validateStatus: (s) => s != null && s < 500),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      final ok = response.statusCode == 200 && data["success"] == true;
      data["success"] = ok;
      if (!ok) {
        data["message"] ??= response.statusCode == 429
            ? "Too many requests. Please wait a minute and try again."
            : _firstValidationError(data) ??
                "Could not send the link. Please try again.";
      }
      return data;
    } catch (_) {
      return {
        "success": false,
        "message": "Network error. Check your connection and try again.",
      };
    }
  }

  String? _firstValidationError(Map<String, dynamic> data) =>
      ApiErrors.firstValidationError(data);

  Future<List<dynamic>> getRooms() async {
    try {
      final response = await dio.get(
        "$baseUrl/rooms",
      );

      if (response.statusCode == 200 && response.data is List) {
        return response.data as List<dynamic>;
      }
    } catch (_) {}
    return [];
  }

  Future<List<dynamic>> getEquipment(int roomId) async {
    try {
      final response = await dio.get(
        "$baseUrl/equipment/$roomId",
      );

      if (response.statusCode == 200) {
        return response.data;
      }
    } catch (e) {
      print(e);
    }

    return [];
  }

  /// Resolves a scanned equipment QR for the reporter flow.
  /// Returns `{success: true, equipment: {...}}` or
  /// `{success: false, message: "..."}`; never throws for 4xx responses.
  Future<Map<String, dynamic>> getReportEquipmentByQr(String qr) async {
    try {
      final response = await dio.get(
        "$baseUrl/report-equipment/qr/${Uri.encodeComponent(qr.trim())}",
        // Reporter token proves "mine" vs "held by someone else".
        options: _reporterOptions(
          base: Options(validateStatus: (s) => s != null && s < 500),
        ),
      );
      final data = response.data;
      if (data is Map) return Map<String, dynamic>.from(data);
      return {"success": false, "message": "Unexpected server response."};
    } catch (_) {
      return {
        "success": false,
        "message": "Couldn't reach the server. Check your connection.",
      };
    }
  }

  /// Equipment held by this reporter (property assignment), matching the web
  /// reporter form: units + computer-set membership, can_report flags, and a
  /// preferred default room.
  Future<
      ({
        List<Map<String, dynamic>> equipment,
        int? defaultRoomId,
        String? defaultRoomName,
        bool pinRequired,
      })> getAssignedEquipment(
    String employeeId,
  ) async {
    const empty = (
      equipment: <Map<String, dynamic>>[],
      defaultRoomId: null,
      defaultRoomName: null,
      pinRequired: false,
    );

    try {
      final response = await dio.get(
        "$baseUrl/reporter/${Uri.encodeComponent(employeeId.trim())}/assigned-equipment",
        options: _reporterOptions(
          base: Options(validateStatus: (s) => s != null && s < 500),
        ),
      );
      final data = response.data;
      if (data is Map && data["pin_required"] == true) {
        return (
          equipment: <Map<String, dynamic>>[],
          defaultRoomId: null,
          defaultRoomName: null,
          pinRequired: true,
        );
      }
      if (response.statusCode != 200) return empty;

      // New shape: { equipment, default_room_id, default_room_name }
      if (data is Map) {
        final raw = data["equipment"];
        final items = raw is List
            ? raw
                .whereType<Map>()
                .map((item) => Map<String, dynamic>.from(item))
                .toList()
            : <Map<String, dynamic>>[];
        return (
          equipment: items,
          defaultRoomId: int.tryParse(data["default_room_id"]?.toString() ?? ""),
          defaultRoomName: () {
            final name = data["default_room_name"]?.toString().trim();
            return (name == null || name.isEmpty) ? null : name;
          }(),
          pinRequired: false,
        );
      }

      // Legacy flat list
      if (data is List) {
        return (
          equipment: data
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .toList(),
          defaultRoomId: null,
          defaultRoomName: null,
          pinRequired: false,
        );
      }
    } catch (_) {}

    return empty;
  }

  Future<List<dynamic>> getSuggestedIssues(
    int equipmentId,
  ) async {
    try {
      final response = await dio.get(
        "$baseUrl/suggested-issues/$equipmentId",
      );

      if (response.statusCode == 200) {
        return response.data;
      }
    } catch (e) {
      print(e);
    }

    return [];
  }

  /// Quick checks for the picked issue on this equipment; empty when there are none.
  Future<List<Map<String, dynamic>>> getIssueChecks(
    int equipmentId,
    String issue,
  ) async {
    try {
      final response = await dio.get(
        "$baseUrl/issue-checks/$equipmentId",
        queryParameters: {"issue": issue},
        options: Options(validateStatus: (s) => s != null && s < 500),
      );
      final data = response.data;
      final checks = data is Map ? data["checks"] : null;
      if (response.statusCode == 200 && checks is List) {
        return checks
            .whereType<Map>()
            .map((item) => Map<String, dynamic>.from(item))
            .toList();
      }
    } catch (_) {}

    return [];
  }

  /// Logs that a quick check fixed the problem, so no report was needed.
  Future<void> reportSelfFixed({
    required int equipmentId,
    required int checkId,
  }) async {
    try {
      await dio.post(
        "$baseUrl/report-checks/self-fixed",
        data: {"equipment_id": equipmentId, "check_id": checkId},
        options: _reporterOptions(
          base: Options(validateStatus: (s) => s != null && s < 500),
        ),
      );
    } catch (_) {}
  }

  Future<List<dynamic>> getGlobalSuggestedIssues() async {
    try {
      final response = await dio.get(
        "$baseUrl/global-suggested-issues",
      );

      if (response.statusCode == 200) {
        return response.data;
      }
    } catch (e) {
      print(e);
    }

    return [];
  }

  /// Multipart submit matching web one-to-many reporting.
  Future<Response> submitReport({
    required String employeeId,
    required int roomId,
    List<int> equipmentIds = const [],
    List<String> equipmentIssues = const [],
    List<String> equipmentDetails = const [],
    List<String> equipmentChecks = const [],
    List<String> manualEquipmentNames = const [],
    List<String> manualEquipmentIssues = const [],
    List<String> manualEquipmentDetails = const [],
    List<int?> manualEquipmentRooms = const [],
    String? description,
    Map<int, File> equipmentPhotos = const {},
    List<File?> manualEquipmentPhotos = const [],
    String? submissionId,
  }) async {
    final formData = FormData();

    if (submissionId != null) {
      formData.fields.add(MapEntry("submission_id", submissionId));
    }
    formData.fields.add(MapEntry("employee_id", employeeId));
    formData.fields.add(MapEntry("room_id", roomId.toString()));
    if (description != null && description.trim().isNotEmpty) {
      formData.fields.add(MapEntry("description", description.trim()));
    }

    for (final id in equipmentIds) {
      formData.fields.add(MapEntry("equipment_ids[]", id.toString()));
    }

    for (final issue in equipmentIssues) {
      formData.fields.add(MapEntry("equipment_issues[]", issue));
    }

    for (final name in manualEquipmentNames) {
      formData.fields.add(MapEntry("manual_equipment_names[]", name));
    }

    for (final issue in manualEquipmentIssues) {
      formData.fields.add(MapEntry("manual_equipment_issues[]", issue));
    }

    for (final details in equipmentDetails) {
      formData.fields.add(MapEntry("equipment_details[]", details));
    }

    // Quick-check answers as JSON, parallel to equipment_ids ("" when none).
    for (final checks in equipmentChecks) {
      formData.fields.add(MapEntry("equipment_checks[]", checks));
    }

    for (final details in manualEquipmentDetails) {
      formData.fields.add(MapEntry("manual_equipment_details[]", details));
    }

    for (final room in manualEquipmentRooms) {
      formData.fields.add(
        MapEntry("manual_equipment_rooms[]", room?.toString() ?? ""),
      );
    }

    // One optional photo per item: listed items keyed by equipment id,
    // manual items keyed by their position in manual_equipment_names.
    for (final entry in equipmentPhotos.entries) {
      formData.files.add(
        MapEntry(
          "equipment_photos[${entry.key}]",
          await MultipartFile.fromFile(
            entry.value.path,
            filename: basename(entry.value.path),
          ),
        ),
      );
    }

    for (var i = 0; i < manualEquipmentPhotos.length; i++) {
      final file = manualEquipmentPhotos[i];
      if (file == null) continue;
      formData.files.add(
        MapEntry(
          "manual_equipment_photos[$i]",
          await MultipartFile.fromFile(
            file.path,
            filename: basename(file.path),
          ),
        ),
      );
    }

    final response = await dio.post(
      "$baseUrl/submit-report",
      data: formData,
      options: _reporterOptions(
        base: Options(
          sendTimeout: const Duration(seconds: 45),
          receiveTimeout: const Duration(seconds: 45),
          receiveDataWhenStatusError: true,
          validateStatus: (s) => s != null && s < 600,
        ),
      ),
    );

    // Normalize Laravel 422 `errors` into a top-level message for the UI.
    if (response.statusCode != null &&
        response.statusCode! >= 400 &&
        response.data is Map) {
      final data = Map<String, dynamic>.from(response.data as Map);
      data["message"] = ApiErrors.failureMessage(
        data,
        statusCode: response.statusCode,
        fallback: "Failed to submit report.",
      );
      response.data = data;
    }

    return response;
  }

  /// Resolve a scanned equipment QR for the teacher-borrow catalog.
  Future<Map<String, dynamic>> getBorrowEquipmentByQr(String qr) async {
    try {
      final response = await dio.get(
        "$baseUrl/reporter/borrow/qr/${Uri.encodeComponent(qr.trim())}",
        options: _reporterOptions(
          base: Options(validateStatus: (s) => s != null && s < 500),
        ),
      );
      final data = response.data;
      if (data is Map) return Map<String, dynamic>.from(data);
      return {"success": false, "message": "Unexpected server response."};
    } catch (_) {
      return {
        "success": false,
        "message": "Couldn't reach the server. Check your connection.",
      };
    }
  }

  /// Landing borrow catalog + identity + caution (requires reporter PIN token).
  Future<Map<String, dynamic>> borrowBootstrap() async {
    try {
      final response = await dio.get(
        "$baseUrl/reporter/borrow/bootstrap",
        options: _reporterOptions(
          base: Options(validateStatus: (s) => s != null && s < 600),
        ),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        return data;
      }
      data["success"] = false;
      data["message"] = ApiErrors.failureMessage(
        data,
        statusCode: response.statusCode,
        fallback: "Could not load borrowable equipment.",
      );
      return data;
    } on DioException catch (e) {
      final data = e.response?.data;
      return {
        "success": false,
        "pin_required": data is Map ? data["pin_required"] == true : false,
        "message": ApiErrors.failureMessage(
          data,
          statusCode: e.response?.statusCode,
          fallback: "Could not load borrowable equipment.",
        ),
      };
    } catch (_) {
      return {
        "success": false,
        "message": "Network error. Check your connection and try again.",
      };
    }
  }

  Future<Map<String, dynamic>> borrowStatus() async {
    try {
      final response = await dio.get(
        "$baseUrl/reporter/borrow/status",
        options: _reporterOptions(
          base: Options(validateStatus: (s) => s != null && s < 500),
        ),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        return data;
      }
      data["success"] = false;
      data["message"] ??= "Could not load borrow status.";
      return data;
    } on DioException catch (e) {
      final data = e.response?.data;
      return {
        "success": false,
        "pin_required": data is Map ? data["pin_required"] == true : false,
        "message": data is Map
            ? (data["message"]?.toString() ?? "Could not load status.")
            : "Network error. Check your connection and try again.",
      };
    } catch (_) {
      return {
        "success": false,
        "message": "Network error. Check your connection and try again.",
      };
    }
  }

  Future<Map<String, dynamic>> submitBorrow({
    required String borrowDateIso,
    required String returnDateIso,
    String? borrowTime,
    String? returnTime,
    required String location,
    required String purpose,
    required List<Map<String, dynamic>> items,
    String? eventName,
    String? eventType,
    String? submissionId,
  }) async {
    try {
      final response = await dio.post(
        "$baseUrl/reporter/borrow",
        data: {
          "submission_id": ?submissionId,
          "borrowing_date": borrowDateIso,
          "borrowing_expected_return_date": returnDateIso,
          if (borrowTime != null && borrowTime.trim().isNotEmpty)
            "borrowing_time": borrowTime.trim(),
          if (returnTime != null && returnTime.trim().isNotEmpty)
            "borrowing_expected_return_time": returnTime.trim(),
          "borrowing_event_location": location.trim(),
          "borrowing_purpose": purpose.trim(),
          if (eventName != null && eventName.trim().isNotEmpty)
            "borrowing_event_name": eventName.trim(),
          if (eventType != null && eventType.trim().isNotEmpty)
            "borrowing_event_type": eventType.trim(),
          "items": items,
        },
        options: _reporterOptions(
          base: Options(
            sendTimeout: const Duration(seconds: 45),
            receiveTimeout: const Duration(seconds: 45),
            validateStatus: (s) => s != null && s < 500,
          ),
        ),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        clearReporterToken();
        return data;
      }
      data["success"] = false;
      data["message"] = ApiErrors.failureMessage(
        data,
        statusCode: response.statusCode,
        fallback: "Could not submit borrow request.",
      );
      return data;
    } on DioException catch (e) {
      final data = e.response?.data;
      if (e.response == null) {
        return {
          "success": false,
          "network_error": true,
          "message": ApiErrors.noConnection,
        };
      }
      return {
        "success": false,
        "pin_required": data is Map ? data["pin_required"] == true : false,
        "message": ApiErrors.failureMessage(
          data,
          statusCode: e.response?.statusCode,
          fallback: "Could not submit borrow request.",
        ),
      };
    } catch (_) {
      return {
        "success": false,
        "network_error": true,
        "message": ApiErrors.noConnection,
      };
    }
  }

  /// Updates a Pending borrow slip before System Admin approval.
  Future<Map<String, dynamic>> updatePendingBorrow({
    required String slipNo,
    required String borrowDateIso,
    required String returnDateIso,
    String? borrowTime,
    String? returnTime,
    required String location,
    required String purpose,
    required List<Map<String, dynamic>> items,
  }) async {
    try {
      final response = await dio.put(
        "$baseUrl/reporter/borrow/${Uri.encodeComponent(slipNo.trim())}",
        data: {
          "borrowing_date": borrowDateIso,
          "borrowing_expected_return_date": returnDateIso,
          if (borrowTime != null && borrowTime.trim().isNotEmpty)
            "borrowing_time": borrowTime.trim(),
          if (returnTime != null && returnTime.trim().isNotEmpty)
            "borrowing_expected_return_time": returnTime.trim(),
          "borrowing_event_location": location.trim(),
          "borrowing_purpose": purpose.trim(),
          "items": items,
        },
        options: _reporterOptions(
          base: Options(
            sendTimeout: const Duration(seconds: 45),
            receiveTimeout: const Duration(seconds: 45),
            validateStatus: (s) => s != null && s < 500,
          ),
        ),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        return data;
      }
      data["success"] = false;
      data["status_code"] = response.statusCode;
      data["message"] = ApiErrors.failureMessage(
        data,
        statusCode: response.statusCode,
        fallback: "Could not update borrow request.",
      );
      return data;
    } on DioException catch (e) {
      final data = e.response?.data;
      if (e.response == null) {
        return {
          "success": false,
          "network_error": true,
          "message": ApiErrors.noConnection,
        };
      }
      return {
        "success": false,
        "status_code": e.response?.statusCode,
        "pin_required": data is Map ? data["pin_required"] == true : false,
        "message": ApiErrors.failureMessage(
          data,
          statusCode: e.response?.statusCode,
          fallback: "Could not update borrow request.",
        ),
      };
    } catch (_) {
      return {
        "success": false,
        "network_error": true,
        "message": ApiErrors.noConnection,
      };
    }
  }

  /// Cancels a Pending borrow slip before System Admin approval.
  Future<Map<String, dynamic>> cancelPendingBorrow(String slipNo) async {
    try {
      final response = await dio.post(
        "$baseUrl/reporter/borrow/${Uri.encodeComponent(slipNo.trim())}/cancel",
        options: _reporterOptions(
          base: Options(
            sendTimeout: const Duration(seconds: 30),
            receiveTimeout: const Duration(seconds: 30),
            validateStatus: (s) => s != null && s < 500,
          ),
        ),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        return data;
      }
      data["success"] = false;
      data["status_code"] = response.statusCode;
      data["message"] = ApiErrors.failureMessage(
        data,
        statusCode: response.statusCode,
        fallback: "Could not cancel borrow request.",
      );
      return data;
    } on DioException catch (e) {
      final data = e.response?.data;
      if (e.response == null) {
        return {
          "success": false,
          "network_error": true,
          "message": ApiErrors.noConnection,
        };
      }
      return {
        "success": false,
        "status_code": e.response?.statusCode,
        "pin_required": data is Map ? data["pin_required"] == true : false,
        "message": ApiErrors.failureMessage(
          data,
          statusCode: e.response?.statusCode,
          fallback: "Could not cancel borrow request.",
        ),
      };
    } catch (_) {
      return {
        "success": false,
        "network_error": true,
        "message": ApiErrors.noConnection,
      };
    }
  }

  /// Submits an urgent borrow override request for a blocked borrower.
  Future<Map<String, dynamic>> submitUrgentBorrowRequest(
    String urgentPurpose,
  ) async {
    try {
      final response = await dio.post(
        "$baseUrl/reporter/borrow/urgent-request",
        data: {"urgent_purpose": urgentPurpose.trim()},
        options: _reporterOptions(
          base: Options(validateStatus: (s) => s != null && s < 500),
        ),
      );
      final data = response.data is Map
          ? Map<String, dynamic>.from(response.data)
          : <String, dynamic>{};
      if (response.statusCode == 200 && data["success"] == true) {
        return data;
      }
      data["success"] = false;
      data["message"] = ApiErrors.failureMessage(
        data,
        statusCode: response.statusCode,
        fallback: "Could not submit your urgent borrow request.",
      );
      return data;
    } on DioException catch (e) {
      final data = e.response?.data;
      return {
        "success": false,
        "pin_required": data is Map ? data["pin_required"] == true : false,
        "message": ApiErrors.failureMessage(
          data,
          statusCode: e.response?.statusCode,
          fallback: "Could not submit your urgent borrow request.",
        ),
      };
    } catch (_) {
      return {
        "success": false,
        "message": "Network error. Check your connection and try again.",
      };
    }
  }
}
