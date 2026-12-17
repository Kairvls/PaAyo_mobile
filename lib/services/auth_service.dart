import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../core/constants/api.dart';

class AuthService {
  static const String baseUrl = Api.baseUrl;

  final Dio dio = Dio(
    BaseOptions(
      headers: {"Accept": "application/json"},
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
      validateStatus: (status) => status != null && status < 500,
    ),
  );

  final FlutterSecureStorage _storage = const FlutterSecureStorage();

  Future<Response> login(String accessToken) async {
    return await dio.post(
      "$baseUrl/maintenance/login",
      data: {
        "access_token": accessToken,
      },
    );
  }

  /// Best-effort server logout so Sanctum token is revoked and the sign-out
  /// event is written to the audit log. Never throws if offline.
  Future<void> logout() async {
    try {
      final token = await _storage.read(key: "token");
      if (token == null || token.trim().isEmpty) return;
      await dio.post(
        "$baseUrl/maintenance/logout",
        options: Options(
          headers: {"Authorization": "Bearer ${token.trim()}"},
          sendTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
          validateStatus: (status) => status != null && status < 600,
        ),
      );
    } catch (_) {
      // Local session cleanup proceeds even when offline.
    }
  }
}
