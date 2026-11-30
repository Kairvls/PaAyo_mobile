import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../models/borrowing.dart';
import '../../services/api_service.dart';
import '../../utils/api_errors.dart';
import '../../utils/input_limits.dart';
import '../qr/qr_scanner_screen.dart';

/// Public landing borrow flow (web teacher-borrow parity):
/// PIN → request form (catalog, schedule 9–5, location, purpose) → success / status.
class BorrowScreen extends StatefulWidget {
  const BorrowScreen({super.key});

  @override
  State<BorrowScreen> createState() => _BorrowScreenState();
}

enum _BorrowPhase { pin, form, success, status }

enum _GateTone { error, warn, info }

/// Uppercases as the user types, keeping the cursor where it was.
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

class _BorrowScreenState extends State<BorrowScreen>
    with SingleTickerProviderStateMixin {
  /// Matches report module interior tokens.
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

  final ApiService _api = ApiService();
  final _employeeId = TextEditingController();
  final _pin = TextEditingController();
  final _forgotId = TextEditingController();
  final _search = TextEditingController();
  final _location = TextEditingController();
  final _purpose = TextEditingController();
  final FocusNode _pinFocus = FocusNode();

  late final AnimationController _pinShake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );

  _BorrowPhase _phase = _BorrowPhase.pin;
  bool _busy = false;
  String? _error;

  bool showPin = false;
  bool showForgotPin = false;
  bool isVerifyingPin = false;
  bool isSendingForgot = false;
  String? gateMessage;
  _GateTone gateMessageTone = _GateTone.error;
  String? forgotMessage;
  _GateTone forgotMessageTone = _GateTone.info;

  BorrowBorrower? _borrower;
  BorrowCaution _caution = BorrowCaution.fromJson(null);
  List<BorrowCatalogItem> _catalog = const [];
  final Map<int, int> _cart = {};
  String _roomFilter = "";

  DateTime _claimDate = DateTime.now();
  TimeOfDay _claimTime = const TimeOfDay(hour: 9, minute: 0);
  DateTime _returnDate = DateTime.now();
  TimeOfDay _returnTime = const TimeOfDay(hour: 17, minute: 0);

  BorrowSubmitResult? _result;
  List<BorrowSlip> _slips = const [];

  static final _officeSlots = [
    for (var h = 9; h <= 17; h++)
      for (final m in [0, 30])
        if (!(h == 17 && m == 30)) TimeOfDay(hour: h, minute: m),
  ];

  static final _employeeIdFormatters = <TextInputFormatter>[
    FilteringTextInputFormatter.deny(RegExp(r'\s')),
    LengthLimitingTextInputFormatter(InputLimits.employeeId),
    const _UpperCaseTextFormatter(),
  ];

  @override
  void initState() {
    super.initState();
    _pinFocus.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _employeeId.dispose();
    _pin.dispose();
    _forgotId.dispose();
    _search.dispose();
    _location.dispose();
    _purpose.dispose();
    _pinFocus.dispose();
    _pinShake.dispose();
    _api.clearReporterToken();
    super.dispose();
  }

  void _setGateMessage(String? message, [_GateTone tone = _GateTone.error]) {
    setState(() {
      gateMessage = message;
      gateMessageTone = tone;
    });
  }

  Future<void> _submitPin() async {
    if (isVerifyingPin) return;
    final id = _employeeId.text.trim();
    final pin = _pin.text.trim();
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
      isVerifyingPin = true;
      gateMessage = null;
      _error = null;
    });

    final result = await _api.verifyReporterPin(id, pin);
    if (!mounted) return;

    if (result["success"] == true) {
      final reporter = result["reporter"];
      if (reporter is Map) {
        final verifiedId =
            (reporter["reporter_employee_id"]?.toString() ?? id).trim();
        _employeeId.text = verifiedId;
      }
      _pin.clear();
      setState(() {
        isVerifyingPin = false;
        showPin = false;
      });
      await _loadBootstrap(afterPin: true);
      return;
    }

    _pin.clear();
    setState(() {
      isVerifyingPin = false;
      gateMessage = result["message"]?.toString() ??
          "Could not verify. Please try again.";
      gateMessageTone =
          result["code"] == "pending" ? _GateTone.warn : _GateTone.error;
    });
    if (result["code"] == "incorrect" || result["code"] == "locked") {
      HapticFeedback.mediumImpact();
      _pinShake.forward(from: 0);
    }
    _pinFocus.requestFocus();
  }

  void _openForgotPin() {
    _forgotId.text = _employeeId.text.trim();
    setState(() {
      showForgotPin = true;
      forgotMessage = null;
      gateMessage = null;
    });
  }

  void _backToVerify() {
    if (_employeeId.text.trim().isEmpty) {
      _employeeId.text = _forgotId.text.trim();
    }
    setState(() => showForgotPin = false);
  }

  Future<void> _sendForgotPin() async {
    if (isSendingForgot) return;
    final employeeId = _forgotId.text.trim();
    if (employeeId.isEmpty) {
      setState(() {
        forgotMessage = "Enter your employee ID.";
        forgotMessageTone = _GateTone.error;
      });
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      isSendingForgot = true;
      forgotMessage = null;
    });

    final result = await _api.forgotReporterPin(employeeId);
    if (!mounted) return;

    final ok = result["success"] == true;
    setState(() {
      isSendingForgot = false;
      forgotMessage = result["message"]?.toString() ??
          (ok
              ? "If this employee ID has an email on file, we sent a link to set a new PIN."
              : "Could not send the link. Please try again.");
      forgotMessageTone = ok ? _GateTone.info : _GateTone.error;
    });
  }

  Future<void> _loadBootstrap({bool afterPin = false}) async {
    setState(() {
      _busy = true;
      isVerifyingPin = afterPin;
      _error = null;
      gateMessage = null;
    });
    final data = await _api.borrowBootstrap();
    if (!mounted) return;

    if (data["pin_required"] == true) {
      setState(() {
        _busy = false;
        isVerifyingPin = false;
        _phase = _BorrowPhase.pin;
        gateMessage = data["message"]?.toString() ??
            "Your verification expired. Enter your employee ID and PIN again.";
        gateMessageTone = _GateTone.error;
      });
      return;
    }

    if (data["success"] != true) {
      setState(() {
        _busy = false;
        isVerifyingPin = false;
        if (afterPin) _phase = _BorrowPhase.pin;
        gateMessage = ApiErrors.failureMessage(
          data,
          fallback: "Could not load borrowable equipment.",
        );
        gateMessageTone = _GateTone.error;
      });
      return;
    }

    final equipment = (data["equipment"] is List)
        ? (data["equipment"] as List)
            .whereType<Map>()
            .map((e) => BorrowCatalogItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <BorrowCatalogItem>[];

    final now = DateTime.now();
    var claim = TimeOfDay(hour: now.hour, minute: now.minute >= 30 ? 30 : 0);
    if (claim.hour < 9) claim = const TimeOfDay(hour: 9, minute: 0);
    if (claim.hour > 17 || (claim.hour == 17 && claim.minute > 0)) {
      claim = const TimeOfDay(hour: 17, minute: 0);
    }

    setState(() {
      _busy = false;
      isVerifyingPin = false;
      _phase = _BorrowPhase.form;
      showForgotPin = false;
      gateMessage = null;
      _borrower = BorrowBorrower.fromJson(
        data["borrower"] is Map
            ? Map<String, dynamic>.from(data["borrower"] as Map)
            : null,
      );
      _caution = BorrowCaution.fromJson(
        data["caution"] is Map
            ? Map<String, dynamic>.from(data["caution"] as Map)
            : null,
      );
      _catalog = equipment;
      if (_roomFilter.isNotEmpty &&
          !equipment.any((e) => e.room == _roomFilter)) {
        _roomFilter = "";
      }
      // Web teacher-borrow defaults: claim today (clamped office time),
      // return tomorrow at 5:00 PM.
      _claimDate = DateTime(now.year, now.month, now.day);
      _claimTime = claim;
      _returnDate = _claimDate.add(const Duration(days: 1));
      _returnTime = const TimeOfDay(hour: 17, minute: 0);
      _pin.clear();
      _error = null;
    });
  }

  Future<void> _loadStatus() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    // Status needs an active PIN session — re-verify if we cleared after submit.
    if (!_api.hasReporterToken) {
      setState(() {
        _busy = false;
        _phase = _BorrowPhase.pin;
        showForgotPin = false;
        gateMessage = "Verify your PIN again to check borrow status.";
        gateMessageTone = _GateTone.info;
      });
      return;
    }

    final data = await _api.borrowStatus();
    if (!mounted) return;

    if (data["pin_required"] == true) {
      setState(() {
        _busy = false;
        _phase = _BorrowPhase.pin;
        showForgotPin = false;
        gateMessage = data["message"]?.toString() ??
            "Your verification expired. Enter your employee ID and PIN again.";
        gateMessageTone = _GateTone.error;
      });
      return;
    }

    if (data["success"] != true) {
      setState(() {
        _busy = false;
        _error = data["message"]?.toString() ?? "Could not load status.";
      });
      return;
    }

    final slips = (data["slips"] is List)
        ? (data["slips"] as List)
            .whereType<Map>()
            .map((e) => BorrowSlip.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <BorrowSlip>[];

    setState(() {
      _busy = false;
      _phase = _BorrowPhase.status;
      _slips = slips;
      if (data["borrower"] is Map) {
        _borrower = BorrowBorrower.fromJson(
          Map<String, dynamic>.from(data["borrower"] as Map),
        );
      }
    });
  }

  DateTime _combine(DateTime day, TimeOfDay time) =>
      DateTime(day.year, day.month, day.day, time.hour, time.minute);

  /// Web teacher-borrow payload: `YYYY-MM-DDTHH:mm`.
  String _isoLocal(DateTime dt) {
    final y = dt.year.toString().padLeft(4, "0");
    final m = dt.month.toString().padLeft(2, "0");
    final d = dt.day.toString().padLeft(2, "0");
    final h = dt.hour.toString().padLeft(2, "0");
    final min = dt.minute.toString().padLeft(2, "0");
    return "$y-$m-${d}T$h:$min";
  }

  bool _isOfficeTime(TimeOfDay t) {
    final mins = t.hour * 60 + t.minute;
    return mins >= 9 * 60 && mins <= 17 * 60 && t.minute % 30 == 0;
  }

  Future<void> _submit() async {
    if (_cart.isEmpty) {
      setState(() => _error = "Add at least one item to borrow.");
      return;
    }
    final location = _location.text.trim();
    final purpose = _purpose.text.trim();
    if (location.isEmpty) {
      setState(() => _error = "Enter where the equipment will be used.");
      return;
    }
    if (location.length > InputLimits.borrowLocation) {
      setState(
        () => _error =
            "Location is too long (max ${InputLimits.borrowLocation} characters).",
      );
      return;
    }
    if (purpose.isEmpty) {
      setState(() => _error = "Enter the purpose of this borrow.");
      return;
    }
    if (purpose.length > InputLimits.borrowPurpose) {
      setState(
        () => _error =
            "Purpose is too long (max ${InputLimits.borrowPurpose} characters).",
      );
      return;
    }
    if (!_isOfficeTime(_claimTime) || !_isOfficeTime(_returnTime)) {
      setState(
        () => _error = "Claim and return must be between 9:00 AM and 5:00 PM.",
      );
      return;
    }

    final today = DateTime.now();
    final todayStart = DateTime(today.year, today.month, today.day);
    if (_claimDate.isBefore(todayStart)) {
      setState(() => _error = "Claim date cannot be before today.");
      return;
    }

    final claimAt = _combine(_claimDate, _claimTime);
    final returnAt = _combine(_returnDate, _returnTime);
    if (returnAt.isBefore(claimAt)) {
      setState(() => _error = "Return must be on or after the claim time.");
      return;
    }
    if (returnAt.difference(claimAt).inDays > 30) {
      setState(
        () => _error =
            "Expected return cannot be more than 30 days after the borrow date.",
      );
      return;
    }

    // Soft caution (web still allows submit; confirm on mobile when overdue).
    if (_caution.overdue > 0) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_radius),
          ),
          title: const Text("Overdue loans"),
          content: Text(
            "You have ${_caution.overdue} overdue item"
            "${_caution.overdue == 1 ? '' : 's'}. "
            "You can still submit — Property may delay or decline until returns "
            "are cleared.",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text("Cancel"),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: FilledButton.styleFrom(backgroundColor: _blue),
              child: const Text("Submit anyway"),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    // Refresh catalog availability before submit (web searches live stock).
    final refreshed = await _refreshCatalogForSubmit();
    if (!mounted) return;
    if (!refreshed) {
      setState(() => _busy = false);
      return;
    }

    final items = _cart.entries
        .map((e) => {"equipment_id": e.key, "quantity": e.value})
        .toList();
    if (items.isEmpty) {
      setState(() {
        _busy = false;
        _error =
            "No borrowable quantity left for your cart. Adjust items and try again.";
      });
      return;
    }

    final data = await _api.submitBorrow(
      borrowDateIso: _isoLocal(claimAt),
      returnDateIso: _isoLocal(returnAt),
      location: location,
      purpose: purpose,
      items: items,
    );
    if (!mounted) return;

    if (data["pin_required"] == true) {
      setState(() {
        _busy = false;
        _phase = _BorrowPhase.pin;
        showForgotPin = false;
        gateMessage = data["message"]?.toString() ??
            "Your verification expired. Enter your employee ID and PIN again.";
        gateMessageTone = _GateTone.error;
      });
      return;
    }

    if (data["success"] != true) {
      setState(() {
        _busy = false;
        _error = ApiErrors.failureMessage(
          data,
          fallback: "Could not submit borrow request.",
        );
      });
      return;
    }

    setState(() {
      _busy = false;
      _phase = _BorrowPhase.success;
      _result = BorrowSubmitResult.fromJson(data);
      _cart.clear();
      _location.clear();
      _purpose.clear();
    });
  }

  /// Reloads borrowable catalog and clamps/removes cart lines that exceed stock.
  /// Returns false when the session expired or bootstrap failed.
  Future<bool> _refreshCatalogForSubmit() async {
    final data = await _api.borrowBootstrap();
    if (!mounted) return false;

    if (data["pin_required"] == true) {
      setState(() {
        _phase = _BorrowPhase.pin;
        showForgotPin = false;
        gateMessage = data["message"]?.toString() ??
            "Your verification expired. Enter your employee ID and PIN again.";
        gateMessageTone = _GateTone.error;
      });
      return false;
    }

    if (data["success"] != true) {
      setState(() {
        _error = ApiErrors.failureMessage(
          data,
          fallback: "Could not refresh available equipment.",
        );
      });
      return false;
    }

    final equipment = (data["equipment"] is List)
        ? (data["equipment"] as List)
            .whereType<Map>()
            .map((e) => BorrowCatalogItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : <BorrowCatalogItem>[];

    final byId = {for (final e in equipment) e.id: e};
    final nextCart = <int, int>{};
    final adjusted = <String>[];

    for (final entry in _cart.entries) {
      final fresh = byId[entry.key];
      if (fresh == null || fresh.available <= 0) {
        adjusted.add("Removed unavailable item from cart.");
        continue;
      }
      final qty = entry.value > fresh.available ? fresh.available : entry.value;
      if (qty < entry.value) {
        adjusted.add(
          "${fresh.name} reduced to $qty (only ${fresh.available} available).",
        );
      }
      nextCart[entry.key] = qty;
    }

    setState(() {
      _catalog = equipment;
      _cart
        ..clear()
        ..addAll(nextCart);
      if (data["caution"] is Map) {
        _caution = BorrowCaution.fromJson(
          Map<String, dynamic>.from(data["caution"] as Map),
        );
      }
      if (adjusted.isNotEmpty) {
        _error = adjusted.toSet().join(" ");
      }
    });

    return true;
  }

  List<String> get _roomOptions {
    final rooms = _catalog
        .map((e) => e.room.trim())
        .where((r) => r.isNotEmpty)
        .toSet()
        .toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return rooms;
  }

  List<BorrowCatalogItem> get _filteredCatalog {
    final q = _search.text.trim().toLowerCase();
    return _catalog.where((e) {
      if (_roomFilter.isNotEmpty && e.room != _roomFilter) return false;
      if (q.isEmpty) return true;
      return e.name.toLowerCase().contains(q) ||
          e.room.toLowerCase().contains(q) ||
          e.assetTag.toLowerCase().contains(q) ||
          e.serial.toLowerCase().contains(q) ||
          e.brand.toLowerCase().contains(q) ||
          e.model.toLowerCase().contains(q);
    }).toList();
  }

  /// Returns null on success, otherwise a short user-facing reason.
  String? _addToCart(BorrowCatalogItem item, {bool announce = false}) {
    final current = _cart[item.id] ?? 0;
    if (item.available <= 0) {
      return "${item.name} has nothing available right now.";
    }
    if (current >= item.available) {
      return "All available units of ${item.name} (${item.available}) are already added.";
    }
    setState(() {
      _cart[item.id] = current + 1;
      _error = null;
    });
    if (announce && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            current == 0
                ? "${item.name} added to your request."
                : "${item.name} quantity increased to ${current + 1}.",
          ),
        ),
      );
    }
    return null;
  }

  Future<void> _scanEquipmentQr() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (_busy) return;

    String? scannedName;
    final accepted = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => QRScannerScreen(
          hint: "Scan the QR label on equipment to borrow",
          onCodeScanned: (code) async {
            final result = await _applyScannedBorrowQr(code);
            if (result.error == null) scannedName = result.name;
            return result.error;
          },
        ),
      ),
    );

    if (!mounted || accepted != true) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          "${scannedName ?? "Equipment"} added from QR. "
          "Adjust quantity below if needed.",
        ),
      ),
    );
  }

  Future<({String? error, String? name})> _applyScannedBorrowQr(
    String code,
  ) async {
    final data = await _api.getBorrowEquipmentByQr(code);
    if (data["pin_required"] == true) {
      if (mounted) {
        setState(() {
          _phase = _BorrowPhase.pin;
          showForgotPin = false;
          gateMessage = data["message"]?.toString() ??
              "Your verification expired. Enter your employee ID and PIN again.";
          gateMessageTone = _GateTone.error;
        });
      }
      return (error: "Session expired. Verify your PIN again.", name: null);
    }

    if (data["success"] != true) {
      return (
        error: ApiErrors.failureMessage(
          data,
          fallback: "No borrowable equipment matches this QR.",
        ),
        name: null,
      );
    }

    final raw = data["equipment"];
    if (raw is! Map) {
      return (error: "Unexpected server response.", name: null);
    }

    final resolved = BorrowCatalogItem.fromJson(
      Map<String, dynamic>.from(raw),
    );

    // Prefer the live catalog row (fresh available / pending).
    BorrowCatalogItem item = resolved;
    for (final e in _catalog) {
      if (e.id == resolved.id) {
        item = e;
        break;
      }
    }

    // If missing from local catalog (stale), inject the resolved row.
    if (!_catalog.any((e) => e.id == item.id) && item.available > 0) {
      setState(() => _catalog = [..._catalog, item]);
    }

    final err = _addToCart(item);
    if (err != null) return (error: err, name: item.name);
    return (error: null, name: item.name);
  }

  void _removeFromCart(int id) {
    final current = _cart[id] ?? 0;
    if (current <= 1) {
      setState(() => _cart.remove(id));
    } else {
      setState(() => _cart[id] = current - 1);
    }
  }

  Future<void> _pickDay({required bool claim}) async {
    final initial = claim ? _claimDate : _returnDate;
    final first = claim
        ? DateTime.now()
        : _claimDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(first) ? first : initial,
      firstDate: DateTime(first.year, first.month, first.day),
      lastDate: DateTime.now().add(const Duration(days: 60)),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (claim) {
        _claimDate = picked;
        if (_returnDate.isBefore(_claimDate)) _returnDate = _claimDate;
        // Same-day: keep return time ≥ claim time (web syncReturnMin).
        if (_sameDay(_returnDate, _claimDate) &&
            _timeMins(_returnTime) < _timeMins(_claimTime)) {
          _returnTime = _claimTime;
        }
      } else {
        _returnDate = picked;
        if (_sameDay(_returnDate, _claimDate) &&
            _timeMins(_returnTime) < _timeMins(_claimTime)) {
          _returnTime = _claimTime;
        }
      }
    });
  }

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  int _timeMins(TimeOfDay t) => t.hour * 60 + t.minute;

  Future<void> _pickSlot({required bool claim}) async {
    final current = claim ? _claimTime : _returnTime;
    final chosen = await showModalBottomSheet<TimeOfDay>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (context) {
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Text(
                  "Office hours · 9:00 AM – 5:00 PM",
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: _ink,
                  ),
                ),
              ),
              for (final slot in _officeSlots)
                ListTile(
                  title: Text(_fmtTime(slot)),
                  trailing: slot.hour == current.hour &&
                          slot.minute == current.minute
                      ? const Icon(Icons.check_rounded, color: _blue)
                      : null,
                  onTap: () => Navigator.pop(context, slot),
                ),
            ],
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;
    setState(() {
      if (claim) {
        _claimTime = chosen;
        if (_sameDay(_returnDate, _claimDate) &&
            _timeMins(_returnTime) < _timeMins(_claimTime)) {
          _returnTime = _claimTime;
        }
      } else {
        if (_sameDay(_returnDate, _claimDate) &&
            _timeMins(chosen) < _timeMins(_claimTime)) {
          _returnTime = _claimTime;
        } else {
          _returnTime = chosen;
        }
      }
    });
  }

  String _fmtTime(TimeOfDay t) {
    final dt = DateTime(2000, 1, 1, t.hour, t.minute);
    return DateFormat("h:mm a").format(dt);
  }

  String _fmtDay(DateTime d) => DateFormat("MMM d, yyyy").format(d);

  Color _statusColor(String status) {
    switch (status) {
      case "Pending":
        return const Color(0xFFF59E0B);
      case "Borrowed":
        return _blue;
      case "Overdue":
        return const Color(0xFFDC2626);
      case "Returned":
        return const Color(0xFF16A34A);
      case "Denied":
        return const Color(0xFF64748B);
      default:
        return _muted;
    }
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.of(context).padding.top;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
      ),
      child: Scaffold(
        backgroundColor: _page,
        body: switch (_phase) {
          _BorrowPhase.pin => _buildGate(topInset),
          _BorrowPhase.form => _buildForm(topInset),
          _BorrowPhase.success => _buildSuccess(topInset),
          _BorrowPhase.status => _buildStatus(topInset),
        },
      ),
    );
  }

  Widget _pageHeader({
    required String title,
    required IconData icon,
    VoidCallback? onSecondary,
    IconData? secondaryIcon,
    String? secondaryTooltip,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Container(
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
              "EQUIPMENT BORROW",
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: _ink,
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Container(
              width: 40,
              height: 40,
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
              child: Icon(icon, color: Colors.white, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.4,
                  height: 1.15,
                  color: _ink,
                ),
              ),
            ),
            if (onSecondary != null) ...[
              Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: const BorderSide(color: Color(0xFFE8ECF4)),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: onSecondary,
                  child: Tooltip(
                    message: secondaryTooltip ?? "",
                    child: SizedBox(
                      width: 36,
                      height: 36,
                      child: Icon(
                        secondaryIcon ?? Icons.receipt_long_rounded,
                        size: 18,
                        color: _blue,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Material(
              color: Colors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: const BorderSide(color: Color(0xFFE8ECF4)),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.maybePop(context),
                child: const SizedBox(
                  width: 36,
                  height: 36,
                  child: Icon(Icons.close_rounded, size: 18, color: _ink),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _sectionTitle(String title, {String? badge}) {
    return Row(
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: Color(0xFF0F172A),
            height: 1.25,
          ),
        ),
        if (badge != null) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0xFFEEF2FF),
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              badge,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: _blue,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _borrowerCard() {
    final b = _borrower;
    if (b == null) return const SizedBox.shrink();
    final title = b.name.isNotEmpty ? b.name : b.employeeId;
    final subtitle = [
      if (b.employeeId.isNotEmpty) b.employeeId,
      if (b.department.isNotEmpty) b.department,
      "Verified with PIN",
    ].join(" · ");

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: _blueSoft,
        borderRadius: BorderRadius.circular(_radiusSm),
      ),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: const BoxDecoration(
              color: Color(0xFFECFDF5),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.verified_user_rounded,
              size: 20,
              color: Color(0xFF059669),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title.isEmpty ? "Borrower" : title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: _muted,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _scanQrButton() {
    final enabled = !_busy;
    return Material(
      color: enabled ? _blue : _soft,
      borderRadius: BorderRadius.circular(_radius),
      child: InkWell(
        borderRadius: BorderRadius.circular(_radius),
        onTap: enabled ? _scanEquipmentQr : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: enabled
                      ? Colors.white.withValues(alpha: 0.14)
                      : Colors.white,
                  borderRadius: BorderRadius.circular(_radiusSm),
                ),
                child: Icon(
                  Icons.qr_code_scanner_rounded,
                  size: 20,
                  color: enabled ? _amber : _placeholder,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Scan equipment QR",
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: enabled ? Colors.white : _muted,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      "Adds the unit to your borrow list",
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: enabled
                            ? Colors.white.withValues(alpha: 0.75)
                            : _placeholder,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: enabled ? Colors.white : _placeholder,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Same PIN gate design as Report — amber badge, shield, 6-slot PIN, forgot flow.
  Widget _buildGate(double topInset) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color: _amber,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Text(
                  "EQUIPMENT BORROW",
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.8,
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
                  onTap: () => Navigator.maybePop(context),
                  child: const SizedBox(
                    width: 36,
                    height: 36,
                    child: Icon(
                      Icons.close_rounded,
                      size: 18,
                      color: Color(0xFF6B7280),
                    ),
                  ),
                ),
              ),
            ],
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
            showForgotPin ? "Forgot your PIN?" : "Verify it's you",
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
              color: _ink,
            ),
          ),
          if (showForgotPin) ...[
            const SizedBox(height: 6),
            const Text(
              "We'll email you a link to set a new PIN.",
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                color: _muted,
                height: 1.4,
              ),
            ),
          ],
          const SizedBox(height: 24),
          if (showForgotPin) ..._forgotPinFields() else ..._verifyFields(),
          const SizedBox(height: 24),
          Text(
            showForgotPin
                ? "No email on file? Ask the maintenance office to reset your PIN."
                : "No PIN yet? Check your email or ask the maintenance office.",
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: _placeholder,
              height: 1.45,
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _verifyFields() => [
        _buildSectionTitle("Employee ID"),
        const SizedBox(height: 8),
        TextField(
          controller: _employeeId,
          readOnly: isVerifyingPin,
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
            if (gateMessage != null) _setGateMessage(null);
          },
          onSubmitted: (_) {
            if (_pin.text.length == 6) {
              _submitPin();
            } else {
              _pinFocus.requestFocus();
            }
          },
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(child: _buildSectionTitle("PIN")),
            _gateLink("Forgot PIN?", _openForgotPin),
          ],
        ),
        const SizedBox(height: 4),
        _pinField(),
        if (isVerifyingPin) ...[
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
        ] else if (gateMessage != null) ...[
          const SizedBox(height: 12),
          _gateMessageBox(gateMessage!, gateMessageTone),
        ],
      ];

  Widget _pinField() {
    final pin = _pin.text;
    final hasError = gateMessage != null && gateMessageTone == _GateTone.error;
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
                      opacity: 0,
                      alwaysIncludeSemantics: true,
                      child: TextField(
                        controller: _pin,
                        focusNode: _pinFocus,
                        readOnly: isVerifyingPin,
                        showCursor: false,
                        enableInteractiveSelection: false,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        keyboardType: TextInputType.number,
                        textInputAction: TextInputAction.done,
                        autofillHints: const <String>[],
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(InputLimits.pin),
                        ],
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          counterText: "",
                        ),
                        onTap: () => _pin.selection = TextSelection.collapsed(
                          offset: _pin.text.length,
                        ),
                        onChanged: (value) {
                          setState(() => gateMessage = null);
                          if (value.length == 6) _submitPin();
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
                tooltip: showPin ? "Hide PIN" : "Show PIN",
                onPressed: () => setState(() => showPin = !showPin),
                icon: Icon(
                  showPin
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  color: _muted,
                  size: 22,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pinSlot(String? digit) {
    return SizedBox(
      width: 26,
      height: 28,
      child: Center(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 120),
          transitionBuilder: (child, animation) =>
              ScaleTransition(scale: animation, child: child),
          child: digit != null && showPin
              ? Text(
                  digit,
                  key: ValueKey("d$digit"),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                  ),
                )
              : Container(
                  key: ValueKey(digit == null ? "empty" : "dot"),
                  width: digit == null ? 8 : 10,
                  height: digit == null ? 8 : 10,
                  decoration: BoxDecoration(
                    color: digit == null ? const Color(0xFFCBD5E1) : _ink,
                    shape: BoxShape.circle,
                  ),
                ),
        ),
      ),
    );
  }

  List<Widget> _forgotPinFields() => [
        _buildSectionTitle("Employee ID"),
        const SizedBox(height: 8),
        TextField(
          controller: _forgotId,
          readOnly: isSendingForgot,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.send,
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
          onSubmitted: (_) => _sendForgotPin(),
        ),
        if (forgotMessage != null) ...[
          const SizedBox(height: 12),
          _gateMessageBox(forgotMessage!, forgotMessageTone),
        ],
        const SizedBox(height: 22),
        _gatePrimaryButton(
          label: isSendingForgot ? "Sending…" : "Send reset link",
          busy: isSendingForgot,
          icon: Icons.mail_outline_rounded,
          onPressed: _sendForgotPin,
        ),
        const SizedBox(height: 8),
        Center(child: _gateLink("Back to verify", _backToVerify)),
      ];

  Widget _buildSectionTitle(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: Color(0xFF0F172A),
        height: 1.25,
      ),
    );
  }

  Widget _gateLink(String label, VoidCallback onPressed) {
    return TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: _blue,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      child: Text(
        label,
        style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
    );
  }

  Widget _gatePrimaryButton({
    required String label,
    required bool busy,
    required VoidCallback onPressed,
    IconData icon = Icons.arrow_forward_rounded,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: FilledButton(
        onPressed: busy ? null : onPressed,
        style: FilledButton.styleFrom(
          backgroundColor: _blue,
          foregroundColor: Colors.white,
          disabledBackgroundColor: _blue.withValues(alpha: 0.6),
          disabledForegroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              label,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 15.5,
              ),
            ),
            const SizedBox(width: 8),
            busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : Icon(icon, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _gateMessageBox(String text, _GateTone tone) {
    final (fg, bg, icon) = switch (tone) {
      _GateTone.error => (
          const Color(0xFFB91C1C),
          const Color(0xFFFEF2F2),
          Icons.error_outline_rounded,
        ),
      _GateTone.warn => (
          const Color(0xFF92400E),
          const Color(0xFFFFFBEB),
          Icons.hourglass_top_rounded,
        ),
      _GateTone.info => (
          _blue,
          _blueSoft,
          Icons.mark_email_read_outlined,
        ),
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(_radiusSm),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: fg,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  InputDecoration _fieldDecoration({
    String? hintText,
    Widget? prefixIcon,
  }) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(_radius),
      borderSide: const BorderSide(color: _borderSoft),
    );
    return InputDecoration(
      hintText: hintText,
      prefixIcon: prefixIcon,
      filled: true,
      fillColor: Colors.white,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      hintStyle: const TextStyle(
        color: Color(0xFF9AA1B5),
        fontWeight: FontWeight.w500,
        fontSize: 14,
        letterSpacing: 0.4,
      ),
      border: border,
      enabledBorder: border,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(_radius),
        borderSide: const BorderSide(color: _blue),
      ),
    );
  }

  Widget _buildForm(double topInset) {
    final filtered = _filteredCatalog;
    final cartCount = _cart.values.fold<int>(0, (a, b) => a + b);
    final cartItems = _cart.entries.map((entry) {
      final match = _catalog.where((e) => e.id == entry.key);
      final item = match.isNotEmpty
          ? match.first
          : BorrowCatalogItem(
              id: entry.key,
              name: "Equipment #${entry.key}",
              room: "",
              roomId: 0,
              assetTag: "",
              serial: "",
              brand: "",
              model: "",
              tracking: "Individual",
              stock: entry.value,
              available: entry.value,
              pending: 0,
            );
      return (item: item, qty: entry.value);
    }).toList();

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _pageHeader(
            title: "Request equipment",
            icon: Icons.handshake_outlined,
            onSecondary: _busy ? null : _loadStatus,
            secondaryIcon: Icons.receipt_long_rounded,
            secondaryTooltip: "My slips",
          ),
          const SizedBox(height: 14),
          _borrowerCard(),
          if (_caution.hasAny) ...[
            const SizedBox(height: 10),
            _CautionBanner(caution: _caution),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(_radiusSm),
              ),
              child: Text(
                _error!,
                style: const TextStyle(
                  color: Color(0xFFEF4444),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
            ),
          ],
          const SizedBox(height: 18),
          _sectionTitle(
            "Items to borrow",
            badge: cartCount > 0 ? "$cartCount" : null,
          ),
          const SizedBox(height: 8),
          _scanQrButton(),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Container(height: 1, color: _border),
              ),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10),
                child: Text(
                  "or search below",
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF94A3B8),
                  ),
                ),
              ),
              Expanded(
                child: Container(height: 1, color: _border),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_roomOptions.isNotEmpty) ...[
            DropdownButtonFormField<String>(
              value: _roomFilter.isEmpty ? "" : _roomFilter,
              decoration: _fieldDecoration(hintText: "All rooms"),
              items: [
                const DropdownMenuItem(
                  value: "",
                  child: Text("All rooms"),
                ),
                for (final room in _roomOptions)
                  DropdownMenuItem(value: room, child: Text(room)),
              ],
              onChanged: (v) => setState(() => _roomFilter = v ?? ""),
            ),
            const SizedBox(height: 8),
          ],
          TextField(
            controller: _search,
            maxLength: InputLimits.search,
            inputFormatters: [
              LengthLimitingTextInputFormatter(InputLimits.search),
            ],
            buildCounter: (
              context, {
              required currentLength,
              required isFocused,
              maxLength,
            }) =>
                null,
            onChanged: (_) => setState(() {}),
            decoration: _fieldDecoration(
              hintText: "Search name, tag, serial, brand…",
              prefixIcon: const Icon(Icons.search_rounded, color: _muted),
            ),
          ),
          const SizedBox(height: 10),
          if (cartItems.isNotEmpty)
            Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(_radiusSm),
                border: Border.all(color: _border),
              ),
              child: Column(
                children: [
                  for (var i = 0; i < cartItems.length; i++) ...[
                    _CartRow(
                      item: cartItems[i].item,
                      qty: cartItems[i].qty,
                      onMinus: () => _removeFromCart(cartItems[i].item.id),
                      onPlus: () {
                        final err = _addToCart(cartItems[i].item);
                        if (err != null && mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              behavior: SnackBarBehavior.floating,
                              content: Text(err),
                            ),
                          );
                        }
                      },
                    ),
                    if (i < cartItems.length - 1)
                      const Divider(height: 1, color: _border),
                  ],
                ],
              ),
            )
          else
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _soft,
                borderRadius: BorderRadius.circular(_radiusSm),
                border: Border.all(color: _border),
              ),
              child: const Text(
                "No items selected yet. Scan a QR or tap + below.",
                style: TextStyle(
                  color: _muted,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(_radius),
              border: Border.all(color: _border),
            ),
            clipBehavior: Clip.antiAlias,
            child: () {
              final shown = filtered.take(40).toList();
              if (shown.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28, horizontal: 16),
                  child: Center(
                    child: Text(
                      "No equipment matches your search.",
                      style: TextStyle(color: _muted, fontSize: 13.5),
                    ),
                  ),
                );
              }
              return Column(
                children: [
                  for (var i = 0; i < shown.length; i++) ...[
                    _CatalogTile(
                      item: shown[i],
                      inCart: _cart[shown[i].id] ?? 0,
                      onAdd: shown[i].available > 0
                          ? () {
                              final err = _addToCart(shown[i]);
                              if (err != null && mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    behavior: SnackBarBehavior.floating,
                                    content: Text(err),
                                  ),
                                );
                              }
                            }
                          : null,
                    ),
                    if (i < shown.length - 1)
                      const Divider(height: 1, indent: 14, color: _border),
                  ],
                ],
              );
            }(),
          ),
          const SizedBox(height: 20),
          _sectionTitle("Schedule"),
          const SizedBox(height: 4),
          const Text(
            "Claiming and returns are 9:00 AM – 5:00 PM (30-min slots).",
            style: TextStyle(color: _muted, fontSize: 12.5, height: 1.35),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _DateTimeChip(
                  title: "Claim",
                  day: _fmtDay(_claimDate),
                  time: _fmtTime(_claimTime),
                  onDay: () => _pickDay(claim: true),
                  onTime: () => _pickSlot(claim: true),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _DateTimeChip(
                  title: "Return by",
                  day: _fmtDay(_returnDate),
                  time: _fmtTime(_returnTime),
                  onDay: () => _pickDay(claim: false),
                  onTime: () => _pickSlot(claim: false),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          _sectionTitle("Location"),
          const SizedBox(height: 8),
          TextField(
            controller: _location,
            maxLength: InputLimits.borrowLocation,
            inputFormatters: [
              LengthLimitingTextInputFormatter(InputLimits.borrowLocation),
            ],
            buildCounter: (
              context, {
              required currentLength,
              required isFocused,
              maxLength,
            }) =>
                null,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: _fieldDecoration(
              hintText: "Where will this be used?",
              prefixIcon: const Icon(Icons.place_outlined, color: _muted),
            ),
          ),
          const SizedBox(height: 18),
          _sectionTitle("Notes / Purpose"),
          const SizedBox(height: 8),
          TextField(
            controller: _purpose,
            maxLength: InputLimits.borrowPurpose,
            inputFormatters: [
              LengthLimitingTextInputFormatter(InputLimits.borrowPurpose),
            ],
            buildCounter: (
              context, {
              required currentLength,
              required isFocused,
              maxLength,
            }) =>
                null,
            maxLines: 4,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: _fieldDecoration(
              hintText: "Why do you need this equipment?",
            ),
          ),
          const SizedBox(height: 28),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton.icon(
              onPressed: _busy ? null : _submit,
              style: FilledButton.styleFrom(
                backgroundColor: _blue,
                foregroundColor: Colors.white,
                elevation: 0,
                shadowColor: _blue.withValues(alpha: 0.18),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              icon: _busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.send_rounded, size: 18),
              label: Text(
                _busy
                    ? "Submitting…"
                    : cartCount > 0
                        ? "Submit request ($cartCount)"
                        : "Submit request",
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 15.5,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          const Center(
            child: Text(
              "Pending until Property accepts · Max 30-day window",
              textAlign: TextAlign.center,
              style: TextStyle(color: _muted, fontSize: 11.5),
            ),
          ),
          const SizedBox(height: 4),
          Center(
            child: TextButton(
              onPressed: _busy ? null : () => Navigator.maybePop(context),
              child: const Text(
                "Cancel",
                style: TextStyle(
                  color: Color(0xFF94A3B8),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuccess(double topInset) {
    final r = _result;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _pageHeader(
            title: "Request sent",
            icon: Icons.mark_email_read_outlined,
          ),
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF3C7),
              borderRadius: BorderRadius.circular(999),
            ),
            child: const Text(
              "Pending approval",
              style: TextStyle(
                color: Color(0xFFB45309),
                fontWeight: FontWeight.w800,
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            r?.message ?? "Your request was submitted.",
            style: const TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.3,
              color: _ink,
              height: 1.2,
            ),
          ),
          if ((r?.slipNo ?? "").isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _blueSoft,
                borderRadius: BorderRadius.circular(_radiusSm),
              ),
              child: Row(
                children: [
                  const Icon(Icons.tag_rounded, color: _blue, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      "Reference #${r!.slipNo}",
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: _blue,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(_radius),
              border: Border.all(color: _border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (r?.borrowFrom != null)
                  _successMeta("Borrow from", r!.borrowFrom!),
                if (r?.expectedReturn != null) ...[
                  const SizedBox(height: 10),
                  _successMeta("Return by", r!.expectedReturn!),
                ],
                if ((r?.nextStep ?? "").isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Divider(height: 1, color: _border),
                  const SizedBox(height: 12),
                  Text(
                    r!.nextStep,
                    style: const TextStyle(
                      color: _ink,
                      height: 1.45,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 28),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton(
              onPressed: () => Navigator.maybePop(context),
              style: FilledButton.styleFrom(
                backgroundColor: _blue,
                foregroundColor: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              child: const Text(
                "Done",
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15.5),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            height: 48,
            child: OutlinedButton(
              onPressed: () {
                setState(() {
                  _phase = _BorrowPhase.pin;
                  showForgotPin = false;
                  gateMessage =
                      "Verify your PIN to check status or submit another request.";
                  gateMessageTone = _GateTone.info;
                });
              },
              style: OutlinedButton.styleFrom(
                foregroundColor: _blue,
                side: const BorderSide(color: Color(0xFFC7D2FE)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              child: const Text(
                "Check status / new request",
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _successMeta(String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: _muted,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w700,
            color: _ink,
          ),
        ),
      ],
    );
  }

  Widget _buildStatus(double topInset) {
    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 0),
          child: _pageHeader(
            title: "Borrow status",
            icon: Icons.receipt_long_rounded,
            onSecondary: _busy
                ? null
                : () => setState(() {
                      _phase = _BorrowPhase.form;
                      _error = null;
                    }),
            secondaryIcon: Icons.add_rounded,
            secondaryTooltip: "New request",
          ),
        ),
        if (_busy)
          const Expanded(child: Center(child: CircularProgressIndicator()))
        else if (_slips.isEmpty)
          const Expanded(
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text(
                  "No online borrow slips yet.",
                  style: TextStyle(color: _muted, fontSize: 14),
                ),
              ),
            ),
          )
        else
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadStatus,
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                itemCount: _slips.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, i) {
                  final s = _slips[i];
                  final color = _statusColor(s.status);
                  return Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(_radius),
                      border: Border.all(color: _border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                s.slipNo.isEmpty ? "Slip" : s.slipNo,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 15,
                                  color: _ink,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                s.statusLabel,
                                style: TextStyle(
                                  color: color,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (s.borrowFrom != null)
                          Text(
                            "From ${s.borrowFrom}",
                            style: const TextStyle(color: _muted, fontSize: 13),
                          ),
                        if (s.expectedReturn != null)
                          Text(
                            "Return ${s.expectedReturn}",
                            style: const TextStyle(color: _muted, fontSize: 13),
                          ),
                        const SizedBox(height: 8),
                        Text(
                          s.items.map((it) => "${it.name} ×${it.qty}").join(" · "),
                          style: const TextStyle(
                            color: _ink,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if ((s.denialReason ?? "").isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            "Denied: ${s.denialReason}",
                            style: const TextStyle(
                              color: Color(0xFFDC2626),
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
      ],
    );
  }
}

class _CautionBanner extends StatelessWidget {
  final BorrowCaution caution;

  const _CautionBanner({required this.caution});

  @override
  Widget build(BuildContext context) {
    final lines = <String>[
      if (caution.overdue > 0)
        "${caution.overdue} overdue item${caution.overdue == 1 ? '' : 's'}",
      if (caution.borrowedItems.isNotEmpty)
        "${caution.borrowedItems.length} still borrowed",
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFFED7AA)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            color: Color(0xFFEA580C),
            size: 20,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  "You can still submit",
                  style: TextStyle(
                    color: Color(0xFF9A3412),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  "Open loans: ${lines.join(' · ')}",
                  style: const TextStyle(
                    color: Color(0xFF9A3412),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _DateTimeChip extends StatelessWidget {
  final String title;
  final String day;
  final String time;
  final VoidCallback onDay;
  final VoidCallback onTime;

  const _DateTimeChip({
    required this.title,
    required this.day,
    required this.time,
    required this.onDay,
    required this.onTime,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: Color(0xFF64748B),
            ),
          ),
          const SizedBox(height: 8),
          Material(
            color: const Color(0xFFF3F6FF),
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              onTap: onDay,
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(
                  children: [
                    const Icon(
                      Icons.calendar_today_rounded,
                      size: 14,
                      color: Color(0xFF0025CC),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        day,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5,
                          color: Color(0xFF0F172A),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Material(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              onTap: onTime,
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                child: Row(
                  children: [
                    const Icon(
                      Icons.schedule_rounded,
                      size: 14,
                      color: Color(0xFF0025CC),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        time,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                          color: Color(0xFF0025CC),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CatalogTile extends StatelessWidget {
  final BorrowCatalogItem item;
  final int inCart;
  final VoidCallback? onAdd;

  const _CatalogTile({
    required this.item,
    required this.inCart,
    this.onAdd,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: const Color(0xFFF3F6FF),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(
              Icons.devices_other_rounded,
              size: 18,
              color: Color(0xFF0025CC),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F172A),
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (item.room.isNotEmpty) item.room,
                    if (item.assetTag.isNotEmpty) item.assetTag,
                    if (item.serial.isNotEmpty) "S/N ${item.serial}",
                    "${item.available} available",
                    if (item.pending > 0) "${item.pending} pending",
                  ].join(" · "),
                  style: const TextStyle(
                    color: Color(0xFF64748B),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          if (inCart > 0)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: const Color(0xFFEEF2FF),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  "×$inCart",
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                    color: Color(0xFF0025CC),
                  ),
                ),
              ),
            ),
          IconButton(
            onPressed: onAdd,
            icon: Icon(
              Icons.add_circle_rounded,
              color: onAdd == null
                  ? const Color(0xFFCBD5E1)
                  : const Color(0xFF0025CC),
            ),
          ),
        ],
      ),
    );
  }
}

class _CartRow extends StatelessWidget {
  final BorrowCatalogItem item;
  final int qty;
  final VoidCallback onMinus;
  final VoidCallback onPlus;

  const _CartRow({
    required this.item,
    required this.qty,
    required this.onMinus,
    required this.onPlus,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F172A),
                    fontSize: 13.5,
                  ),
                ),
                if (item.room.isNotEmpty)
                  Text(
                    item.room,
                    style: const TextStyle(
                      color: Color(0xFF64748B),
                      fontSize: 11.5,
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            onPressed: onMinus,
            icon: const Icon(Icons.remove_circle_outline_rounded),
            color: const Color(0xFF64748B),
            visualDensity: VisualDensity.compact,
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 28),
            child: Text(
              "$qty",
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                color: Color(0xFF0F172A),
              ),
            ),
          ),
          IconButton(
            onPressed: qty < item.available ? onPlus : null,
            icon: const Icon(Icons.add_circle_outline_rounded),
            color: const Color(0xFF0025CC),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}
