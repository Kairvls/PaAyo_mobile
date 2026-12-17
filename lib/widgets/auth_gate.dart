import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../services/role_session.dart';

enum _AuthGateDecision { allowed, unauthenticated, forbidden }

/// Requires a stored Sanctum token (and optionally maintenance/admin role)
/// before showing [child]. Otherwise redirects to login or shows an access
/// restricted screen for role-gated routes.
class AuthGate extends StatefulWidget {
  final Widget child;
  final bool requireMaintenanceRole;
  final bool requireAdminRole;

  /// Optional test seam for role/token resolution.
  final Future<({String? token, Set<int> roleIds})> Function()? sessionReader;

  const AuthGate({
    super.key,
    required this.child,
    this.requireMaintenanceRole = true,
    this.requireAdminRole = false,
    this.sessionReader,
  });

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> {
  static const _storage = FlutterSecureStorage();
  late Future<_AuthGateDecision> _decision;
  bool _redirected = false;

  @override
  void initState() {
    super.initState();
    _decision = _check();
  }

  Future<({String? token, Set<int> roleIds})> _readSession() async {
    if (widget.sessionReader != null) {
      return await widget.sessionReader!();
    }
    final token = await _storage.read(key: RoleSession.tokenKey);
    final roleRaw = await _storage.read(key: RoleSession.roleIdKey);
    final rolesRaw = await _storage.read(key: RoleSession.roleIdsKey);
    final active = int.tryParse(roleRaw ?? "");
    final all = (rolesRaw ?? "")
        .split(",")
        .map((e) => int.tryParse(e.trim()))
        .whereType<int>()
        .toSet();
    if (active != null) all.add(active);
    return (token: token, roleIds: all);
  }

  Future<_AuthGateDecision> _check() async {
    final session = await _readSession();
    final token = session.token;
    if (token == null || token.trim().isEmpty) {
      return _AuthGateDecision.unauthenticated;
    }

    final all = session.roleIds;
    if (widget.requireAdminRole) {
      return all.contains(RoleSession.adminRoleId)
          ? _AuthGateDecision.allowed
          : _AuthGateDecision.forbidden;
    }

    if (!widget.requireMaintenanceRole) return _AuthGateDecision.allowed;

    return (all.contains(RoleSession.adminRoleId) ||
            all.contains(RoleSession.maintenanceRoleId))
        ? _AuthGateDecision.allowed
        : _AuthGateDecision.unauthenticated;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<_AuthGateDecision>(
      future: _decision,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final decision = snap.data ?? _AuthGateDecision.unauthenticated;
        if (decision == _AuthGateDecision.forbidden) {
          return Scaffold(
            backgroundColor: Colors.white,
            appBar: AppBar(
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF0F172A),
              elevation: 0,
              title: const Text(
                "Access Restricted",
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
              ),
            ),
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF2F2),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: const Icon(
                        Icons.lock_outline_rounded,
                        color: Color(0xFFDC2626),
                        size: 28,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      "System Administrator access required",
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      "Your account does not have permission to open Borrowing Release & Return.",
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 13.5,
                        color: Color(0xFF64748B),
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: () {
                        if (Navigator.canPop(context)) {
                          Navigator.pop(context);
                        } else {
                          Navigator.pushReplacementNamed(
                            context,
                            RoleSession.dashboardRoute,
                          );
                        }
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFF0025CC),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: const Text("Go back"),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        if (decision != _AuthGateDecision.allowed) {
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
