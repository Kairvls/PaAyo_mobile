import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../services/role_session.dart';

/// Requires a stored Sanctum token (and optionally maintenance/admin role)
/// before showing [child]. Otherwise redirects to login.
class AuthGate extends StatefulWidget {
  final Widget child;
  final bool requireMaintenanceRole;

  const AuthGate({
    super.key,
    required this.child,
    this.requireMaintenanceRole = true,
  });

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  static const _storage = FlutterSecureStorage();
  late Future<bool> _allowed;
  bool _redirected = false;

  @override
  void initState() {
    super.initState();
    _allowed = _check();
  }

  Future<bool> _check() async {
    final token = await _storage.read(key: RoleSession.tokenKey);
    if (token == null || token.trim().isEmpty) return false;

    if (!widget.requireMaintenanceRole) return true;

    final roleRaw = await _storage.read(key: RoleSession.roleIdKey);
    final rolesRaw = await _storage.read(key: RoleSession.roleIdsKey);
    final active = int.tryParse(roleRaw ?? "");
    final all = (rolesRaw ?? "")
        .split(",")
        .map((e) => int.tryParse(e.trim()))
        .whereType<int>()
        .toSet();
    if (active != null) all.add(active);

    return all.contains(RoleSession.adminRoleId) ||
        all.contains(RoleSession.maintenanceRoleId);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: _allowed,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (snap.data != true) {
          if (!_redirected) {
            _redirected = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              Navigator.of(context).pushNamedAndRemoveUntil(
                "/login",
                (route) => route.settings.name == "/home" || route.isFirst,
              );
            });
          }
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        return widget.child;
      },
    );
  }
}
