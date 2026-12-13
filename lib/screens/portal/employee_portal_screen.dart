import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/api_service.dart';
import '../../utils/input_limits.dart';
import '../borrow/borrow_screen.dart';
import '../home/home_screen.dart';
import '../report/report_screen.dart';

/// Unified public employee portal:
/// Single Employee ID + 6-digit PIN gate → Choice Hub (Report or Borrow).
class EmployeePortalScreen extends StatefulWidget {
  const EmployeePortalScreen({super.key});

  @override
  State<EmployeePortalScreen> createState() => _EmployeePortalScreenState();
}

enum _PortalGateTone { error, warn, info }

class _UpperCaseTextFormatter extends TextInputFormatter {
  const _UpperCaseTextFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final upper = newValue.text.toUpperCase();
    if (upper == newValue.text) return newValue;
    return newValue.copyWith(text: upper);
  }
}

class _EmployeePortalScreenState extends State<EmployeePortalScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _ink = Color(0xFF1A1A2E);
  static const _muted = Color(0xFF6B7280);
  static const _soft = Color(0xFFF3F4F6);
  static const _blue = Color(0xFF0025CC);
  static const _blueSoft = Color(0xFFF3F6FF);
  static const _amber = Color(0xFFFFF200);
  static const _border = Color(0xFFE5E7EB);
  static const _borderSoft = Color(0xFFECEFF4);
  static const _placeholder = Color(0xFF9CA3AF);
  static const _page = Color(0xFFFFFFFF);
  static const _radius = 16.0;
  static const _radiusSm = 12.0;

  static const _reverifyMessage =
      "Your verification expired. Enter your employee ID and PIN again.";
  static const _rememberIdEnabledPref = "portal_remember_employee_id";
  static const _savedEmployeeIdPref = "portal_saved_employee_id";

  static final _employeeIdFormatters = <TextInputFormatter>[
    FilteringTextInputFormatter.deny(RegExp(r'\s')),
    LengthLimitingTextInputFormatter(InputLimits.employeeId),
    const _UpperCaseTextFormatter(),
  ];

  final ApiService _api = ApiService();
  final TextEditingController _employeeIdCtrl = TextEditingController();
  final TextEditingController _pinCtrl = TextEditingController();
  final TextEditingController _forgotIdCtrl = TextEditingController();
  final FocusNode _pinFocus = FocusNode();

  late final AnimationController _pinShake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );

  bool _verified = false;
  String _verifiedEmployeeId = "";
  String _verifiedName = "";

  bool _showPin = false;
  bool _rememberEmployeeId = false;
  bool _showForgotPin = false;
  bool _isVerifyingPin = false;
  bool _isSendingForgot = false;
  bool _openingModule = false;

  String? _gateMessage;
  _PortalGateTone _gateMessageTone = _PortalGateTone.error;
  String? _forgotMessage;
  _PortalGateTone _forgotMessageTone = _PortalGateTone.info;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pinFocus.addListener(() {
      if (mounted) setState(() {});
    });
    unawaited(_loadRememberedEmployeeId());
  }

  Future<void> _loadRememberedEmployeeId() async {
    final prefs = await SharedPreferences.getInstance();
    final remember = prefs.getBool(_rememberIdEnabledPref) ?? false;
    final savedId = (prefs.getString(_savedEmployeeIdPref) ?? "").trim();
    if (!mounted) return;
    setState(() {
      _rememberEmployeeId = remember;
      if (remember && savedId.isNotEmpty && _employeeIdCtrl.text.trim().isEmpty) {
        _employeeIdCtrl.text = savedId;
      }
    });
    if (remember && savedId.isNotEmpty && !_verified && !_showForgotPin) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_verified && !_showForgotPin) {
          _pinFocus.requestFocus();
        }
      });
    }
  }

  Future<void> _persistRememberedEmployeeId(String verifiedId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_rememberIdEnabledPref, _rememberEmployeeId);
    if (_rememberEmployeeId && verifiedId.trim().isNotEmpty) {
      await prefs.setString(_savedEmployeeIdPref, verifiedId.trim().toUpperCase());
    } else {
      await prefs.remove(_savedEmployeeIdPref);
    }
  }

  Future<void> _toggleRememberEmployeeId(bool value) async {
    setState(() => _rememberEmployeeId = value);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_rememberIdEnabledPref, value);
    if (!value) {
      await prefs.remove(_savedEmployeeIdPref);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (_verified && (!_api.hasReporterToken || _api.reporterTokenExpired)) {
      _returnToPinGate(message: _reverifyMessage);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_verified && _api.hasReporterToken) {
      unawaited(_api.logoutReporter());
    }
    _employeeIdCtrl.dispose();
    _pinCtrl.dispose();
    _forgotIdCtrl.dispose();
    _pinFocus.dispose();
    _pinShake.dispose();
    super.dispose();
  }

  void _setGateMessage(
    String? message, [
    _PortalGateTone tone = _PortalGateTone.error,
  ]) {
    setState(() {
      _gateMessage = message;
      _gateMessageTone = tone;
    });
  }

  void _returnToPinGate({
    String? message,
    _PortalGateTone tone = _PortalGateTone.error,
  }) {
    _api.clearReporterToken();
    _pinCtrl.clear();
    if (!mounted) return;
    setState(() {
      _verified = false;
      _showForgotPin = false;
      _showPin = false;
      _gateMessage = message;
      _gateMessageTone = tone;
    });
  }

  void _signOutToPinGate() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_verified || _api.hasReporterToken) {
      unawaited(_api.logoutReporter());
    }
    _pinCtrl.clear();
    if (!_rememberEmployeeId) {
      _employeeIdCtrl.clear();
    }
    if (!mounted) return;
    setState(() {
      _verified = false;
      _verifiedEmployeeId = "";
      _verifiedName = "";
      _showForgotPin = false;
      _showPin = false;
      _gateMessage = null;
    });
    if (_rememberEmployeeId && _employeeIdCtrl.text.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_verified && !_showForgotPin) {
          _pinFocus.requestFocus();
        }
      });
    }
  }

  void _signOutToLanding() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_verified || _api.hasReporterToken) {
      unawaited(_api.logoutReporter());
    }
    _verified = false;
    goToLanding(context, page: HomeScreen.portalPage);
  }

  Future<void> _submitPin() async {
    if (_isVerifyingPin) return;
    final id = _employeeIdCtrl.text.trim();
    final pin = _pinCtrl.text.trim();
    if (id.isEmpty) {
      _setGateMessage("Enter your employee ID.");
      return;
    }
    if (!RegExp(r'^\d{6}$').hasMatch(pin)) {
      _setGateMessage("Enter your 6-digit PIN.");
      _pinShake.forward(from: 0);
      _pinFocus.requestFocus();
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _isVerifyingPin = true;
      _gateMessage = null;
    });

    final result = await _api.verifyReporterPin(id, pin);
    if (!mounted) return;

    final reporter = result["reporter"];
    if (result["success"] == true && reporter is Map) {
      final verifiedId =
          (reporter["reporter_employee_id"]?.toString() ?? id).trim();
      final verifiedName =
          (reporter["reporter_full_name"]?.toString() ?? "").trim();
      _employeeIdCtrl.text = verifiedId;
      _pinCtrl.clear();
      unawaited(_persistRememberedEmployeeId(verifiedId));
      setState(() {
        _isVerifyingPin = false;
        _showPin = false;
        _showForgotPin = false;
        _gateMessage = null;
        _verifiedEmployeeId = verifiedId;
        _verifiedName = verifiedName;
        _verified = true;
      });
      return;
    }

    _pinCtrl.clear();
    setState(() {
      _isVerifyingPin = false;
      _gateMessage = result["message"]?.toString() ??
          "Could not verify. Please try again.";
      _gateMessageTone = result["code"] == "pending"
          ? _PortalGateTone.warn
          : _PortalGateTone.error;
    });
    if (result["code"] == "incorrect" || result["code"] == "locked") {
      HapticFeedback.mediumImpact();
      _pinShake.forward(from: 0);
    }
    _pinFocus.requestFocus();
  }

  void _openForgotPin() {
    _forgotIdCtrl.text = _employeeIdCtrl.text.trim();
    setState(() {
      _showForgotPin = true;
      _forgotMessage = null;
      _gateMessage = null;
    });
  }

  void _backToVerify() {
    if (_employeeIdCtrl.text.trim().isEmpty) {
      _employeeIdCtrl.text = _forgotIdCtrl.text.trim();
    }
    setState(() => _showForgotPin = false);
  }

  Future<void> _sendForgotPin() async {
    if (_isSendingForgot) return;
    final employeeId = _forgotIdCtrl.text.trim();
    if (employeeId.isEmpty) {
      setState(() {
        _forgotMessage = "Enter your employee ID.";
        _forgotMessageTone = _PortalGateTone.error;
      });
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _isSendingForgot = true;
      _forgotMessage = null;
    });

    final result = await _api.forgotReporterPin(employeeId);
    if (!mounted) return;

    final ok = result["success"] == true;
    setState(() {
      _isSendingForgot = false;
      _forgotMessage = result["message"]?.toString() ??
          (ok
              ? "If this employee ID has an email on file, we sent a link to set a new PIN."
              : "Could not send the link. Please try again.");
      _forgotMessageTone = ok ? _PortalGateTone.info : _PortalGateTone.error;
    });
  }

  Future<void> _openModule(Widget screen) async {
    if (_openingModule) return;
    if (!_api.hasReporterToken || _api.reporterTokenExpired) {
      _returnToPinGate(message: _reverifyMessage);
      return;
    }
    _openingModule = true;
    final result = await Navigator.of(context).push<String?>(
      MaterialPageRoute(builder: (_) => screen),
    );
    _openingModule = false;
    if (!mounted) return;

    if (result != null && result.trim().isNotEmpty) {
      final isInfo = result.toLowerCase().contains("verify your pin to check");
      _returnToPinGate(
        message: result.trim(),
        tone: isInfo ? _PortalGateTone.info : _PortalGateTone.error,
      );
      return;
    }

    if (!_api.hasReporterToken || _api.reporterTokenExpired) {
      _returnToPinGate(message: _reverifyMessage);
    }
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.of(context).padding.top;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_verified) {
          _signOutToPinGate();
          return;
        }
        if (_showForgotPin) {
          _backToVerify();
          return;
        }
        _signOutToLanding();
      },
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.dark,
          statusBarBrightness: Brightness.light,
          systemNavigationBarColor: Colors.white,
          systemNavigationBarIconBrightness: Brightness.dark,
        ),
        child: Scaffold(
          backgroundColor: _page,
          body: AnimatedSwitcher(
            duration: const Duration(milliseconds: 240),
            child: _verified
                ? _buildChoiceHub(topInset)
                : _buildPinGate(topInset),
          ),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────
  // Phase 1: Single Employee ID + PIN Gate
  // ─────────────────────────────────────────────
  Widget _buildPinGate(double topInset) {
    return SingleChildScrollView(
      key: const ValueKey("portal-pin-gate"),
      padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: _amber,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [
                    BoxShadow(
                      color: _amber.withValues(alpha: 0.28),
                      blurRadius: 18,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: const Text(
                  "REPORT & BORROW",
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.2,
                    color: _ink,
                  ),
                ),
              ),
              const Spacer(),
              Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: const BorderSide(color: Color(0xFFE8ECF4)),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _signOutToLanding,
                  child: const SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: _muted,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            "Report or borrow",
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              height: 1.15,
              color: _ink,
            ),
          ),
          const SizedBox(height: 22),
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: _blue,
              borderRadius: BorderRadius.circular(14),
              boxShadow: [
                BoxShadow(
                  color: _blue.withValues(alpha: 0.22),
                  blurRadius: 18,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: const Icon(
              Icons.shield_outlined,
              color: Colors.white,
              size: 22,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            _showForgotPin ? "Forgot your PIN?" : "Verify it's you",
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              color: _ink,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _showForgotPin
                ? "We'll email you a link to set a new PIN."
                : "Sign in once with your Employee ID & PIN to report a problem or borrow equipment.",
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              color: _muted,
              height: 1.4,
            ),
          ),
          const SizedBox(height: 24),
          if (_showForgotPin) ..._forgotPinFields() else ..._verifyFields(),
        ],
      ),
    );
  }

  List<Widget> _verifyFields() => [
        _sectionTitle("Employee ID"),
        const SizedBox(height: 8),
        TextField(
          controller: _employeeIdCtrl,
          readOnly: _isVerifyingPin,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.next,
          autofillHints: const <String>[],
          inputFormatters: _employeeIdFormatters,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: _ink,
          ),
          decoration: _fieldDecoration(
            hintText: "EMPLOYEE ID",
            prefixIcon: const Icon(
              Icons.face_retouching_natural_rounded,
              color: _blue,
              size: 22,
            ),
          ),
          onChanged: (_) {
            if (_gateMessage != null) _setGateMessage(null);
          },
          onSubmitted: (_) {
            if (_pinCtrl.text.length == 6) {
              _submitPin();
            } else {
              _pinFocus.requestFocus();
            }
          },
        ),
        const SizedBox(height: 8),
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: _isVerifyingPin
              ? null
              : () => unawaited(_toggleRememberEmployeeId(!_rememberEmployeeId)),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: Checkbox(
                    value: _rememberEmployeeId,
                    onChanged: _isVerifyingPin
                        ? null
                        : (val) => unawaited(
                              _toggleRememberEmployeeId(val ?? false),
                            ),
                    activeColor: _blue,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    visualDensity: VisualDensity.compact,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(5),
                    ),
                    side: const BorderSide(color: _border, width: 1.4),
                  ),
                ),
                const SizedBox(width: 8),
                const Text(
                  "Remember Employee ID",
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _muted,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(child: _sectionTitle("PIN")),
            _gateLink("Forgot PIN?", _openForgotPin),
          ],
        ),
        const SizedBox(height: 4),
        _pinField(),
        if (_isVerifyingPin) ...[
          const SizedBox(height: 12),
          const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2, color: _blue),
              ),
              SizedBox(width: 10),
              Text(
                "Checking…",
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: _muted,
                ),
              ),
            ],
          ),
        ] else if (_gateMessage != null) ...[
          const SizedBox(height: 12),
          _gateMessageBox(_gateMessage!, _gateMessageTone),
        ],
      ];

  List<Widget> _forgotPinFields() => [
        _sectionTitle("Employee ID"),
        const SizedBox(height: 8),
        TextField(
          controller: _forgotIdCtrl,
          readOnly: _isSendingForgot,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.done,
          autofillHints: const <String>[],
          inputFormatters: _employeeIdFormatters,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: _ink,
          ),
          decoration: _fieldDecoration(
            hintText: "EMPLOYEE ID",
            prefixIcon: const Icon(
              Icons.badge_outlined,
              color: _blue,
              size: 22,
            ),
          ),
          onSubmitted: (_) => _sendForgotPin(),
        ),
        if (_forgotMessage != null) ...[
          const SizedBox(height: 12),
          _gateMessageBox(_forgotMessage!, _forgotMessageTone),
        ],
        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          height: 50,
          child: FilledButton(
            onPressed: _isSendingForgot ? null : _sendForgotPin,
            style: FilledButton.styleFrom(
              backgroundColor: _blue,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(_radius),
              ),
            ),
            child: _isSendingForgot
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: Colors.white,
                    ),
                  )
                : const Text(
                    "Send reset link",
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                    ),
                  ),
          ),
        ),
        const SizedBox(height: 14),
        Center(
          child: _gateLink("Back to PIN sign-in", _backToVerify),
        ),
      ];

  Widget _pinField() {
    final pin = _pinCtrl.text;
    final hasError =
        _gateMessage != null && _gateMessageTone == _PortalGateTone.error;
    final focused = _pinFocus.hasFocus;

    return AnimatedBuilder(
      animation: _pinShake,
      builder: (context, child) {
        final t = _pinShake.value;
        final dx = math.sin(t * math.pi * 6) * 10 * (1 - t);
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: 56,
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(_radius),
          border: Border.all(
            color: hasError
                ? const Color(0xFFEF4444)
                : focused
                    ? _blue
                    : _borderSoft,
            width: hasError || focused ? 1.4 : 1,
          ),
        ),
        child: Row(
          children: [
            const SizedBox(width: 48),
            Expanded(
              child: Stack(
                children: [
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < 6; i++)
                          _pinSlot(i < pin.length ? pin[i] : null),
                      ],
                    ),
                  ),
                  Positioned.fill(
                    child: Opacity(
                      opacity: 0.0,
                      child: TextField(
                        controller: _pinCtrl,
                        focusNode: _pinFocus,
                        readOnly: _isVerifyingPin,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.done,
                        enableInteractiveSelection: false,
                        autofillHints: const <String>[],
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(6),
                        ],
                        onChanged: (value) {
                          if (_gateMessage != null) _gateMessage = null;
                          setState(() {});
                          if (value.length == 6 && !_isVerifyingPin) {
                            _submitPin();
                          }
                        },
                        onSubmitted: (_) => _submitPin(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              width: 48,
              child: IconButton(
                tooltip: _showPin ? "Hide PIN" : "Show PIN",
                onPressed: _isVerifyingPin
                    ? null
                    : () => setState(() => _showPin = !_showPin),
                icon: Icon(
                  _showPin
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 20,
                  color: _muted,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pinSlot(String? digit) {
    final filled = digit != null;
    return Container(
      width: 28,
      height: 36,
      margin: const EdgeInsets.symmetric(horizontal: 3),
      alignment: Alignment.center,
      child: filled
          ? (_showPin
              ? Text(
                  digit,
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                  ),
                )
              : Container(
                  width: 11,
                  height: 11,
                  decoration: const BoxDecoration(
                    color: _ink,
                    shape: BoxShape.circle,
                  ),
                ))
          : Container(
              width: 11,
              height: 11,
              decoration: BoxDecoration(
                color: _borderSoft,
                shape: BoxShape.circle,
                border: Border.all(color: _border),
              ),
            ),
    );
  }

  // ─────────────────────────────────────────────
  // Phase 2: Choice Hub (Report or Borrow)
  // ─────────────────────────────────────────────
  Widget _buildChoiceHub(double topInset) {
    final displayName =
        _verifiedName.isNotEmpty ? _verifiedName : "Verified Employee";

    return SingleChildScrollView(
      key: const ValueKey("portal-choice-hub"),
      padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: _amber,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: [
                    BoxShadow(
                      color: _amber.withValues(alpha: 0.28),
                      blurRadius: 18,
                      offset: const Offset(0, 8),
                    ),
                  ],
                ),
                child: const Text(
                  "EMPLOYEE PORTAL",
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.2,
                    color: _ink,
                  ),
                ),
              ),
              const Spacer(),
              Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: const BorderSide(color: Color(0xFFE8ECF4)),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _signOutToPinGate,
                  child: const Tooltip(
                    message: "Sign out",
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.logout_rounded,
                            size: 16,
                            color: _muted,
                          ),
                          SizedBox(width: 5),
                          Text(
                            "Sign out",
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: _muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          const Text(
            "What would you like to do?",
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              height: 1.15,
              color: _ink,
            ),
          ),
          const SizedBox(height: 16),

          // Verified Employee Banner
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: _blueSoft,
              borderRadius: BorderRadius.circular(_radius),
              border: Border.all(color: const Color(0xFFDCE4FF)),
            ),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: _blue,
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: const Icon(
                    Icons.verified_user_rounded,
                    color: Colors.white,
                    size: 21,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          color: _ink,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        "ID · $_verifiedEmployeeId",
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: _muted,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFECFDF5),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: const Color(0xFFA7F3D0)),
                  ),
                  child: const Text(
                    "Verified",
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF047857),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),

          _sectionTitle("Choose an option"),
          const SizedBox(height: 12),

          _PortalChoiceCard(
            icon: Icons.edit_note_rounded,
            accentColor: _blue,
            badge: "REPORT",
            title: "Report Equipment Problem",
            subtitle:
                "Report broken classroom gear, scan QR tags, or pick from your held equipment.",
            onTap: () => _openModule(
              ReportScreen(
                preVerifiedEmployeeId: _verifiedEmployeeId,
                preVerifiedName: _verifiedName,
              ),
            ),
          ),
          const SizedBox(height: 14),
          _PortalChoiceCard(
            icon: Icons.handshake_outlined,
            accentColor: const Color(0xFF0F766E),
            badge: "BORROW",
            title: "Borrow Equipment",
            subtitle:
                "Browse available campus equipment, schedule a borrow request, or check your slips.",
            onTap: () => _openModule(
              BorrowScreen(
                preVerifiedEmployeeId: _verifiedEmployeeId,
                preVerifiedName: _verifiedName,
              ),
            ),
          ),
          const SizedBox(height: 20),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: _soft,
              borderRadius: BorderRadius.circular(_radiusSm),
            ),
            child: const Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  size: 16,
                  color: _muted,
                ),
                SizedBox(width: 8),
                Expanded(
                  child: Text(
                    "You can switch between Reporting and Borrowing without re-entering your PIN. Your session ends once you submit or sign out.",
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      fontWeight: FontWeight.w500,
                      color: _muted,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────
  // Shared Helpers
  // ─────────────────────────────────────────────
  Widget _sectionTitle(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.2,
        color: _muted,
      ),
    );
  }

  Widget _gateLink(String label, VoidCallback onTap) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: _blue,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(
        label,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  InputDecoration _fieldDecoration({
    required String hintText,
    Widget? prefixIcon,
  }) {
    return InputDecoration(
      hintText: hintText,
      hintStyle: const TextStyle(
        color: _placeholder,
        fontSize: 14.5,
        fontWeight: FontWeight.w500,
      ),
      prefixIcon: prefixIcon,
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(_radius),
        borderSide: const BorderSide(color: _borderSoft),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(_radius),
        borderSide: const BorderSide(color: _blue, width: 1.4),
      ),
    );
  }

  Widget _gateMessageBox(String message, _PortalGateTone tone) {
    final (bg, border, fg, icon) = switch (tone) {
      _PortalGateTone.error => (
          const Color(0xFFFEF2F2),
          const Color(0xFFFECACA),
          const Color(0xFFB91C1C),
          Icons.error_outline_rounded,
        ),
      _PortalGateTone.warn => (
          const Color(0xFFFFFBEB),
          const Color(0xFFFDE68A),
          const Color(0xFFB45309),
          Icons.warning_amber_rounded,
        ),
      _PortalGateTone.info => (
          _blueSoft,
          const Color(0xFFC7D2FE),
          _blue,
          Icons.info_outline_rounded,
        ),
    };

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(_radiusSm),
        border: Border.all(color: border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: fg,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PortalChoiceCard extends StatelessWidget {
  final IconData icon;
  final Color accentColor;
  final String badge;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  const _PortalChoiceCard({
    required this.icon,
    required this.accentColor,
    required this.badge,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: const Color(0xFFE5E7EB)),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF1A1A2E).withValues(alpha: 0.04),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: accentColor,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: accentColor.withValues(alpha: 0.22),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Icon(icon, color: Colors.white, size: 26),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      badge,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                        color: accentColor,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.3,
                        color: Color(0xFF1A1A2E),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12.5,
                        height: 1.4,
                        fontWeight: FontWeight.w500,
                        color: Color(0xFF6B7280),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: const Color(0xFFF3F4F6),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: Color(0xFF1A1A2E),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
