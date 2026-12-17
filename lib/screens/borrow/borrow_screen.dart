import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/borrowing.dart';
import '../../services/api_service.dart';
import '../../utils/api_errors.dart';
import '../../utils/date_formatters.dart';
import '../../utils/input_limits.dart';
import '../home/home_screen.dart';
import '../qr/qr_scanner_screen.dart';

/// Public landing borrow flow (web teacher-borrow parity):
/// PIN → request form (catalog, schedule 9–5, location, purpose) → success / status.
class BorrowScreen extends StatefulWidget {
  final String? preVerifiedEmployeeId;
  final String? preVerifiedName;

  const BorrowScreen({
    super.key,
    this.preVerifiedEmployeeId,
    this.preVerifiedName,
  });

  @override
  State<BorrowScreen> createState() => _BorrowScreenState();
}

enum _BorrowPhase { loading, pin, blocked, form, success, status }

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
  final _urgentPurpose = TextEditingController();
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
  BorrowBlockStatus _blockStatus = const BorrowBlockStatus();
  bool _overdueRestricted = false;
  bool get _isOverdueRestricted =>
      !_blockStatus.hasActivePass &&
      (_overdueRestricted || _caution.overdue > 0);
  Timer? _passTimer;
  DateTime? _passEndsAt;
  Duration _passRemaining = Duration.zero;
  bool _showBlockedDetails = true;
  bool _submittingUrgent = false;
  String? _urgentError;
  String? _urgentSuccess;
  List<BorrowCatalogItem> _catalog = const [];
  List<BorrowUpcomingReservation> _upcomingReservations = const [];
  bool _showUpcomingReservations = false;
  String _statusFilter = "All";
  final Map<int, int> _cart = {};
  /// Maps primary cart item ID → room-grouped set of same-kind units.
  final Map<int, BorrowSetSelection> _cartSets = {};
  /// Collapsible "Equipment to borrow" list (report-style cart).
  bool _showCart = false;
  /// Find equipment (room filter + search + list); user-controlled.
  bool _showCatalog = true;
  /// Schedule stays open by default; user can collapse anytime.
  bool _showSchedule = true;
  String _roomFilter = "";
  final ScrollController _catalogScroll = ScrollController();
  bool _catalogAtEnd = false;

  DateTime _claimDate = DateTime.now();
  TimeOfDay _claimTime = const TimeOfDay(hour: 9, minute: 0);
  DateTime _returnDate = DateTime.now();
  TimeOfDay _returnTime = const TimeOfDay(hour: 17, minute: 0);

  BorrowSubmitResult? _result;
  List<BorrowSlip> _slips = const [];

  /// Snapshot of the just-submitted request so the confirmation screen
  /// always shows full details (date + time, location, purpose, items).
  DateTime? _submittedClaimAt;
  DateTime? _submittedReturnAt;
  String _submittedLocation = "";
  String _submittedPurpose = "";
  List<BorrowSlipItem> _submittedItems = const [];

  /// Non-null when the borrower is editing an existing Pending slip.
  String? _editingSlipNo;
  Map<int, int> _editingOriginalCart = const {};
  Map<int, BorrowSlipItem> _editingItemMeta = const {};
  bool _cancellingSlip = false;

  /// Persisted per-slip cache of location & purpose so Edit Request never
  /// resets what the borrower typed even if `/status` omits those fields.
  static const _slipTextCachePref = "borrow_slip_text_cache_v1";
  final Map<String, ({String location, String purpose})> _slipTextCache = {};

  bool get _isEditingSlip => _editingSlipNo != null;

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

  /// True when launched from the unified EmployeePortalScreen after PIN verify.
  bool get _isManagedByPortal => widget.preVerifiedEmployeeId != null;

  @override
  void initState() {
    super.initState();
    _pinFocus.addListener(() {
      if (mounted) setState(() {});
    });
    _catalogScroll.addListener(() => _syncCatalogScrollHint());
    unawaited(_loadSlipTextCache());

    if (_isManagedByPortal &&
        _api.hasReporterToken &&
        !_api.reporterTokenExpired) {
      _employeeId.text = widget.preVerifiedEmployeeId!.trim();
      _phase = _BorrowPhase.loading;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadBootstrap(afterPin: false);
      });
    }
  }

  void _syncCatalogScrollHint([ScrollMetrics? metrics]) {
    if (!mounted) return;
    final m = metrics ??
        (_catalogScroll.hasClients ? _catalogScroll.position : null);
    if (m == null) return;
    // Hide once the last row is in view (not only at exact max offset).
    final atEnd = m.maxScrollExtent <= 0 || m.extentAfter <= 56;
    if (atEnd != _catalogAtEnd) {
      setState(() => _catalogAtEnd = atEnd);
    }
  }

  void _resetCatalogScrollHint() {
    _catalogAtEnd = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_catalogScroll.hasClients) {
        _catalogScroll.jumpTo(0);
      }
      _syncCatalogScrollHint();
    });
  }

  Future<void> _openRoomPicker() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final rooms = _roomOptions;
    if (rooms.isEmpty) return;

    final roomCounts = <String, int>{};
    var totalAvailable = 0;
    for (final item in _catalog) {
      if (item.available <= 0) continue;
      final room = item.room.trim();
      if (room.isEmpty) continue;
      roomCounts[room] = (roomCounts[room] ?? 0) + 1;
      totalAvailable += 1;
    }

    final selected = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return _RoomPickerSheet(
          rooms: rooms,
          current: _roomFilter,
          roomCounts: roomCounts,
          totalAvailable: totalAvailable,
        );
      },
    );

    if (!mounted || selected == null) return;
    setState(() {
      _roomFilter = selected;
      _resetCatalogScrollHint();
    });
  }

  @override
  void dispose() {
    _stopPassTimer();
    _catalogScroll.dispose();
    _employeeId.dispose();
    _pin.dispose();
    _forgotId.dispose();
    _search.dispose();
    _location.dispose();
    _purpose.dispose();
    _urgentPurpose.dispose();
    _pinFocus.dispose();
    _pinShake.dispose();
    if (!_isManagedByPortal) {
      _api.clearReporterToken();
    }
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
      if (mounted &&
          _pendingStatusAfterPin &&
          _phase != _BorrowPhase.pin) {
        _pendingStatusAfterPin = false;
        await _loadStatus();
      }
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
      _handlePinRequired(
        data["message"]?.toString() ??
            "Your verification expired. Enter your employee ID and PIN again.",
      );
      return;
    }

    if (data["success"] != true) {
      final message = ApiErrors.failureMessage(
        data,
        fallback: "Could not load borrowable equipment.",
      );
      if (_isManagedByPortal && _phase == _BorrowPhase.loading) {
        setState(() {
          _busy = false;
          isVerifyingPin = false;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(behavior: SnackBarBehavior.floating, content: Text(message)),
        );
        _popToChoiceHub();
        return;
      }
      // Refresh from the blocked screen ("Check approval status"): the gate
      // message isn't visible there.
      if (!afterPin && _phase != _BorrowPhase.pin) {
        setState(() {
          _busy = false;
          isVerifyingPin = false;
        });
        _notify(message);
        return;
      }
      setState(() {
        _busy = false;
        isVerifyingPin = false;
        if (afterPin) _phase = _BorrowPhase.pin;
        gateMessage = message;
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
    final upcoming = (data["upcoming_reservations"] is List)
        ? (data["upcoming_reservations"] as List)
            .whereType<Map>()
            .map(
              (e) => BorrowUpcomingReservation.fromJson(
                Map<String, dynamic>.from(e),
              ),
            )
            .toList()
        : <BorrowUpcomingReservation>[];

    final claimAt = _earliestClaimAt();

    // Drop cart lines that are gone or no longer available after re-verify.
    final freshById = {for (final e in equipment) e.id: e};
    final removedNames = <String>[];
    for (final id in _cart.keys.toList()) {
      final fresh = freshById[id];
      if (fresh == null || fresh.available <= 0) {
        removedNames.add(_cartItemName(id));
        _cart.remove(id);
      }
    }

    final blockStatus = BorrowBlockStatus.fromJson(
      data["block_status"] is Map
          ? Map<String, dynamic>.from(data["block_status"] as Map)
          : null,
    );

    setState(() {
      _busy = false;
      isVerifyingPin = false;
      _blockStatus = blockStatus;
      _syncPassTimer(blockStatus);
      _urgentError = null;
      _phase = blockStatus.isRestricted
          ? _BorrowPhase.blocked
          : _BorrowPhase.form;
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
      _overdueRestricted = data["overdue_restricted"] == true;
      _catalog = equipment;
      _upcomingReservations = upcoming;
      if (_roomFilter.isNotEmpty &&
          !equipment.any((e) => e.room == _roomFilter)) {
        _roomFilter = "";
      }
      // First load: claim at the next open slot, return the following day at
      // 5:00 PM. On re-verify keep the user's schedule, only re-check it.
      if (!_scheduleInitialized) {
        _scheduleInitialized = true;
        _claimDate = DateTime(claimAt.year, claimAt.month, claimAt.day);
        _claimTime = TimeOfDay.fromDateTime(claimAt);
        _returnDate = _claimDate.add(const Duration(days: 1));
        _returnTime = const TimeOfDay(hour: 17, minute: 0);
      }
      _clampSchedule();
      _pin.clear();
      _error = removedNames.isEmpty
          ? null
          : "${_joinNames(removedNames)} "
              "${removedNames.length == 1 ? "is" : "are"} no longer available "
              "and ${removedNames.length == 1 ? "was" : "were"} removed from your list.";
    });
  }

  bool _scheduleInitialized = false;

  /// Re-verify for "check status" should land on the status screen.
  bool _pendingStatusAfterPin = false;

  /// True when the user opened Borrow Status directly from the post-submit
  /// "Request sent" screen so Back returns to the Employee Portal Choice Hub.
  bool _statusOpenedFromSuccess = false;

  String _cartItemName(int id) {
    for (final e in _catalog) {
      if (e.id == id) {
        final room = e.room.trim();
        return room.isEmpty ? e.name : "${e.name} ($room)";
      }
    }
    return "Equipment #$id";
  }

  String _joinNames(List<String> names) {
    if (names.length <= 1) return names.join();
    if (names.length == 2) return "${names[0]} and ${names[1]}";
    return "${names.sublist(0, names.length - 1).join(", ")} and ${names.last}";
  }

  /// Shows [message] where the user can see it: inline on the form, as a
  /// SnackBar on the blocked / status / success screens.
  void _notify(String message) {
    if (!mounted) return;
    if (_phase == _BorrowPhase.form) {
      setState(() => _error = message);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(behavior: SnackBarBehavior.floating, content: Text(message)),
    );
  }

  Future<void> _loadStatus() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    // Status needs an active PIN session — re-verify if we cleared after submit.
    if (!_api.hasReporterToken) {
      _pendingStatusAfterPin = true;
      _handlePinRequired(
        "Verify your PIN again to check borrow status.",
        tone: _GateTone.info,
      );
      return;
    }

    final data = await _api.borrowStatus();
    if (!mounted) return;

    if (data["pin_required"] == true) {
      _pendingStatusAfterPin = true;
      _handlePinRequired(
        data["message"]?.toString() ??
            "Your verification expired. Enter your employee ID and PIN again.",
      );
      return;
    }

    if (data["success"] != true) {
      setState(() => _busy = false);
      _notify(data["message"]?.toString() ?? "Could not load status.");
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

  static const _minBorrowGap = Duration(minutes: 30);

  DateTime _roundUpToSlot(DateTime t) {
    final partial = t.second > 0 || t.millisecond > 0 || t.microsecond > 0;
    final mins = t.hour * 60 + t.minute + (partial ? 1 : 0);
    final rounded = ((mins + 29) ~/ 30) * 30;
    return DateTime(t.year, t.month, t.day).add(Duration(minutes: rounded));
  }

  /// Snaps a slot-aligned time into office hours (9:00 AM – 5:00 PM),
  /// rolling to 9:00 AM the next day when it falls after closing.
  DateTime _toOfficeHours(DateTime t) {
    final mins = t.hour * 60 + t.minute;
    if (mins < 9 * 60) return DateTime(t.year, t.month, t.day, 9);
    if (mins > 17 * 60) return DateTime(t.year, t.month, t.day + 1, 9);
    return t;
  }

  DateTime _earliestClaimAt() =>
      _toOfficeHours(_roundUpToSlot(DateTime.now()));

  DateTime _minReturnAt(DateTime claimAt) =>
      _toOfficeHours(_roundUpToSlot(claimAt.add(_minBorrowGap)));

  /// Keeps claim at or after the earliest slot and return ≥ claim + 30 minutes.
  /// Call inside setState.
  void _clampSchedule() {
    final earliest = _earliestClaimAt();
    var claimAt = _combine(_claimDate, _claimTime);
    if (claimAt.isBefore(earliest)) {
      claimAt = earliest;
      _claimDate = DateTime(earliest.year, earliest.month, earliest.day);
      _claimTime = TimeOfDay.fromDateTime(earliest);
    }
    final minReturn = _minReturnAt(claimAt);
    if (_combine(_returnDate, _returnTime).isBefore(minReturn)) {
      _returnDate = DateTime(minReturn.year, minReturn.month, minReturn.day);
      _returnTime = TimeOfDay.fromDateTime(minReturn);
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (_cart.isEmpty) {
      setState(() => _error = "Add at least one equipment to borrow.");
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

    final claimAt = _combine(_claimDate, _claimTime);
    final returnAt = _combine(_returnDate, _returnTime);
    if (claimAt.isBefore(_earliestClaimAt())) {
      setState(() {
        _clampSchedule();
        _error = "Claim time has already passed. Pick a later slot.";
      });
      return;
    }
    if (returnAt.isBefore(_minReturnAt(claimAt))) {
      setState(() {
        _clampSchedule();
        _error = "Return must be at least 30 minutes after the claim time.";
      });
      return;
    }
    if (returnAt.isAfter(claimAt.add(const Duration(days: 30)))) {
      setState(
        () => _error =
            "Expected return cannot be more than 30 days after the borrow date.",
      );
      return;
    }

    // Enforce automatic restriction while the borrower has overdue equipment
    // (unless an Admin Urgent Borrow Pass is active or editing an existing slip).
    if (_isOverdueRestricted && !_isEditingSlip) {
      setState(() {
        _error =
            "Borrowing is restricted while you have ${_caution.overdue} overdue item"
            "${_caution.overdue == 1 ? '' : 's'}. Return overdue items first to restore borrowing access.";
      });
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();

    final confirmed = await _confirmSubmitBorrow(
      claimAt: claimAt,
      returnAt: returnAt,
      location: location,
      purpose: purpose,
    );
    if (!mounted || confirmed != true) return;

    setState(() {
      _busy = true;
      _error = null;
    });

    _showSubmittingDialog();
    try {
      await _sendBorrow(
        claimAt: claimAt,
        returnAt: returnAt,
        location: location,
        purpose: purpose,
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = "Could not submit borrow request. Please try again.";
        });
      }
    } finally {
      _closeSubmittingDialog();
    }
  }

  Future<bool?> _confirmSubmitBorrow({
    required DateTime claimAt,
    required DateTime returnAt,
    required String location,
    required String purpose,
  }) {
    final editingSlip = _editingSlipNo;
    final totalUnits = _cart.values.fold<int>(0, (sum, q) => sum + q);
    final lineCount = _cart.length;
    final itemSummary = totalUnits == lineCount
        ? "$totalUnits item${totalUnits == 1 ? '' : 's'}"
        : "$totalUnits unit${totalUnits == 1 ? '' : 's'} ($lineCount item${lineCount == 1 ? '' : 's'})";
    final claimText = _formatDateTimeValue(claimAt);
    final returnText = _formatDateTimeValue(returnAt);

    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0x660F172A),
      builder: (dialogContext) {
        return Dialog(
          backgroundColor: Colors.white,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(horizontal: 28),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_radius),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: const BoxDecoration(
                    color: Color(0xFFEFF6FF),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    Icons.send_rounded,
                    color: _blue,
                    size: 24,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  editingSlip != null
                      ? "Save changes to $editingSlip?"
                      : "Submit borrow request?",
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  editingSlip != null
                      ? "Please review your updated borrow details before saving."
                      : "Please review your request before sending it for approval.",
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: _muted,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: _border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _slipDetailRow(
                        Icons.inventory_2_outlined,
                        "Equipment",
                        itemSummary,
                      ),
                      const SizedBox(height: 6),
                      _slipDetailRow(
                        Icons.event_available_outlined,
                        "Claim",
                        claimText,
                      ),
                      const SizedBox(height: 6),
                      _slipDetailRow(
                        Icons.event_repeat_outlined,
                        "Return by",
                        returnText,
                      ),
                      const SizedBox(height: 6),
                      _slipDetailRow(
                        Icons.location_on_outlined,
                        "Location",
                        location,
                      ),
                      if (purpose.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        _slipDetailRow(
                          Icons.notes_rounded,
                          "Purpose",
                          purpose,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () =>
                            Navigator.of(dialogContext).pop(false),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _ink,
                          side: const BorderSide(color: Color(0xFFE2E8F0)),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(_radius),
                          ),
                          minimumSize: const Size.fromHeight(46),
                        ),
                        child: const Text(
                          "Cancel",
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.of(dialogContext).pop(true),
                        style: FilledButton.styleFrom(
                          backgroundColor: _blue,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(_radius),
                          ),
                          minimumSize: const Size.fromHeight(46),
                        ),
                        child: Text(
                          editingSlip != null ? "Save changes" : "Submit",
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Same id for retries of the same request, so a retry after a lost reply
  /// replays the first slip instead of creating a duplicate.
  String? _submissionId;
  String? _submissionSignature;

  String _submissionIdFor(String signature) {
    if (_submissionId == null || _submissionSignature != signature) {
      _submissionId = ApiErrors.newSubmissionId();
      _submissionSignature = signature;
    }
    return _submissionId!;
  }

  bool _submittingDialogOpen = false;

  void _showSubmittingDialog() {
    _submittingDialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PopScope(
          canPop: false,
          child: Dialog(
            backgroundColor: Colors.white,
            elevation: 0,
            insetPadding: const EdgeInsets.symmetric(horizontal: 36),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(_radius),
            ),
            child: const Padding(
              padding: EdgeInsets.fromLTRB(22, 30, 22, 28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 36,
                    height: 36,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      color: _blue,
                    ),
                  ),
                  SizedBox(height: 18),
                  Text(
                    "Submitting request...",
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 15,
                      color: _ink,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ).whenComplete(() => _submittingDialogOpen = false),
    );
  }

  void _closeSubmittingDialog() {
    if (!_submittingDialogOpen || !mounted) return;
    _submittingDialogOpen = false;
    Navigator.of(context, rootNavigator: true).pop();
  }

  Future<void> _sendBorrow({
    required DateTime claimAt,
    required DateTime returnAt,
    required String location,
    required String purpose,
  }) async {
    // Refresh catalog availability before submit (web searches live stock).
    final refreshed = await _refreshCatalogForSubmit();
    if (!mounted) return;
    if (!refreshed) {
      setState(() => _busy = false);
      return;
    }

    final items = <Map<String, dynamic>>[];
    for (final entry in _cart.entries) {
      final set = _cartSets[entry.key];
      if (set != null && set.units.length > 1) {
        var remaining = entry.value;
        for (final unit in set.units) {
          if (remaining <= 0) break;
          final take = unit.available > 0
              ? (remaining < unit.available ? remaining : unit.available)
              : 1;
          items.add({
            "equipment_id": unit.id,
            "quantity": take,
            "room_id": set.roomId,
            "equipment_name": set.name,
          });
          remaining -= take;
        }
      } else {
        items.add({"equipment_id": entry.key, "quantity": entry.value});
      }
    }
    if (items.isEmpty) {
      setState(() {
        _busy = false;
        _error =
            "No borrowable quantity left for your cart. Adjust items and try again.";
      });
      return;
    }

    final borrowIso = _isoLocal(claimAt);
    final returnIso = _isoLocal(returnAt);
    final borrowTimeLabel = DateFormat("h:mm a").format(claimAt);
    final returnTimeLabel = DateFormat("h:mm a").format(returnAt);
    final editingSlip = _editingSlipNo;
    final data = editingSlip != null
        ? await _api.updatePendingBorrow(
            slipNo: editingSlip,
            borrowDateIso: borrowIso,
            returnDateIso: returnIso,
            borrowTime: borrowTimeLabel,
            returnTime: returnTimeLabel,
            location: location,
            purpose: purpose,
            items: items,
          )
        : await _api.submitBorrow(
            submissionId: _submissionIdFor(
              "$borrowIso|$returnIso|$location|$purpose|"
              "${items.map((e) => e["equipment_id"]).join(",")}",
            ),
            borrowDateIso: borrowIso,
            returnDateIso: returnIso,
            borrowTime: borrowTimeLabel,
            returnTime: returnTimeLabel,
            location: location,
            purpose: purpose,
            items: items,
          );
    if (!mounted) return;

    if (data["pin_required"] == true) {
      _handlePinRequired(
        data["message"]?.toString() ??
            "Your verification expired. Enter your employee ID and PIN again.",
      );
      return;
    }

    if (editingSlip != null) {
      if (data["success"] != true) {
        final message = ApiErrors.failureMessage(
          data,
          fallback: "Could not update borrow request.",
        );
        if (data["status_code"] == 409) {
          _exitEditMode(returnToStatus: true);
          _notify(message);
          await _loadStatus();
          return;
        }
        setState(() {
          _busy = false;
          _error = message;
        });
        return;
      }

      final message = data["message"]?.toString().trim();
      unawaited(
        _saveSlipTextCache(
          editingSlip,
          location: location,
          purpose: purpose,
        ),
      );
      _exitEditMode(returnToStatus: true);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            (message != null && message.isNotEmpty)
                ? message
                : "Borrow request $editingSlip updated.",
          ),
        ),
      );
      await _loadStatus();
      return;
    }

    if (data["blocked"] == true) {
      final blockStatus = BorrowBlockStatus.fromJson(
        data["block_status"] is Map
            ? Map<String, dynamic>.from(data["block_status"] as Map)
            : null,
      );
      setState(() {
        _busy = false;
        _blockStatus = blockStatus;
        _stopPassTimer();
        _phase = _BorrowPhase.blocked;
        _error = null;
        _urgentError = data["message"]?.toString();
      });
      return;
    }

    if (data["overdue_restricted"] == true) {
      setState(() {
        _busy = false;
        _overdueRestricted = true;
        if (data["caution"] is Map) {
          _caution = BorrowCaution.fromJson(
            Map<String, dynamic>.from(data["caution"] as Map),
          );
        }
        _error = data["message"]?.toString() ??
            "Borrowing is restricted while you have overdue equipment. Return overdue items first.";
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

    final submittedSnapshot = _cart.entries.map((entry) {
      final match = _catalog.where((e) => e.id == entry.key);
      if (match.isNotEmpty) {
        final c = match.first;
        return BorrowSlipItem(
          equipmentId: c.id,
          name: c.name,
          qty: entry.value,
          assetTag: c.assetTag,
          serial: c.serial,
          room: c.room,
        );
      }
      return BorrowSlipItem(
        equipmentId: entry.key,
        name: _cartItemName(entry.key),
        qty: entry.value,
      );
    }).toList();

    final submitResult = BorrowSubmitResult.fromJson(data);
    if (submitResult.slipNo.trim().isNotEmpty) {
      unawaited(
        _saveSlipTextCache(
          submitResult.slipNo.trim(),
          location: location,
          purpose: purpose,
        ),
      );
    }
    _stopPassTimer();
    _submissionId = null;
    _scheduleInitialized = false;
    setState(() {
      _busy = false;
      _phase = _BorrowPhase.success;
      _result = submitResult;
      _submittedClaimAt = claimAt;
      _submittedReturnAt = returnAt;
      _submittedLocation = location;
      _submittedPurpose = purpose;
      _submittedItems = submittedSnapshot;
      _cart.clear();
      _cartSets.clear();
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
      _handlePinRequired(
        data["message"]?.toString() ??
            "Your verification expired. Enter your employee ID and PIN again.",
      );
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
    final upcoming = (data["upcoming_reservations"] is List)
        ? (data["upcoming_reservations"] as List)
            .whereType<Map>()
            .map(
              (e) => BorrowUpcomingReservation.fromJson(
                Map<String, dynamic>.from(e),
              ),
            )
            .toList()
        : <BorrowUpcomingReservation>[];

    final byId = {for (final e in equipment) e.id: e};
    final nextCart = <int, int>{};
    final removedNames = <String>[];

    for (final entry in _cart.entries) {
      final set = _cartSets[entry.key];
      if (set != null && set.units.length > 1) {
        final refreshedUnits = <BorrowCatalogItem>[];
        for (final u in set.units) {
          final f = byId[u.id];
          if (f != null && f.available > 0) {
            refreshedUnits.add(f);
          } else if (_editingOriginalCart.containsKey(u.id)) {
            refreshedUnits.add(u);
          }
        }
        if (refreshedUnits.isEmpty) {
          removedNames.add(set.name);
          continue;
        }
        final updatedSet = BorrowSetSelection(
          groupKey: set.groupKey,
          name: set.name,
          roomId: set.roomId,
          room: set.room,
          units: refreshedUnits,
          requestedQty: entry.value,
        );
        final maxQ = updatedSet.maxSelectable;
        final clamped = entry.value.clamp(1, maxQ);
        updatedSet.requestedQty = clamped;
        _cartSets[entry.key] = updatedSet;
        nextCart[entry.key] = clamped;
        continue;
      }

      final fresh = byId[entry.key];
      final heldBySlip = _editingOriginalCart[entry.key] ?? 0;
      if (fresh == null && heldBySlip > 0) {
        nextCart[entry.key] = entry.value;
        continue;
      }
      final effectiveAvailable = (fresh?.available ?? 0) + heldBySlip;
      if (fresh == null || effectiveAvailable <= 0) {
        removedNames.add(_cartItemName(entry.key));
        continue;
      }
      nextCart[entry.key] = entry.value.clamp(1, effectiveAvailable);
    }

    setState(() {
      _catalog = equipment;
      _upcomingReservations = upcoming;
      _cart
        ..clear()
        ..addAll(nextCart);
      if (data["caution"] is Map) {
        _caution = BorrowCaution.fromJson(
          Map<String, dynamic>.from(data["caution"] as Map),
        );
      }
      if (data.containsKey("overdue_restricted")) {
        _overdueRestricted = data["overdue_restricted"] == true;
      }
      if (removedNames.isNotEmpty) {
        _error = "${_joinNames(removedNames)} "
            "${removedNames.length == 1 ? "is" : "are"} no longer available "
            "and ${removedNames.length == 1 ? "was" : "were"} removed. "
            "Review your list, then submit again.";
      }
    });

    // Don't send a smaller request than the user reviewed.
    return removedNames.isEmpty;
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
    final cartGroupKeys = <String>{
      for (final entry in _cartSets.entries)
        if (_cart.containsKey(entry.key)) entry.value.groupKey,
    };
    final seenGroups = <String>{};
    final out = <BorrowCatalogItem>[];
    for (final e in _catalog) {
      if (e.available <= 0) continue;
      if (_cart.containsKey(e.id)) continue;
      final gKey = BorrowSetSelection.keyFor(e.roomId, e.name);
      if (cartGroupKeys.contains(gKey)) continue;
      if (_roomFilter.isNotEmpty && e.room != _roomFilter) continue;
      if (q.isNotEmpty &&
          !e.name.toLowerCase().contains(q) &&
          !e.room.toLowerCase().contains(q) &&
          !e.assetTag.toLowerCase().contains(q) &&
          !e.serial.toLowerCase().contains(q) &&
          !e.brand.toLowerCase().contains(q) &&
          !e.model.toLowerCase().contains(q)) {
        continue;
      }
      if (!seenGroups.add(gKey)) continue;
      out.add(e);
    }
    return out;
  }

  void _stopPassTimer() {
    _passTimer?.cancel();
    _passTimer = null;
    _passEndsAt = null;
    _passRemaining = Duration.zero;
  }

  void _syncPassTimer(BorrowBlockStatus status) {
    _passTimer?.cancel();
    _passTimer = null;
    if (!status.blocked || !status.hasActivePass) {
      _passEndsAt = null;
      _passRemaining = Duration.zero;
      return;
    }

    final now = DateTime.now();
    final expiresRaw = status.passExpiresAt ?? "";
    final parsed = expiresRaw.isNotEmpty
        ? DateTime.tryParse(expiresRaw)?.toLocal()
        : null;

    // Prefer exact server ISO expiry (matches web without HTTP latency drift),
    // falling back to server remaining seconds if the device clock is skewed.
    final DateTime target;
    if (parsed != null && parsed.isAfter(now)) {
      final isoSecs = parsed.difference(now).inSeconds;
      final serverSecs = status.passRemainingSeconds;
      if (serverSecs > 0 && (isoSecs - serverSecs).abs() > 10) {
        target = now.add(Duration(seconds: serverSecs));
      } else {
        target = parsed;
      }
    } else if (status.passRemainingSeconds > 0) {
      target = now.add(Duration(seconds: status.passRemainingSeconds));
    } else {
      target = now.add(
        Duration(
          minutes: status.passRemainingMinutes > 0
              ? status.passRemainingMinutes
              : 1,
        ),
      );
    }

    _passEndsAt = target;
    _passRemaining = target.difference(now);

    _passTimer = Timer.periodic(const Duration(milliseconds: 250), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      final end = _passEndsAt;
      if (end == null) {
        timer.cancel();
        return;
      }
      final left = end.difference(DateTime.now());
      if (left <= Duration.zero) {
        timer.cancel();
        _passTimer = null;
        setState(() {
          _passRemaining = Duration.zero;
          _blockStatus = BorrowBlockStatus(
            blocked: _blockStatus.blocked,
            blockId: _blockStatus.blockId,
            reason: _blockStatus.reason,
            blockedAt: _blockStatus.blockedAt,
            hasActivePass: false,
          );
          if (_phase == _BorrowPhase.form) {
            _phase = _BorrowPhase.blocked;
            _urgentError =
                "Your 1-hour urgent borrow pass has expired. Submit a new urgent request if you still need to borrow.";
          }
        });
        return;
      }
      if (left.inSeconds != _passRemaining.inSeconds) {
        setState(() => _passRemaining = left);
      }
    });
  }

  String _formatPassCountdown() {
    final totalSecs = _passRemaining.inSeconds;
    if (totalSecs <= 0) {
      return "${_blockStatus.passRemainingMinutes} min left";
    }
    final hours = totalSecs ~/ 3600;
    final mins = (totalSecs % 3600) ~/ 60;
    final secs = totalSecs % 60;
    final mm = mins.toString().padLeft(2, "0");
    final ss = secs.toString().padLeft(2, "0");
    if (hours > 0) {
      return "${hours}h ${mm}m ${ss}s left";
    }
    return "$mm:$ss left";
  }

  void _clearFromCart(int id) {
    setState(() {
      _cart.remove(id);
      _cartSets.remove(id);
    });
  }

  Future<void> _showEquipmentDetails(
    BorrowCatalogItem item, {
    required bool inCart,
  }) async {
    HapticFeedback.mediumImpact();
    final assetTag = item.assetTag.trim();
    final serial = item.serial.trim();
    final brand = item.brand.trim();
    final model = item.model.trim();
    final room = item.room.trim();

    Widget detailRow(String label, String value, {bool monospace = false}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 112,
              child: Text(
                label,
                style: const TextStyle(
                  color: _muted,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                value,
                style: TextStyle(
                  color: _ink,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  fontFamily: monospace ? "monospace" : null,
                  height: 1.3,
                ),
              ),
            ),
          ],
        ),
      );
    }

    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: Colors.white,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: _blue.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.inventory_2_outlined,
                        color: _blue,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.name,
                            style: const TextStyle(
                              color: _ink,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              height: 1.25,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: inCart
                                      ? _blue.withValues(alpha: 0.1)
                                      : const Color(0xFFECFDF5),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  inCart ? "In borrow list" : "Available",
                                  style: TextStyle(
                                    color: inCart
                                        ? _blue
                                        : const Color(0xFF047857),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              if (item.pending > 0)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFFFFBEB),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    "${item.pending} pending",
                                    style: const TextStyle(
                                      color: Color(0xFFB45309),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      icon: const Icon(Icons.close_rounded, size: 20),
                      color: _muted,
                      visualDensity: VisualDensity.compact,
                      tooltip: "Close",
                    ),
                  ],
                ),
                if (assetTag.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: _border),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.qr_code_2_rounded,
                          size: 18,
                          color: _blue,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                "UNIQUE ASSET TAG",
                                style: TextStyle(
                                  color: _muted,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.6,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                assetTag,
                                style: const TextStyle(
                                  color: _ink,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w800,
                                  fontFamily: "monospace",
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                const Divider(height: 1, color: _border),
                const SizedBox(height: 6),
                detailRow(
                  "Asset tag",
                  assetTag.isNotEmpty ? assetTag : "Not assigned",
                  monospace: assetTag.isNotEmpty,
                ),
                detailRow(
                  "Serial number",
                  serial.isNotEmpty ? serial : "—",
                  monospace: serial.isNotEmpty,
                ),
                detailRow("Brand", brand.isNotEmpty ? brand : "—"),
                detailRow("Model", model.isNotEmpty ? model : "—"),
                detailRow("Room", room.isNotEmpty ? room : "—"),
                detailRow("Tracking", "Individual (Qty 1)"),
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(ctx).pop(),
                      child: const Text("Close"),
                    ),
                    const SizedBox(width: 8),
                    if (inCart)
                      FilledButton.icon(
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          _clearFromCart(item.id);
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFBE123C),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: const Icon(Icons.delete_outline_rounded, size: 17),
                        label: const Text("Remove"),
                      )
                    else
                      FilledButton.icon(
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          final err = _addToCart(item, announce: true);
                          if (err != null && mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                behavior: SnackBarBehavior.floating,
                                content: Text(err),
                              ),
                            );
                          }
                        },
                        style: FilledButton.styleFrom(
                          backgroundColor: _blue,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: const Icon(Icons.add_rounded, size: 17),
                        label: const Text("Add to list"),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  int _availableCountForGroup(BorrowCatalogItem item) {
    final targetName = item.name.trim().toLowerCase();
    var total = 0;
    for (final e in _catalog) {
      if (e.available <= 0) continue;
      final sameRoom = item.roomId > 0
          ? e.roomId == item.roomId
          : e.room.trim().toLowerCase() == item.room.trim().toLowerCase();
      if (!sameRoom) continue;
      if (e.name.trim().toLowerCase() != targetName) continue;
      total += e.available;
    }
    return total > 0 ? total : (item.available > 0 ? item.available : 1);
  }

  /// Collects all available units of the same kind in the same room into a set.
  List<BorrowCatalogItem> _sameKindInRoom(
    BorrowCatalogItem primary, {
    List<BorrowCatalogItem> extra = const [],
  }) {
    final targetName = primary.name.trim().toLowerCase();
    final seen = <int>{primary.id};
    final units = <BorrowCatalogItem>[primary];

    void addIfMatch(BorrowCatalogItem candidate) {
      if (seen.contains(candidate.id)) return;
      if (candidate.available <= 0) return;
      final sameRoom = primary.roomId > 0
          ? candidate.roomId == primary.roomId
          : candidate.room.trim().toLowerCase() ==
              primary.room.trim().toLowerCase();
      if (!sameRoom) return;
      if (candidate.name.trim().toLowerCase() != targetName) return;
      seen.add(candidate.id);
      units.add(candidate);
    }

    for (final e in extra) {
      addIfMatch(e);
    }
    for (final e in _catalog) {
      addIfMatch(e);
    }
    return units;
  }

  /// Returns null on success, otherwise a short user-facing reason.
  String? _addToCart(
    BorrowCatalogItem item, {
    bool announce = false,
    List<BorrowCatalogItem> extraSiblings = const [],
  }) {
    if (item.available <= 0) {
      return "${item.name} is not available right now.";
    }
    final groupKey = BorrowSetSelection.keyFor(item.roomId, item.name);
    final units = _sameKindInRoom(item, extra: extraSiblings);

    // Check if a set for this same kind in this room is already in the cart.
    int? existingKey;
    for (final entry in _cartSets.entries) {
      if (entry.value.groupKey == groupKey && _cart.containsKey(entry.key)) {
        existingKey = entry.key;
        break;
      }
    }

    final cartId = existingKey ?? item.id;
    final set = BorrowSetSelection(
      groupKey: groupKey,
      name: item.name,
      roomId: item.roomId,
      room: item.room,
      units: units,
    );
    final current = _cart[cartId] ?? 0;
    final maxQty = set.maxSelectable;
    if (current >= maxQty) {
      return "Maximum quantity reached for ${item.name}.";
    }

    final nextQty = current + 1;
    set.requestedQty = nextQty;
    setState(() {
      _cart[cartId] = nextQty;
      _cartSets[cartId] = set;
      _error = null;
    });
    if (announce && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            current == 0
                ? "${item.name} added to your request."
                : "${item.name} quantity updated to $nextQty.",
          ),
        ),
      );
    }
    return null;
  }

  int _maxQtyForCartItem(int id) {
    final set = _cartSets[id];
    if (set != null) {
      final cap = set.maxSelectable;
      final current = _cart[id] ?? 1;
      return cap >= current ? cap : current;
    }
    final match = _catalog.where((e) => e.id == id);
    final avail = match.isNotEmpty ? match.first.available : 0;
    final heldBySlip = _editingOriginalCart[id] ?? 0;
    final total = avail + heldBySlip;
    final current = _cart[id] ?? 1;
    return total >= current ? (total > 0 ? total : 1) : current;
  }

  void _updateCartQty(int id, int delta) {
    final current = _cart[id] ?? 0;
    if (current <= 0) return;
    final next = current + delta;
    if (next <= 0) {
      _clearFromCart(id);
      return;
    }
    final set = _cartSets[id];
    final maxQty = _maxQtyForCartItem(id);
    if (next > maxQty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            "Maximum quantity reached for ${set?.name ?? _cartItemName(id)}.",
          ),
        ),
      );
      return;
    }
    setState(() {
      _cart[id] = next;
      if (set != null) set.requestedQty = next;
      _error = null;
    });
  }

  Future<void> _promptCartQuantity(int id) async {
    final current = _cart[id] ?? 1;
    final maxQty = _maxQtyForCartItem(id);
    final set = _cartSets[id];
    final label = set?.name ?? _cartItemName(id);

    final chosen = await showDialog<int>(
      context: context,
      builder: (_) => _CartQuantityDialog(
        label: label,
        initialQty: current,
        maxQty: maxQty,
        decoration: _fieldDecoration(
          hintText: "Enter quantity (1–$maxQty)",
        ),
      ),
    );

    if (!mounted || chosen == null) return;
    setState(() {
      _cart[id] = chosen;
      if (set != null) set.requestedQty = chosen;
      _error = null;
    });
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
        _handlePinRequired(
          data["message"]?.toString() ??
              "Your verification expired. Enter your employee ID and PIN again.",
        );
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

    // Read optional same-kind room siblings returned by the backend.
    final rawSiblings = data["siblings"] ?? data["group_items"];
    final siblings = rawSiblings is List
        ? rawSiblings
            .whereType<Map>()
            .map((e) => BorrowCatalogItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <BorrowCatalogItem>[];

    final err = _addToCart(item, extraSiblings: siblings);
    if (err != null) return (error: err, name: item.name);
    return (error: null, name: item.name);
  }

  Future<void> _pickDay({required bool claim}) async {
    final initial = claim ? _claimDate : _returnDate;
    final firstAt = claim
        ? _earliestClaimAt()
        : _minReturnAt(_combine(_claimDate, _claimTime));
    final first = DateTime(firstAt.year, firstAt.month, firstAt.day);
    // Return is capped at 30 days after the claim (server rule).
    var last = claim
        ? DateTime.now().add(const Duration(days: 60))
        : DateTime(_claimDate.year, _claimDate.month, _claimDate.day + 30);
    if (last.isBefore(first)) last = first;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial.isBefore(first)
          ? first
          : (initial.isAfter(last) ? last : initial),
      firstDate: first,
      lastDate: last,
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (claim) {
        _claimDate = picked;
      } else {
        _returnDate = picked;
      }
      _clampSchedule();
    });
  }

  Future<void> _pickSlot({required bool claim}) async {
    final current = claim ? _claimTime : _returnTime;
    final day = claim ? _claimDate : _returnDate;
    final minAt = claim
        ? _earliestClaimAt()
        : _minReturnAt(_combine(_claimDate, _claimTime));
    bool slotAllowed(TimeOfDay slot) =>
        !_combine(day, slot).isBefore(minAt);
    final title = claim
        ? "Office hours · 9:00 AM – 5:00 PM"
        : "Office hours · at least 30 mins after claim";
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
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: _ink,
                  ),
                ),
              ),
              for (final slot in _officeSlots)
                ListTile(
                  enabled: slotAllowed(slot),
                  title: Text(
                    _fmtTime(slot),
                    style: slotAllowed(slot)
                        ? null
                        : const TextStyle(color: Color(0xFFCBD5E1)),
                  ),
                  trailing: slot.hour == current.hour &&
                          slot.minute == current.minute
                      ? const Icon(Icons.check_rounded, color: _blue)
                      : null,
                  onTap: slotAllowed(slot)
                      ? () => Navigator.pop(context, slot)
                      : null,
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
      } else {
        _returnTime = chosen;
      }
      _clampSchedule();
    });
  }

  String _fmtTime(TimeOfDay t) {
    final dt = DateTime(2000, 1, 1, t.hour, t.minute);
    return DateFormat("h:mm a").format(dt);
  }

  String _fmtDay(DateTime d) => DateFormat("MMM d, yyyy").format(d);

  Color _statusColor(String status) {
    switch (status.trim().toLowerCase()) {
      case "pending":
        return const Color(0xFFF59E0B);
      case "approved":
      case "ready for pickup":
        return const Color(0xFF4F46E5);
      case "released":
      case "borrowed":
        return _blue;
      case "overdue":
        return const Color(0xFFDC2626);
      case "returned":
      case "closed":
        return const Color(0xFF16A34A);
      case "denied":
      case "rejected":
        return const Color(0xFF64748B);
      case "cancelled":
      case "canceled":
        return const Color(0xFF94A3B8);
      default:
        return _muted;
    }
  }

  String _formatPeso(double amount) =>
      NumberFormat.currency(locale: "en_PH", symbol: "₱").format(amount);

  Future<void> _loadSlipTextCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_slipTextCachePref);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final loaded = <String, ({String location, String purpose})>{};
      for (final entry in decoded.entries) {
        final v = entry.value;
        if (v is Map) {
          loaded[entry.key.toString()] = (
            location: (v["location"] ?? "").toString().trim(),
            purpose: (v["purpose"] ?? "").toString().trim(),
          );
        }
      }
      if (!mounted) return;
      setState(() {
        _slipTextCache
          ..clear()
          ..addAll(loaded);
      });
    } catch (_) {}
  }

  Future<void> _saveSlipTextCache(
    String slipNo, {
    required String location,
    required String purpose,
  }) async {
    final key = slipNo.trim();
    if (key.isEmpty) return;
    _slipTextCache[key] = (
      location: location.trim(),
      purpose: purpose.trim(),
    );
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode({
        for (final e in _slipTextCache.entries)
          e.key: {"location": e.value.location, "purpose": e.value.purpose},
      });
      await prefs.setString(_slipTextCachePref, encoded);
    } catch (_) {}
  }

  void _startEditingSlip(BorrowSlip slip) {
    if (!slip.canEdit || slip.slipNo.trim().isEmpty) return;

    final nextCart = <int, int>{};
    final nextOriginalCart = <int, int>{};
    final nextMeta = <int, BorrowSlipItem>{};
    final nextSets = <int, BorrowSetSelection>{};

    // Group slip items by (room, name) so multi-unit requests become one
    // editable-quantity set backed by held units + live available room units.
    final groupedSlipItems = <String, List<BorrowSlipItem>>{};
    for (final item in slip.items) {
      final key =
          "${item.room.trim().toLowerCase()}|${item.name.trim().toLowerCase()}";
      groupedSlipItems.putIfAbsent(key, () => []).add(item);
    }

    for (final group in groupedSlipItems.values) {
      final heldUnits = <BorrowCatalogItem>[];
      var totalHeldQty = 0;

      for (final si in group) {
        final q = si.qty > 0 ? si.qty : 1;
        totalHeldQty += q;
        BorrowCatalogItem? catalogMatch;
        if (si.equipmentId > 0) {
          for (final c in _catalog) {
            if (c.id == si.equipmentId) {
              catalogMatch = c;
              break;
            }
          }
        } else {
          for (final c in _catalog) {
            final sameName =
                c.name.trim().toLowerCase() == si.name.trim().toLowerCase();
            final sameRoom = si.room.trim().isEmpty ||
                c.room.trim().toLowerCase() == si.room.trim().toLowerCase();
            if (sameName && sameRoom && !heldUnits.any((u) => u.id == c.id)) {
              catalogMatch = c;
              break;
            }
          }
        }

        final unitId = si.equipmentId > 0
            ? si.equipmentId
            : (catalogMatch?.id ?? 0);
        if (unitId <= 0) continue;

        nextOriginalCart[unitId] = (nextOriginalCart[unitId] ?? 0) + q;
        nextMeta[unitId] = si;

        final heldItem = catalogMatch != null
            ? BorrowCatalogItem(
                id: catalogMatch.id,
                name: catalogMatch.name,
                room: catalogMatch.room,
                roomId: catalogMatch.roomId,
                assetTag: catalogMatch.assetTag,
                serial: catalogMatch.serial,
                brand: catalogMatch.brand,
                model: catalogMatch.model,
                tracking: catalogMatch.tracking,
                stock: catalogMatch.stock,
                available: catalogMatch.available + q,
                pending: catalogMatch.pending,
              )
            : BorrowCatalogItem(
                id: unitId,
                name: si.name,
                room: si.room,
                roomId: 0,
                assetTag: si.assetTag,
                serial: si.serial,
                tracking: "Individual",
                stock: q,
                available: q,
                pending: 0,
              );
        heldUnits.add(heldItem);
      }

      if (heldUnits.isEmpty) continue;
      final primary = heldUnits.first;

      // Merge any additional currently-available same-kind units in the room.
      final seenIds = <int>{for (final u in heldUnits) u.id};
      final combinedUnits = <BorrowCatalogItem>[...heldUnits];
      final targetName = primary.name.trim().toLowerCase();
      for (final c in _catalog) {
        if (seenIds.contains(c.id)) continue;
        if (c.available <= 0) continue;
        final sameRoom = primary.roomId > 0
            ? c.roomId == primary.roomId
            : (primary.room.trim().isEmpty ||
                c.room.trim().toLowerCase() ==
                    primary.room.trim().toLowerCase());
        if (!sameRoom) continue;
        if (c.name.trim().toLowerCase() != targetName) continue;
        seenIds.add(c.id);
        combinedUnits.add(c);
      }

      final set = BorrowSetSelection(
        groupKey: BorrowSetSelection.keyFor(primary.roomId, primary.name),
        name: primary.name,
        roomId: primary.roomId,
        room: primary.room,
        units: combinedUnits,
        requestedQty: totalHeldQty,
      );
      nextCart[primary.id] = totalHeldQty;
      nextSets[primary.id] = set;
    }

    final parsedFrom = DateTime.tryParse(slip.borrowFromIso ?? "");
    final parsedReturn = DateTime.tryParse(slip.expectedReturnIso ?? "");
    final cached = _slipTextCache[slip.slipNo.trim()];
    final resolvedLocation = slip.location.isNotEmpty
        ? slip.location
        : (cached != null && cached.location.isNotEmpty
            ? cached.location
            : _location.text.trim());
    final resolvedPurpose = slip.purpose.isNotEmpty
        ? slip.purpose
        : (cached != null && cached.purpose.isNotEmpty
            ? cached.purpose
            : _purpose.text.trim());

    setState(() {
      _editingSlipNo = slip.slipNo.trim();
      _editingOriginalCart = nextOriginalCart;
      _editingItemMeta = nextMeta;
      _cart
        ..clear()
        ..addAll(nextCart);
      _cartSets
        ..clear()
        ..addAll(nextSets);
      if (resolvedLocation.isNotEmpty) {
        _location.text = resolvedLocation;
      }
      if (resolvedPurpose.isNotEmpty) {
        _purpose.text = resolvedPurpose;
      }
      if (parsedFrom != null) {
        final localFrom = parsedFrom.toLocal();
        _claimDate = DateTime(localFrom.year, localFrom.month, localFrom.day);
        _claimTime = TimeOfDay(hour: localFrom.hour, minute: localFrom.minute);
      }
      if (parsedReturn != null) {
        final localRet = parsedReturn.toLocal();
        _returnDate = DateTime(localRet.year, localRet.month, localRet.day);
        _returnTime = TimeOfDay(hour: localRet.hour, minute: localRet.minute);
      }
      _scheduleInitialized = true;
      _clampSchedule();
      _showCart = true;
      _showCatalog = true;
      _showSchedule = true;
      _error = null;
      _phase = _BorrowPhase.form;
    });
  }

  Future<void> _swapCartItem(int oldCartId) async {
    FocusManager.instance.primaryFocus?.unfocus();
    final options = _filteredCatalog;
    if (options.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text("No other equipment available to swap with."),
        ),
      );
      return;
    }

    final replacement = await showModalBottomSheet<BorrowCatalogItem>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _ChangeCartItemSheet(
        options: options,
        decoration: _fieldDecoration(
          hintText: "Search equipment",
          prefixIcon: const Icon(
            Icons.search_rounded,
            color: _muted,
          ),
        ),
      ),
    );

    if (!mounted || replacement == null) return;
    _clearFromCart(oldCartId);
    _addToCart(replacement, announce: true);
  }

  void _exitEditMode({required bool returnToStatus}) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _busy = false;
      _editingSlipNo = null;
      _editingOriginalCart = const {};
      _editingItemMeta = const {};
      _cart.clear();
      _cartSets.clear();
      _error = null;
      if (returnToStatus) {
        _phase = _BorrowPhase.status;
      }
    });
  }

  Future<void> _confirmCancelSlip(BorrowSlip slip) async {
    if (_cancellingSlip || _busy || !slip.canCancel) return;
    final slipLabel = slip.slipNo.isEmpty ? "this request" : slip.slipNo;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return Dialog(
          backgroundColor: Colors.white,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(horizontal: 36),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 24, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF1F2),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(
                    Icons.cancel_outlined,
                    color: Color(0xFFE11D48),
                    size: 22,
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  "Cancel borrow request?",
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.2,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  "Cancel $slipLabel while it is still pending approval? Reserved items will be released.",
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13,
                    height: 1.4,
                    fontWeight: FontWeight.w500,
                    color: _muted,
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () =>
                            Navigator.of(dialogContext).pop(false),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: _ink,
                          side: const BorderSide(color: _border),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          minimumSize: const Size.fromHeight(42),
                        ),
                        child: const Text(
                          "Keep",
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () =>
                            Navigator.of(dialogContext).pop(true),
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFFE11D48),
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          minimumSize: const Size.fromHeight(42),
                        ),
                        child: const Text(
                          "Cancel request",
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );

    if (!mounted || confirmed != true) return;

    setState(() => _cancellingSlip = true);
    final data = await _api.cancelPendingBorrow(slip.slipNo);
    if (!mounted) return;
    setState(() => _cancellingSlip = false);

    if (data["pin_required"] == true) {
      _handlePinRequired(
        data["message"]?.toString() ??
            "Your verification expired. Enter your employee ID and PIN again.",
      );
      return;
    }

    final message = data["message"]?.toString().trim();
    if (data["success"] != true) {
      _notify(
        (message != null && message.isNotEmpty)
            ? message
            : "Could not cancel borrow request.",
      );
      await _loadStatus();
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          (message != null && message.isNotEmpty)
              ? message
              : "Borrow request $slipLabel cancelled.",
        ),
      ),
    );
    await _loadStatus();
  }

  bool get _formDirty {
    if (_phase != _BorrowPhase.form) return false;
    if (_cart.isNotEmpty) return true;
    if (_location.text.trim().isNotEmpty) return true;
    if (_purpose.text.trim().isNotEmpty) return true;
    if (_search.text.trim().isNotEmpty) return true;
    if (_roomFilter.isNotEmpty) return true;
    return false;
  }

  Future<void> _submitUrgentRequest() async {
    if (_submittingUrgent) return;
    final text = _urgentPurpose.text.trim();
    if (text.length < 10) {
      setState(() {
        _urgentError =
            "Please explain why this borrow is urgent (at least 10 characters).";
        _urgentSuccess = null;
      });
      return;
    }
    if (text.length > 800) {
      setState(() {
        _urgentError = "Explanation must be 800 characters or fewer.";
        _urgentSuccess = null;
      });
      return;
    }

    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _submittingUrgent = true;
      _urgentError = null;
      _urgentSuccess = null;
    });

    final data = await _api.submitUrgentBorrowRequest(text);
    if (!mounted) return;

    if (data["pin_required"] == true) {
      _handlePinRequired(
        data["message"]?.toString() ??
            "Your verification expired. Enter your employee ID and PIN again.",
      );
      return;
    }

    if (data["success"] != true) {
      setState(() {
        _submittingUrgent = false;
        _urgentError = ApiErrors.failureMessage(
          data,
          fallback: "Could not submit your urgent borrow request.",
        );
      });
      return;
    }

    final updatedBlock = data["block_status"] is Map
        ? BorrowBlockStatus.fromJson(
            Map<String, dynamic>.from(data["block_status"] as Map),
          )
        : BorrowBlockStatus(
            blocked: _blockStatus.blocked,
            blockId: _blockStatus.blockId,
            reason: _blockStatus.reason,
            blockedAt: _blockStatus.blockedAt,
            hasActivePass: _blockStatus.hasActivePass,
            pendingRequest: data["pending_request"] is Map
                ? BorrowPendingOverride.fromJson(
                    Map<String, dynamic>.from(data["pending_request"] as Map),
                  )
                : null,
          );

    setState(() {
      _submittingUrgent = false;
      _blockStatus = updatedBlock;
      _urgentPurpose.clear();
      _urgentError = null;
      _urgentSuccess = data["message"]?.toString() ??
          "Your urgent borrow request was sent to the System Administrator.";
    });
  }

  /// Leave the borrow form for PIN verify (phase 1), not home.
  void _returnToPinGate() {
    FocusManager.instance.primaryFocus?.unfocus();
    _api.clearReporterToken();
    _employeeId.clear();
    _pin.clear();
    _scheduleInitialized = false;
    _pendingStatusAfterPin = false;
    setState(() {
      _phase = _BorrowPhase.pin;
      _borrower = null;
      _catalog = const [];
      _caution = BorrowCaution.fromJson(null);
      _blockStatus = const BorrowBlockStatus();
      _overdueRestricted = false;
      _stopPassTimer();
      _showBlockedDetails = true;
      _urgentPurpose.clear();
      _urgentError = null;
      _urgentSuccess = null;
      _submittingUrgent = false;
      _cart.clear();
      _location.clear();
      _purpose.clear();
      _search.clear();
      _roomFilter = "";
      _showCart = false;
      _showCatalog = true;
      _showSchedule = true;
      _error = null;
      showForgotPin = false;
      showPin = false;
      gateMessage = null;
    });
  }

  void _handlePinRequired(
    String? message, {
    _GateTone tone = _GateTone.error,
  }) {
    final msg = message ??
        "Your verification expired. Enter your employee ID and PIN again.";
    if (_isManagedByPortal) {
      _stopPassTimer();
      _api.clearReporterToken();
      if (mounted) Navigator.of(context).pop(msg);
      return;
    }
    setState(() {
      _busy = false;
      isVerifyingPin = false;
      _submittingUrgent = false;
      _phase = _BorrowPhase.pin;
      showForgotPin = false;
      gateMessage = msg;
      gateMessageTone = tone;
    });
  }

  void _popToChoiceHub() {
    FocusManager.instance.primaryFocus?.unfocus();
    _stopPassTimer();
    if (mounted) Navigator.of(context).pop();
  }

  /// Leave the borrow module for the combined Report & Borrow landing slide.
  void _leaveToLanding() {
    FocusManager.instance.primaryFocus?.unfocus();
    _stopPassTimer();
    _api.clearReporterToken();
    goToLanding(context, page: HomeScreen.portalPage);
  }

  Future<void> _requestClose() async {
    if (_busy) return;

    if (_phase == _BorrowPhase.status) {
      if (_statusOpenedFromSuccess && _isManagedByPortal) {
        _statusOpenedFromSuccess = false;
        _popToChoiceHub();
        return;
      }
      _statusOpenedFromSuccess = false;
      setState(() {
        _phase = _blockStatus.isRestricted
            ? _BorrowPhase.blocked
            : _BorrowPhase.form;
        _error = null;
      });
      return;
    }

    if (_phase == _BorrowPhase.success) {
      if (!mounted) return;
      if (_isManagedByPortal) {
        _popToChoiceHub();
      } else {
        _leaveToLanding();
      }
      return;
    }

    if (_phase != _BorrowPhase.form) {
      if (!mounted) return;
      if (_isManagedByPortal) {
        _popToChoiceHub();
      } else {
        _leaveToLanding();
      }
      return;
    }

    if (_formDirty) {
      final discard = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          return Dialog(
            backgroundColor: Colors.white,
            elevation: 0,
            insetPadding: const EdgeInsets.symmetric(horizontal: 36),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFF7ED),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFFED7AA)),
                    ),
                    child: const Icon(
                      Icons.warning_amber_rounded,
                      color: Color(0xFFEA580C),
                      size: 22,
                    ),
                  ),
                  const SizedBox(height: 14),
                  const Text(
                    "Discard changes?",
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: _ink,
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    "You'll need to verify again. Your borrow list and "
                    "details will be erased.",
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: _muted,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () =>
                              Navigator.of(dialogContext).pop(false),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: _ink,
                            side: const BorderSide(color: Color(0xFFE2E8F0)),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            minimumSize: const Size.fromHeight(42),
                          ),
                          child: const Text(
                            "Cancel",
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          onPressed: () =>
                              Navigator.of(dialogContext).pop(true),
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFE11D48),
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            minimumSize: const Size.fromHeight(42),
                          ),
                          child: const Text(
                            "Discard",
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      );

      if (!mounted) return;
      FocusManager.instance.primaryFocus?.unfocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) FocusManager.instance.primaryFocus?.unfocus();
      });
      if (discard != true) return;
    }

    if (_isEditingSlip) {
      _exitEditMode(returnToStatus: true);
      return;
    }

    if (_isManagedByPortal) {
      _popToChoiceHub();
    } else {
      _leaveToLanding();
    }
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.of(context).padding.top;

    return PopScope(
      canPop: !_isManagedByPortal && _phase == _BorrowPhase.pin,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _requestClose();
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
          body: switch (_phase) {
            _BorrowPhase.loading => const Center(
                child: CircularProgressIndicator(color: _blue),
              ),
            _BorrowPhase.pin => _buildGate(topInset),
            _BorrowPhase.blocked => _buildBlocked(topInset),
            _BorrowPhase.form => _buildForm(topInset),
            _BorrowPhase.success => _buildSuccess(topInset),
            _BorrowPhase.status => _buildStatus(topInset),
          },
        ),
      ),
    );
  }

  Widget _pageHeader({
    required String title,
    required IconData icon,
    VoidCallback? onSecondary,
    IconData? secondaryIcon,
    String? secondaryTooltip,
    int secondaryBadgeCount = 0,
    bool secondaryNotice = false,
    VoidCallback? onClose,
    bool showClose = true,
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
              "BORROW EQUIPMENT",
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.2,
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
              Tooltip(
                message: secondaryTooltip ?? "",
                child: SizedBox(
                  width: 40,
                  height: 40,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        left: 2,
                        top: 2,
                        child: Material(
                          color: secondaryNotice
                              ? const Color(0xFFFFF7ED)
                              : Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(
                              color: secondaryNotice
                                  ? const Color(0xFFFDBA74)
                                  : const Color(0xFFE8ECF4),
                            ),
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: onSecondary,
                            child: SizedBox(
                              width: 36,
                              height: 36,
                              child: Icon(
                                secondaryIcon ?? Icons.receipt_long_rounded,
                                size: 18,
                                color: secondaryNotice
                                    ? const Color(0xFFEA580C)
                                    : _blue,
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (secondaryBadgeCount > 0)
                        Positioned(
                          right: 0,
                          top: 0,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                            ),
                            constraints: const BoxConstraints(
                              minWidth: 18,
                              minHeight: 18,
                            ),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: const Color(0xFFEA580C),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: Colors.white,
                                width: 1.5,
                              ),
                            ),
                            child: Text(
                              secondaryBadgeCount > 99
                                  ? "99+"
                                  : "$secondaryBadgeCount",
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                height: 1,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (showClose) const SizedBox(width: 8),
            ],
            if (showClose)
              Material(
                color: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: const BorderSide(color: Color(0xFFE8ECF4)),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: onClose ?? _leaveToLanding,
                  child: Tooltip(
                    message: _isManagedByPortal ? "Back to choices" : "Close",
                    child: SizedBox(
                      width: 36,
                      height: 36,
                      child: Icon(
                        _isManagedByPortal
                            ? Icons.arrow_back_rounded
                            : Icons.close_rounded,
                        size: 18,
                        color: _ink,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _sectionTitle(
    String title, {
    String? badge,
    bool required = false,
  }) {
    return Row(
      children: [
        Text.rich(
          TextSpan(
            text: title,
            style: const TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: Color(0xFF0F172A),
              height: 1.25,
            ),
            children: [
              if (required)
                const TextSpan(
                  text: " *",
                  style: TextStyle(
                    color: Color(0xFFEF4444),
                    fontWeight: FontWeight.w800,
                  ),
                ),
            ],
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

  Widget _borrowCartBox({
    required int cartCount,
    required List<({BorrowCatalogItem item, int qty, int maxQty})> cartItems,
  }) {
    final summary = cartItems.isEmpty
        ? "None selected yet · scan or search below"
        : cartItems.map((e) => e.item.name).join(", ");

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(_radiusSm),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(_radiusSm),
            onTap: () => setState(() => _showCart = !_showCart),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              child: Row(
                children: [
                  const Icon(
                    Icons.inventory_2_outlined,
                    size: 18,
                    color: _blue,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Text(
                              "Equipment to borrow",
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: _ink,
                              ),
                            ),
                            const Text(
                              " *",
                              style: TextStyle(
                                color: Color(0xFFEF4444),
                                fontWeight: FontWeight.w800,
                                fontSize: 13,
                              ),
                            ),
                            if (cartCount > 0) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: _blue,
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  "$cartCount",
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (!_showCart) ...[
                          const SizedBox(height: 2),
                          Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: _placeholder,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: _showCart ? 0.5 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: _muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.topCenter,
            child: !_showCart
                ? const SizedBox(width: double.infinity)
                : () {
                    // Exact viewport: 5 full rows, then scroll.
                    const rowExtent = 64.0;
                    const visibleRows = 5;
                    final needsScroll = cartItems.length > visibleRows;

                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Divider(height: 1, color: _border),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: needsScroll
                                ? rowExtent * visibleRows
                                : double.infinity,
                          ),
                          child: ListView.builder(
                            shrinkWrap: !needsScroll,
                            primary: false,
                            padding: EdgeInsets.zero,
                            itemExtent: needsScroll ? rowExtent : null,
                            physics: needsScroll
                                ? const ClampingScrollPhysics()
                                : const NeverScrollableScrollPhysics(),
                            itemCount: cartItems.length,
                            itemBuilder: (context, i) {
                              final entry = cartItems[i];
                              return DecoratedBox(
                                decoration: BoxDecoration(
                                  border: i < cartItems.length - 1
                                      ? const Border(
                                          bottom: BorderSide(
                                            color: _border,
                                          ),
                                        )
                                      : null,
                                ),
                                child: _CartRow(
                                  item: entry.item,
                                  qty: entry.qty,
                                  maxQty: entry.maxQty,
                                  onDecrease: () =>
                                      _updateCartQty(entry.item.id, -1),
                                  onIncrease: () =>
                                      _updateCartQty(entry.item.id, 1),
                                  onEditQty: () =>
                                      _promptCartQuantity(entry.item.id),
                                  onSwap: _isEditingSlip
                                      ? () => _swapCartItem(entry.item.id)
                                      : null,
                                  onRemove: () =>
                                      _clearFromCart(entry.item.id),
                                ),
                              );
                            },
                          ),
                        ),
                        if (needsScroll)
                          const Padding(
                            padding: EdgeInsets.fromLTRB(12, 0, 12, 10),
                            child: Text(
                              "Scroll for more equipment",
                              style: TextStyle(
                                color: Color(0xFF94A3B8),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                      ],
                    );
                  }(),
          ),
        ],
      ),
    );
  }

  Widget _borrowCatalogBox(List<BorrowCatalogItem> filtered) {
    final roomLabel = _roomFilter.isEmpty ? "All rooms" : _roomFilter;
    final q = _search.text.trim();
    final summary = [
      roomLabel,
      if (q.isNotEmpty) "“$q”",
    ].join(" · ");

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(_radius),
        border: Border.all(color: _border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _showCatalog = !_showCatalog),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              child: Row(
                children: [
                  const Icon(
                    Icons.list_alt_rounded,
                    size: 18,
                    color: _blue,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          "Find equipment",
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: _ink,
                          ),
                        ),
                        if (!_showCatalog) ...[
                          const SizedBox(height: 2),
                          Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: _placeholder,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: _showCatalog ? 0.5 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: _muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.topCenter,
            child: !_showCatalog
                ? const SizedBox(width: double.infinity)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Divider(height: 1, thickness: 1, color: _border),
                      if (_roomOptions.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                          child: _RoomFilterChip(
                            label: roomLabel,
                            filtered: _roomFilter.isNotEmpty,
                            onTap: _busy ? null : _openRoomPicker,
                            onClear: _roomFilter.isEmpty
                                ? null
                                : () => setState(() {
                                      _roomFilter = "";
                                      _resetCatalogScrollHint();
                                    }),
                          ),
                        ),
                        const SizedBox(height: 10),
                      ],
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          12,
                          _roomOptions.isEmpty ? 12 : 0,
                          12,
                          10,
                        ),
                        child: TextField(
                          controller: _search,
                          maxLength: InputLimits.search,
                          textInputAction: TextInputAction.search,
                          inputFormatters: [
                            LengthLimitingTextInputFormatter(
                              InputLimits.search,
                            ),
                          ],
                          buildCounter: (
                            context, {
                            required currentLength,
                            required isFocused,
                            maxLength,
                          }) =>
                              null,
                          onChanged: (_) => setState(() {
                            _resetCatalogScrollHint();
                          }),
                          onSubmitted: (_) =>
                              FocusManager.instance.primaryFocus?.unfocus(),
                          decoration: _fieldDecoration(
                            hintText: "Search name, tag, or serial",
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              color: _muted,
                            ),
                          ),
                        ),
                      ),
                      const Divider(height: 1, thickness: 1, color: _border),
                      () {
                        final shown = filtered.take(40).toList();
                        if (shown.isEmpty) {
                          return const Padding(
                            padding: EdgeInsets.symmetric(
                              vertical: 28,
                              horizontal: 16,
                            ),
                            child: Center(
                              child: Text(
                                "No matching equipment available.",
                                style: TextStyle(
                                  color: _muted,
                                  fontSize: 13.5,
                                ),
                              ),
                            ),
                          );
                        }

                        // Exact viewport: 3 full rows, then scroll (no overflow).
                        const rowExtent = 64.0;
                        const visibleRows = 3;
                        final needsScroll = shown.length > visibleRows;

                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxHeight: needsScroll
                                    ? rowExtent * visibleRows
                                    : double.infinity,
                              ),
                              child: NotificationListener<ScrollNotification>(
                                onNotification: (notification) {
                                  _syncCatalogScrollHint(
                                    notification.metrics,
                                  );
                                  return false;
                                },
                                child: ListView.builder(
                                  controller:
                                      needsScroll ? _catalogScroll : null,
                                  shrinkWrap: !needsScroll,
                                  primary: false,
                                  padding: EdgeInsets.zero,
                                  itemExtent: needsScroll ? rowExtent : null,
                                  physics: needsScroll
                                      ? const ClampingScrollPhysics()
                                      : const NeverScrollableScrollPhysics(),
                                  itemCount: shown.length,
                                  itemBuilder: (context, i) {
                                    final item = shown[i];
                                    return DecoratedBox(
                                      decoration: BoxDecoration(
                                        border: i < shown.length - 1
                                            ? const Border(
                                                bottom: BorderSide(
                                                  color: _border,
                                                ),
                                              )
                                            : null,
                                      ),
                                      child: _CatalogTile(
                                        item: item,
                                        availableCount:
                                            _availableCountForGroup(item),
                                        onAdd: () {
                                          final err = _addToCart(
                                            item,
                                            announce: true,
                                          );
                                          if (err != null && mounted) {
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                              SnackBar(
                                                behavior: SnackBarBehavior
                                                    .floating,
                                                content: Text(err),
                                              ),
                                            );
                                          }
                                        },
                                        onLongPress: () =>
                                            _showEquipmentDetails(
                                          item,
                                          inCart: false,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                            if (needsScroll && !_catalogAtEnd)
                              const Padding(
                                padding: EdgeInsets.fromLTRB(12, 0, 12, 10),
                                child: Text(
                                  "Scroll for more equipment",
                                  style: TextStyle(
                                    color: Color(0xFF94A3B8),
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        );
                      }(),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _borrowScheduleBox() {
    final summary =
        "Claim ${_fmtDay(_claimDate)}, ${_fmtTime(_claimTime)} · "
        "Return ${_fmtDay(_returnDate)}, ${_fmtTime(_returnTime)}";

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(_radiusSm),
        border: Border.all(color: _border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(_radiusSm),
            onTap: () => setState(() => _showSchedule = !_showSchedule),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              child: Row(
                children: [
                  const Icon(
                    Icons.event_available_outlined,
                    size: 18,
                    color: _blue,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text.rich(
                          TextSpan(
                            text: "Schedule",
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: _ink,
                            ),
                            children: [
                              TextSpan(
                                text: " *",
                                style: TextStyle(
                                  color: Color(0xFFEF4444),
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (!_showSchedule) ...[
                          const SizedBox(height: 2),
                          Text(
                            summary,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: _placeholder,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: _showSchedule ? 0.5 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: _muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: const Duration(milliseconds: 180),
            alignment: Alignment.topCenter,
            child: !_showSchedule
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          "Equipment claiming and returns are available from 9:00 AM to 5:00 PM (30-min slots). "
                          "Return at least 30 minutes after claim.",
                          style: TextStyle(
                            color: _muted,
                            fontSize: 12.5,
                            height: 1.35,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: _DateTimeChip(
                                title: "Claim",
                                isRequired: true,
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
                                isRequired: true,
                                day: _fmtDay(_returnDate),
                                time: _fmtTime(_returnTime),
                                onDay: () => _pickDay(claim: false),
                                onTime: () => _pickSlot(claim: false),
                              ),
                            ),
                          ],
                        ),
                        if (_upcomingReservations.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          const Divider(height: 1, color: _border),
                          const SizedBox(height: 8),
                          InkWell(
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => setState(
                              () => _showUpcomingReservations =
                                  !_showUpcomingReservations,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.calendar_month_outlined,
                                    size: 16,
                                    color: _blue,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      "Upcoming reservations (${_upcomingReservations.length})",
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w700,
                                        color: _ink,
                                      ),
                                    ),
                                  ),
                                  Icon(
                                    _showUpcomingReservations
                                        ? Icons.keyboard_arrow_up_rounded
                                        : Icons.keyboard_arrow_down_rounded,
                                    size: 18,
                                    color: _muted,
                                  ),
                                ],
                              ),
                            ),
                          ),
                          if (_showUpcomingReservations) ...[
                            const SizedBox(height: 6),
                            for (final r in _upcomingReservations.take(8))
                              Container(
                                width: double.infinity,
                                margin: const EdgeInsets.only(bottom: 6),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFF8FAFC),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: _border),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            r.qty > 1
                                                ? "${r.equipment} ×${r.qty}"
                                                : r.equipment,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: _ink,
                                            ),
                                          ),
                                          if (r.window.isNotEmpty) ...[
                                            const SizedBox(height: 2),
                                            Text(
                                              r.window,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                fontSize: 11,
                                                color: _muted,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 7,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: _statusColor(r.status)
                                            .withValues(alpha: 0.12),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        r.status,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                          color: _statusColor(r.status),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ],
                      ],
                    ),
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

  /// Same PIN gate design as Report — shield, 6-slot PIN, forgot flow.
  Widget _buildGate(double topInset) {
    return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Spacer(),
                Material(
                  color: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: const BorderSide(color: Color(0xFFE8ECF4)),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: _leaveToLanding,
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
            const SizedBox(height: 12),
            const Text(
              "Borrow equipment",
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
              showForgotPin ? "Forgot your PIN?" : "Verify it's you",
              style: const TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.3,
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

  Widget _buildBlocked(double topInset) {
    final pending = _blockStatus.pendingRequest;
    final rejected = _blockStatus.latestRejected;

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _pageHeader(
            title: "Borrowing restricted",
            icon: Icons.block_rounded,
            onSecondary: _busy ? null : _loadStatus,
            secondaryIcon: Icons.receipt_long_rounded,
            secondaryTooltip: "My slips",
            secondaryNotice: _caution.hasAny,
            secondaryBadgeCount: _caution.open,
            onClose: _isManagedByPortal ? _popToChoiceHub : _leaveToLanding,
          ),
          const SizedBox(height: 14),
          _borrowerCard(),
          const SizedBox(height: 14),
          Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: const Color(0xFFFFF1F2),
              borderRadius: BorderRadius.circular(_radius),
              border: Border.all(color: const Color(0xFFFECDD3)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                InkWell(
                  borderRadius: BorderRadius.circular(_radius),
                  onTap: () => setState(
                    () => _showBlockedDetails = !_showBlockedDetails,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.gpp_bad_outlined,
                          size: 20,
                          color: Color(0xFFBE123C),
                        ),
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            "Your borrowing access is currently blocked",
                            style: TextStyle(
                              color: Color(0xFF9F1239),
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        if (!_showBlockedDetails && _caution.overdue > 0) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFECDD3),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              "${_caution.overdue}",
                              style: const TextStyle(
                                color: Color(0xFF9F1239),
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(width: 4),
                        Icon(
                          _showBlockedDetails
                              ? Icons.keyboard_arrow_up_rounded
                              : Icons.keyboard_arrow_down_rounded,
                          size: 20,
                          color: const Color(0xFFBE123C),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_showBlockedDetails)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _blockStatus.reason.isNotEmpty
                              ? _blockStatus.reason
                              : "Return your overdue equipment to restore borrowing access.",
                          style: const TextStyle(
                            color: Color(0xFF881337),
                            fontSize: 12.5,
                            height: 1.4,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (_blockStatus.blockedAt.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            "Since ${_blockStatus.blockedAt}",
                            style: const TextStyle(
                              color: Color(0xFFBE123C),
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        if (_caution.overdueItems.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          const Divider(height: 1, color: Color(0xFFFECDD3)),
                          const SizedBox(height: 10),
                          const Text(
                            "UNRETURNED ITEMS",
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.6,
                              color: Color(0xFF9F1239),
                            ),
                          ),
                          const SizedBox(height: 8),
                          for (final item in _caution.overdueItems)
                            Container(
                              width: double.infinity,
                              margin: const EdgeInsets.only(bottom: 6),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.8),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: const Color(0xFFFECDD3),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          item.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: Color(0xFF881337),
                                            fontSize: 12.5,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        if (item.assetTag.isNotEmpty) ...[
                                          const SizedBox(height: 2),
                                          Text(
                                            item.assetTag,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              color: Color(0xFFBE123C),
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                              fontFamily: "monospace",
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                  ),
                                  if (item.daysLabel.isNotEmpty ||
                                      item.estimatedLateFee > 0) ...[
                                    const SizedBox(width: 8),
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        if (item.daysLabel.isNotEmpty)
                                          Text(
                                            item.daysLabel,
                                            style: const TextStyle(
                                              color: Color(0xFFBE123C),
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        if (item.estimatedLateFee > 0)
                                          Text(
                                            "Est. ${_formatPeso(item.estimatedLateFee)}",
                                            style: const TextStyle(
                                              color: Color(0xFF9F1239),
                                              fontSize: 11,
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          if (_caution.totalAccruedLateFee > 0 ||
                              _caution.totalUnpaidFees > 0) ...[
                            const SizedBox(height: 6),
                            Text(
                              [
                                if (_caution.totalAccruedLateFee > 0)
                                  "Accruing late fees: ${_formatPeso(_caution.totalAccruedLateFee)}",
                                if (_caution.totalUnpaidFees > 0)
                                  "Unpaid balance: ${_formatPeso(_caution.totalUnpaidFees)}",
                              ].join(" · "),
                              style: const TextStyle(
                                color: Color(0xFF9F1239),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          if (pending != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: const Color(0xFFFFFBEB),
                borderRadius: BorderRadius.circular(_radius),
                border: Border.all(color: const Color(0xFFFDE68A)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(
                        Icons.hourglass_top_rounded,
                        size: 18,
                        color: Color(0xFFB45309),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          "Urgent borrow request pending review",
                          style: TextStyle(
                            color: Color(0xFF92400E),
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (_urgentSuccess != null) ...[
                    Text(
                      _urgentSuccess!,
                      style: const TextStyle(
                        color: Color(0xFF78350F),
                        fontSize: 12.5,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Text(
                    "Submitted purpose: ${pending.urgentPurpose}",
                    style: const TextStyle(
                      color: Color(0xFF78350F),
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      height: 1.4,
                    ),
                  ),
                  if (pending.createdAt.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      "Sent ${pending.createdAt} · Once approved, you'll receive a 1-hour borrowing pass.",
                      style: const TextStyle(
                        color: Color(0xFFB45309),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                  const SizedBox(height: 14),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _loadBootstrap,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text(
                        "Check approval status",
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF92400E),
                        side: const BorderSide(color: Color(0xFFF59E0B)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            if (rejected != null) ...[
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(_radiusSm),
                  border: Border.all(color: _border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "Previous urgent request was declined",
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: _ink,
                      ),
                    ),
                    if (rejected.reviewRemarks.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        "Remarks: ${rejected.reviewRemarks}",
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: _muted,
                          height: 1.35,
                        ),
                      ),
                    ],
                    if (rejected.reviewedAt.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        "Reviewed ${rejected.reviewedAt}",
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: _placeholder,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            const Text(
              "Need to borrow urgently?",
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w800,
                color: _ink,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              "Admin approval grants a 1-hour monitored pass.",
              style: TextStyle(
                fontSize: 12.5,
                color: _muted,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _urgentPurpose,
              minLines: 3,
              maxLines: 5,
              maxLength: 800,
              inputFormatters: [LengthLimitingTextInputFormatter(800)],
              onChanged: (_) {
                if (_urgentError != null) setState(() => _urgentError = null);
              },
              style: const TextStyle(
                fontSize: 14,
                color: _ink,
                fontWeight: FontWeight.w500,
              ),
              decoration: InputDecoration(
                hintText:
                    "State why this borrow is urgent (e.g. class exam, scheduled event)...",
                hintStyle: const TextStyle(color: _placeholder, fontSize: 13.5),
                filled: true,
                fillColor: Colors.white,
                contentPadding: const EdgeInsets.all(14),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(_radiusSm),
                  borderSide: const BorderSide(color: _border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(_radiusSm),
                  borderSide: BorderSide(
                    color: _urgentError != null
                        ? const Color(0xFFDC2626)
                        : _border,
                  ),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(_radiusSm),
                  borderSide: const BorderSide(color: _blue, width: 1.4),
                ),
              ),
            ),
            if (_urgentError != null) ...[
              const SizedBox(height: 6),
              Text(
                _urgentError!,
                style: const TextStyle(
                  color: Color(0xFFDC2626),
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: FilledButton(
                onPressed: _submittingUrgent ? null : _submitUrgentRequest,
                style: FilledButton.styleFrom(
                  backgroundColor: _blue,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: _submittingUrgent
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: Colors.white,
                        ),
                      )
                    : const Text(
                        "Submit urgent borrow request",
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14.5,
                        ),
                      ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Center(
            child: TextButton(
              onPressed: _isManagedByPortal ? _popToChoiceHub : _returnToPinGate,
              child: Text(
                _isManagedByPortal ? "Back to choices" : "Back to PIN sign-in",
                style: const TextStyle(
                  color: _muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildForm(double topInset) {
    final filtered = _filteredCatalog;
    final cartCount = _cart.values.fold<int>(0, (a, b) => a + b);
    final cartItems = _cart.entries.map((entry) {
      final match = _catalog.where((e) => e.id == entry.key);
      final meta = _editingItemMeta[entry.key];
      final item = match.isNotEmpty
          ? match.first
          : BorrowCatalogItem(
              id: entry.key,
              name: meta?.name ?? "Equipment #${entry.key}",
              room: meta?.room ?? "",
              roomId: 0,
              assetTag: meta?.assetTag ?? "",
              serial: meta?.serial ?? "",
              brand: "",
              model: "",
              tracking: "Individual",
              stock: entry.value,
              available: entry.value,
              pending: 0,
            );
      return (
        item: item,
        qty: entry.value,
        maxQty: _maxQtyForCartItem(entry.key),
      );
    }).toList();

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _pageHeader(
            title: _isEditingSlip ? "Edit request" : "Borrow equipment",
            icon: _isEditingSlip
                ? Icons.edit_outlined
                : Icons.handshake_outlined,
            onSecondary: _busy || _isEditingSlip ? null : _loadStatus,
            secondaryIcon: _isEditingSlip ? null : Icons.receipt_long_rounded,
            secondaryTooltip: _caution.hasAny
                ? "You still have equipment borrowed"
                : "My slips",
            secondaryNotice: _caution.hasAny,
            secondaryBadgeCount: _caution.open,
            onClose: _requestClose,
          ),
          const SizedBox(height: 14),
          _borrowerCard(),
          if (_isEditingSlip) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
              decoration: BoxDecoration(
                color: _blueSoft,
                borderRadius: BorderRadius.circular(_radiusSm),
                border: Border.all(color: const Color(0xFFC7D2FE)),
              ),
              child: Row(
                children: [
                  const Icon(Icons.edit_note_rounded, size: 18, color: _blue),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      "Editing $_editingSlipNo · Editable while still Pending",
                      style: const TextStyle(
                        color: _blue,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_blockStatus.blocked && _blockStatus.hasActivePass) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              decoration: BoxDecoration(
                color: const Color(0xFFECFDF5),
                borderRadius: BorderRadius.circular(_radiusSm),
                border: Border.all(color: const Color(0xFFA7F3D0)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.timer_outlined,
                    size: 18,
                    color: Color(0xFF047857),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          "Urgent borrow pass active · ${_formatPassCountdown()}",
                          style: const TextStyle(
                            color: Color(0xFF065F46),
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          "Valid until ${_blockStatus.passExpiresTime ?? _blockStatus.passExpiresAt ?? 'expiry'}. This borrow will be monitored for on-time return.",
                          style: const TextStyle(
                            color: Color(0xFF047857),
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (_isOverdueRestricted && !_isEditingSlip) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFFEF2F2),
                borderRadius: BorderRadius.circular(_radiusSm),
                border: Border.all(color: const Color(0xFFFCA5A5)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(
                        Icons.gpp_bad_outlined,
                        size: 18,
                        color: Color(0xFFDC2626),
                      ),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          "Borrowing restricted — overdue equipment",
                          style: TextStyle(
                            color: Color(0xFF991B1B),
                            fontSize: 13,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    "You have ${_caution.overdue} overdue item${_caution.overdue == 1 ? '' : 's'}. "
                    "New borrowing requests are blocked until overdue items are returned."
                    "${_caution.totalAccruedLateFee > 0 ? ' Est. late fee: ${_formatPeso(_caution.totalAccruedLateFee)}.' : ''}",
                    style: const TextStyle(
                      color: Color(0xFF7F1D1D),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      height: 1.35,
                    ),
                  ),
                  if (_caution.overdueItems.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    for (final oi in _caution.overdueItems.take(4))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text(
                          "• ${oi.name}"
                          "${oi.assetTag.isNotEmpty ? ' (${oi.assetTag})' : ''}"
                          "${oi.daysLabel.isNotEmpty ? ' · ${oi.daysLabel}' : ''}"
                          "${oi.estimatedLateFee > 0 ? ' · ${_formatPeso(oi.estimatedLateFee)}' : ''}",
                          style: const TextStyle(
                            color: Color(0xFF991B1B),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _loadStatus,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF991B1B),
                      side: const BorderSide(color: Color(0xFFFCA5A5)),
                      visualDensity: VisualDensity.compact,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    icon: const Icon(Icons.receipt_long_rounded, size: 15),
                    label: const Text(
                      "View overdue slips & penalties",
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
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
          if (cartItems.isNotEmpty) ...[
            const SizedBox(height: 10),
            _borrowCartBox(cartCount: cartCount, cartItems: cartItems),
          ],
          const SizedBox(height: 18),
          _sectionTitle("Add equipment"),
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
                  "or find equipment",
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
          _borrowCatalogBox(filtered),
          const SizedBox(height: 20),
          _borrowScheduleBox(),
          const SizedBox(height: 20),
          _sectionTitle("Location", required: true),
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
              hintText: "Where the equipment will be used",
              prefixIcon: const Icon(Icons.place_outlined, color: _muted),
            ),
          ),
          const SizedBox(height: 18),
          _sectionTitle("Purpose", required: true),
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
            maxLines: 3,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: _fieldDecoration(
              hintText: "What will you use this for?",
            ),
          ),
          const SizedBox(height: 28),
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton.icon(
              onPressed: _busy || (_isOverdueRestricted && !_isEditingSlip)
                  ? null
                  : _submit,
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
                  : Icon(
                      (_isOverdueRestricted && !_isEditingSlip)
                          ? Icons.block_rounded
                          : _isEditingSlip
                              ? Icons.check_rounded
                              : Icons.send_rounded,
                      size: 18,
                    ),
              label: Text(
                (_isOverdueRestricted && !_isEditingSlip)
                    ? "Return overdue items to borrow"
                    : _isEditingSlip
                        ? (_busy ? "Saving…" : "Save changes")
                        : (_busy
                            ? "Submitting…"
                            : cartCount > 0
                                ? "Submit request ($cartCount)"
                                : "Submit request"),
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
              onPressed: _busy ? null : _requestClose,
              child: Text(
                _isEditingSlip ? "Cancel edit" : "Cancel",
                style: const TextStyle(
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

  String _formatDateTimeValue(DateTime dt) =>
      DateFormat("MMM d, y · h:mm a").format(dt);

  String _formatSlipDateTime(String? formatted, String? iso) {
    final rawFormatted = (formatted ?? "").trim();
    final hasTime = RegExp(r'\d{1,2}:\d{2}').hasMatch(rawFormatted);
    if (rawFormatted.isNotEmpty && hasTime) {
      return AppDateFormat.formatRaw(rawFormatted, includeTimeIfPresent: true);
    }
    final rawIso = (iso ?? "").trim();
    if (rawIso.isNotEmpty) {
      return AppDateFormat.formatRaw(rawIso, includeTimeIfPresent: true);
    }
    if (rawFormatted.isNotEmpty) {
      return AppDateFormat.formatRaw(rawFormatted, includeTimeIfPresent: true);
    }
    return "";
  }

  Widget _buildSuccess(double topInset) {
    final r = _result;
    final claimDisplay = _submittedClaimAt != null
        ? _formatDateTimeValue(_submittedClaimAt!)
        : _formatSlipDateTime(r?.borrowFrom, null);
    final returnDisplay = _submittedReturnAt != null
        ? _formatDateTimeValue(_submittedReturnAt!)
        : _formatSlipDateTime(r?.expectedReturn, null);

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _pageHeader(
            title: "Request sent",
            icon: Icons.mark_email_read_outlined,
            onClose: _isManagedByPortal ? _popToChoiceHub : _leaveToLanding,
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
                if (claimDisplay.isNotEmpty)
                  _successMeta("Claim", claimDisplay),
                if (returnDisplay.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _successMeta("Return by", returnDisplay),
                ],
                if (_submittedLocation.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _successMeta("Location", _submittedLocation),
                ],
                if (_submittedPurpose.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  _successMeta("Purpose", _submittedPurpose),
                ],
                if (_submittedItems.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Divider(height: 1, color: _border),
                  const SizedBox(height: 12),
                  Text(
                    "Requested equipment (${_submittedItems.length})",
                    style: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: _muted,
                    ),
                  ),
                  const SizedBox(height: 8),
                  for (var i = 0; i < _submittedItems.length; i++) ...[
                    if (i > 0) const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _submittedItems[i].name,
                                style: const TextStyle(
                                  color: _ink,
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              if (_submittedItems[i]
                                  .uniquenessLabel
                                  .isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 2),
                                  child: Text(
                                    _submittedItems[i].uniquenessLabel,
                                    style: const TextStyle(
                                      color: _muted,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: _soft,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            "Qty ${_submittedItems[i].qty}",
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: _ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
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
              onPressed: _isManagedByPortal ? _popToChoiceHub : _leaveToLanding,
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
              onPressed: _busy
                  ? null
                  : () {
                      _statusOpenedFromSuccess = true;
                      _loadStatus();
                    },
              style: OutlinedButton.styleFrom(
                foregroundColor: _blue,
                side: const BorderSide(color: Color(0xFFC7D2FE)),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              child: const Text(
                "Check borrow status",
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

  Widget _slipDetailRow(IconData icon, String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, size: 14, color: _muted),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: RichText(
            text: TextSpan(
              style: const TextStyle(
                fontSize: 12.5,
                height: 1.35,
                color: _muted,
              ),
              children: [
                TextSpan(
                  text: "$label: ",
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: _ink,
                  ),
                ),
                TextSpan(
                  text: value,
                  style: const TextStyle(
                    fontWeight: FontWeight.w500,
                    color: _muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _statusOpenLoansNotice() {
    if (!_caution.hasAny) return const SizedBox.shrink();

    final lines = <String>[
      if (_caution.overdue > 0) "${_caution.overdue} overdue",
      if (_caution.borrowedItems.isNotEmpty)
        "${_caution.borrowedItems.length} still with you",
      if (_caution.totalAccruedLateFee > 0)
        "Est. late fee ${_formatPeso(_caution.totalAccruedLateFee)}",
      if (_caution.totalUnpaidFees > 0)
        "Unpaid fees ${_formatPeso(_caution.totalUnpaidFees)}",
    ];

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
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
            Icons.info_outline_rounded,
            color: Color(0xFFEA580C),
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  "You still have equipment borrowed",
                  style: TextStyle(
                    color: Color(0xFF9A3412),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  lines.isEmpty
                      ? "Return items on time to keep borrowing available."
                      : "${lines.join(' · ')}. Return items on time.",
                  style: const TextStyle(
                    color: Color(0xFF9A3412),
                    fontSize: 12,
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

  bool _matchesStatusFilter(BorrowSlip s) {
    final st = s.status.trim().toLowerCase();
    switch (_statusFilter) {
      case "Pending":
        return st == "pending";
      case "Approved":
        return st == "approved" || st == "ready for pickup";
      case "Borrowed":
        return st == "borrowed" || st == "released";
      case "Overdue":
        return st == "overdue";
      case "Returned":
        return st == "returned" || st == "closed";
      case "Cancelled":
        return st == "cancelled" ||
            st == "canceled" ||
            st == "denied" ||
            st == "rejected";
      default:
        return true;
    }
  }

  Widget _penaltySummaryBox(BorrowSlip s) {
    final lateAmt = s.effectiveLateFee;
    final dmgAmt = s.damageFee;
    final totalAmt = s.effectiveTotalFee;
    final isAccruing = s.isOverdue && s.lateFee <= 0 && s.estimatedLateFee > 0;
    final fs = (s.feeStatus ?? (isAccruing ? "Accruing" : "Unpaid")).trim();
    final fsLower = fs.toLowerCase();
    final fsColor = fsLower == "paid" || fsLower == "waived"
        ? const Color(0xFF047857)
        : const Color(0xFFDC2626);
    final daysCount = s.lateDays > 0 ? s.lateDays : s.daysOverdue;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: fsLower == "paid" || fsLower == "waived"
            ? const Color(0xFFF0FDF4)
            : const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: fsLower == "paid" || fsLower == "waived"
              ? const Color(0xFFBBF7D0)
              : const Color(0xFFFECACA),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.payments_outlined,
                size: 16,
                color: fsColor,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  "Penalty Summary",
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: fsColor,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: fsColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  (s.feeOrNumber != null && s.feeOrNumber!.isNotEmpty)
                      ? "$fs · OR #${s.feeOrNumber}"
                      : fs,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    color: fsColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (lateAmt > 0)
            Row(
              children: [
                Expanded(
                  child: Text(
                    daysCount > 0
                        ? "Overdue late fee ($daysCount day${daysCount == 1 ? '' : 's'})"
                        : "Overdue late fee",
                    style: const TextStyle(
                      fontSize: 12,
                      color: _ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  _formatPeso(lateAmt),
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: _ink,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          if (dmgAmt > 0) ...[
            if (lateAmt > 0) const SizedBox(height: 4),
            Row(
              children: [
                const Expanded(
                  child: Text(
                    "Damage / loss charge",
                    style: TextStyle(
                      fontSize: 12,
                      color: _ink,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Text(
                  _formatPeso(dmgAmt),
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: _ink,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 6),
          const Divider(height: 1, color: _border),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  isAccruing ? "Estimated total" : "Total penalty",
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: _ink,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Text(
                _formatPeso(totalAmt),
                style: TextStyle(
                  fontSize: 13.5,
                  color: fsColor,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            "Calculated by institutional policy · Adjustments are admin-only.",
            style: TextStyle(
              fontSize: 10.5,
              color: _muted,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatus(double topInset) {
    const filterKeys = [
      "All",
      "Pending",
      "Approved",
      "Borrowed",
      "Overdue",
      "Returned",
      "Cancelled",
    ];
    final filteredSlips = _slips.where(_matchesStatusFilter).toList();

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 0),
          child: _pageHeader(
            title: "Borrow status",
            icon: Icons.receipt_long_rounded,
            showClose: false,
            onSecondary: _busy
                ? null
                : () {
                    if (_statusOpenedFromSuccess && _isManagedByPortal) {
                      _statusOpenedFromSuccess = false;
                      _popToChoiceHub();
                      return;
                    }
                    _statusOpenedFromSuccess = false;
                    setState(() {
                      _phase = _blockStatus.isRestricted
                          ? _BorrowPhase.blocked
                          : _BorrowPhase.form;
                      _error = null;
                    });
                  },
            secondaryIcon: Icons.arrow_back_rounded,
            secondaryTooltip: _statusOpenedFromSuccess && _isManagedByPortal
                ? "Back to choices"
                : "Back to request",
          ),
        ),
        if (!_busy) _statusOpenLoansNotice(),
        if (!_busy && _slips.isNotEmpty)
          SizedBox(
            height: 46,
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 2),
              scrollDirection: Axis.horizontal,
              itemCount: filterKeys.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, idx) {
                final key = filterKeys[idx];
                final active = _statusFilter == key;
                final label = key == "Cancelled" ? "Cancelled/Denied" : key;
                return ChoiceChip(
                  label: Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: active ? Colors.white : _ink,
                    ),
                  ),
                  selected: active,
                  selectedColor: _blue,
                  backgroundColor: _soft,
                  showCheckmark: false,
                  side: BorderSide.none,
                  onSelected: (_) => setState(() => _statusFilter = key),
                );
              },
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
        else if (filteredSlips.isEmpty)
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Text(
                  "No ${_statusFilter.toLowerCase()} borrow slips.",
                  style: const TextStyle(color: _muted, fontSize: 14),
                ),
              ),
            ),
          )
        else
          Expanded(
            child: RefreshIndicator(
              onRefresh: _loadStatus,
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
                itemCount: filteredSlips.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (context, i) {
                  final s = filteredSlips[i];
                  final color = _statusColor(s.status);
                  final releasedText = [
                    if ((s.releasedAt ?? "").isNotEmpty) s.releasedAt!,
                    if ((s.releasedByName ?? "").isNotEmpty)
                      "by ${s.releasedByName!}",
                  ].join(" · ");
                  return Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(_radius),
                      border: Border.all(
                        color: s.isOverdue
                            ? const Color(0xFFFCA5A5)
                            : _border,
                      ),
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
                        if (s.isOverdue && s.daysOverdue > 0) ...[
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFFEF2F2),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              "${s.daysOverdue} day${s.daysOverdue == 1 ? '' : 's'} overdue · Return immediately",
                              style: const TextStyle(
                                color: Color(0xFFDC2626),
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 8),
                        if (_formatSlipDateTime(s.borrowFrom, s.borrowFromIso)
                            .isNotEmpty)
                          _slipDetailRow(
                            Icons.schedule_rounded,
                            "Claim",
                            _formatSlipDateTime(s.borrowFrom, s.borrowFromIso),
                          ),
                        if (_formatSlipDateTime(
                          s.expectedReturn,
                          s.expectedReturnIso,
                        ).isNotEmpty) ...[
                          const SizedBox(height: 4),
                          _slipDetailRow(
                            Icons.event_available_rounded,
                            "Return by",
                            _formatSlipDateTime(
                              s.expectedReturn,
                              s.expectedReturnIso,
                            ),
                          ),
                        ],
                        if (releasedText.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          _slipDetailRow(
                            Icons.outbound_outlined,
                            "Released",
                            releasedText,
                          ),
                        ],
                        if ((s.actualReturnAt ?? "").isNotEmpty) ...[
                          const SizedBox(height: 4),
                          _slipDetailRow(
                            Icons.assignment_turned_in_outlined,
                            "Returned",
                            s.actualReturnAt!,
                          ),
                        ],
                        if (s.location.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          _slipDetailRow(
                            Icons.place_outlined,
                            "Location",
                            s.location,
                          ),
                        ],
                        if (s.purpose.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          _slipDetailRow(
                            Icons.notes_rounded,
                            "Purpose",
                            s.purpose,
                          ),
                        ],
                        const SizedBox(height: 10),
                        for (var i = 0; i < s.items.length; i++) ...[
                          if (i > 0) const SizedBox(height: 8),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text(
                                  s.items[i].qty > 1
                                      ? "${s.items[i].name} ×${s.items[i].qty}"
                                      : s.items[i].name,
                                  style: const TextStyle(
                                    color: _ink,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (s.items[i].returnCondition != null) ...[
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: s.items[i].returnCondition == "Good"
                                        ? const Color(0xFFECFDF5)
                                        : const Color(0xFFFEF2F2),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    s.items[i].returnCondition!,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color:
                                          s.items[i].returnCondition == "Good"
                                              ? const Color(0xFF047857)
                                              : const Color(0xFFDC2626),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          if (s.items[i].uniquenessLabel.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                s.items[i].uniquenessLabel,
                                style: const TextStyle(
                                  color: _muted,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  height: 1.3,
                                ),
                              ),
                            ),
                        ],
                        if (s.hasPenalties) _penaltySummaryBox(s),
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
                        if (s.canEdit || s.canCancel) ...[
                          const SizedBox(height: 12),
                          const Divider(height: 1, color: _border),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              if (s.canEdit)
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: _busy || _cancellingSlip
                                        ? null
                                        : () => _startEditingSlip(s),
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      size: 16,
                                    ),
                                    label: const Text(
                                      "Edit",
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                      ),
                                    ),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: _blue,
                                      side: const BorderSide(
                                        color: Color(0xFFC7D2FE),
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      minimumSize: const Size.fromHeight(38),
                                    ),
                                  ),
                                ),
                              if (s.canEdit && s.canCancel)
                                const SizedBox(width: 10),
                              if (s.canCancel)
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: _busy || _cancellingSlip
                                        ? null
                                        : () => _confirmCancelSlip(s),
                                    icon: const Icon(
                                      Icons.cancel_outlined,
                                      size: 16,
                                    ),
                                    label: const Text(
                                      "Cancel",
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                      ),
                                    ),
                                    style: OutlinedButton.styleFrom(
                                      foregroundColor: const Color(0xFFE11D48),
                                      side: const BorderSide(
                                        color: Color(0xFFFECDD3),
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      minimumSize: const Size.fromHeight(38),
                                    ),
                                  ),
                                ),
                            ],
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

class _RoomFilterChip extends StatelessWidget {
  final String label;
  final bool filtered;
  final VoidCallback? onTap;
  final VoidCallback? onClear;

  const _RoomFilterChip({
    required this.label,
    required this.filtered,
    this.onTap,
    this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: filtered ? const Color(0xFFF3F6FF) : Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          height: 44,
          padding: const EdgeInsets.only(left: 12, right: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: filtered
                  ? const Color(0xFF0025CC).withValues(alpha: 0.28)
                  : const Color(0xFFE5E7EB),
            ),
          ),
          child: Row(
            children: [
              Icon(
                Icons.meeting_room_outlined,
                size: 18,
                color: filtered
                    ? const Color(0xFF0025CC)
                    : const Color(0xFF64748B),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    color: filtered
                        ? const Color(0xFF0025CC)
                        : const Color(0xFF0F172A),
                  ),
                ),
              ),
              if (onClear != null)
                IconButton(
                  onPressed: onClear,
                  tooltip: "Clear room",
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close_rounded, size: 18),
                  color: const Color(0xFF64748B),
                )
              else
                const Padding(
                  padding: EdgeInsets.only(right: 8),
                  child: Icon(
                    Icons.expand_more_rounded,
                    size: 20,
                    color: Color(0xFF94A3B8),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoomPickerSheet extends StatefulWidget {
  final List<String> rooms;
  final String current;
  final Map<String, int> roomCounts;
  final int totalAvailable;

  const _RoomPickerSheet({
    required this.rooms,
    required this.current,
    required this.roomCounts,
    required this.totalAvailable,
  });

  @override
  State<_RoomPickerSheet> createState() => _RoomPickerSheetState();
}

class _RoomPickerSheetState extends State<_RoomPickerSheet> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _close(String value) {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop(value);
  }

  String _countLabel(int count) => "";

  @override
  Widget build(BuildContext context) {
    final q = _query.text.trim().toLowerCase();
    final filtered = widget.rooms
        .where((r) => q.isEmpty || r.toLowerCase().contains(q))
        .toList();
    final bottom = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.55,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 10),
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE2E8F0),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 16, 20, 4),
                child: Text(
                  "Filter by room",
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: TextField(
                  controller: _query,
                  autofocus: false,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    hintText: "Search rooms",
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      color: Color(0xFF94A3B8),
                    ),
                    filled: true,
                    fillColor: const Color(0xFFF8FAFC),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFFE5E7EB)),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: Color(0xFF0025CC)),
                    ),
                  ),
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                  children: [
                    _roomTile(
                      label: "All rooms",
                      countLabel: _countLabel(widget.totalAvailable),
                      selected: widget.current.isEmpty,
                      onTap: () => _close(""),
                    ),
                    for (final room in filtered)
                      _roomTile(
                        label: room,
                        countLabel: _countLabel(widget.roomCounts[room] ?? 0),
                        selected: widget.current == room,
                        onTap: () => _close(room),
                      ),
                    if (filtered.isEmpty)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(16, 24, 16, 8),
                        child: Text(
                          "No rooms match your search.",
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Color(0xFF94A3B8),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _roomTile({
    required String label,
    required String countLabel,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return ListTile(
      dense: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      onTap: onTap,
      title: Text(
        label,
        style: TextStyle(
          fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
          color: selected ? const Color(0xFF0025CC) : const Color(0xFF0F172A),
          fontSize: 14,
        ),
      ),
      subtitle: Text(
        countLabel,
        style: const TextStyle(
          color: Color(0xFF64748B),
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
      trailing: selected
          ? const Icon(Icons.check_rounded, color: Color(0xFF0025CC), size: 20)
          : null,
    );
  }
}

class _DateTimeChip extends StatelessWidget {
  final String title;
  final String day;
  final String time;
  final VoidCallback onDay;
  final VoidCallback onTime;
  final bool isRequired;

  const _DateTimeChip({
    required this.title,
    required this.day,
    required this.time,
    required this.onDay,
    required this.onTime,
    this.isRequired = false,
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
          Text.rich(
            TextSpan(
              text: title,
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: Color(0xFF64748B),
              ),
              children: [
                if (isRequired)
                  const TextSpan(
                    text: " *",
                    style: TextStyle(
                      color: Color(0xFFEF4444),
                      fontWeight: FontWeight.w800,
                    ),
                  ),
              ],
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
  final int availableCount;
  final VoidCallback onAdd;
  final VoidCallback onLongPress;

  const _CatalogTile({
    required this.item,
    required this.availableCount,
    required this.onAdd,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final room = item.room.trim();
    final subtitle = room.isNotEmpty
        ? "$room · $availableCount available"
        : "$availableCount available";
    return InkWell(
      onTap: onAdd,
      onLongPress: onLongPress,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: const Color(0xFFF1F5F9),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                Icons.inventory_2_outlined,
                size: 17,
                color: Color(0xFF475569),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF0F172A),
                      fontSize: 14,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFF64748B),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              onPressed: onLongPress,
              tooltip: "View details",
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              icon: const Icon(
                Icons.info_outline_rounded,
                size: 18,
                color: Color(0xFF94A3B8),
              ),
            ),
            const SizedBox(width: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF0025CC).withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
              ),
              child: const Text(
                "+ Add",
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 11.5,
                  color: Color(0xFF0025CC),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CartRow extends StatelessWidget {
  final BorrowCatalogItem item;
  final int qty;
  final int maxQty;
  final VoidCallback onDecrease;
  final VoidCallback onIncrease;
  final VoidCallback onEditQty;
  final VoidCallback? onSwap;
  final VoidCallback onRemove;

  const _CartRow({
    required this.item,
    required this.qty,
    required this.maxQty,
    required this.onDecrease,
    required this.onIncrease,
    required this.onEditQty,
    this.onSwap,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final atMax = qty >= maxQty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: Color(0xFF0F172A),
                fontSize: 13.5,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Container(
            height: 34,
            decoration: BoxDecoration(
              color: const Color(0xFFF1F5F9),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                InkWell(
                  borderRadius: const BorderRadius.horizontal(
                    left: Radius.circular(10),
                  ),
                  onTap: onDecrease,
                  child: const SizedBox(
                    width: 28,
                    height: 34,
                    child: Icon(
                      Icons.remove_rounded,
                      size: 16,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                ),
                InkWell(
                  onTap: onEditQty,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                    child: Text(
                      "$qty/$maxQty",
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 12.5,
                        color: Color(0xFF0025CC),
                        decoration: TextDecoration.underline,
                        decorationStyle: TextDecorationStyle.dotted,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                InkWell(
                  borderRadius: const BorderRadius.horizontal(
                    right: Radius.circular(10),
                  ),
                  onTap: onIncrease,
                  child: SizedBox(
                    width: 28,
                    height: 34,
                    child: Icon(
                      Icons.add_rounded,
                      size: 16,
                      color: atMax
                          ? const Color(0xFFCBD5E1)
                          : const Color(0xFF0025CC),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (onSwap != null)
            IconButton(
              onPressed: onSwap,
              icon: const Icon(Icons.swap_horiz_rounded, size: 19),
              color: const Color(0xFF0025CC),
              tooltip: "Change item",
              visualDensity: VisualDensity.compact,
            ),
          IconButton(
            onPressed: onRemove,
            icon: const Icon(Icons.delete_outline_rounded, size: 19),
            color: const Color(0xFFBE123C),
            tooltip: "Remove",
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }
}

class _CartQuantityDialog extends StatefulWidget {
  final String label;
  final int initialQty;
  final int maxQty;
  final InputDecoration decoration;

  const _CartQuantityDialog({
    required this.label,
    required this.initialQty,
    required this.maxQty,
    required this.decoration,
  });

  @override
  State<_CartQuantityDialog> createState() => _CartQuantityDialogState();
}

class _CartQuantityDialogState extends State<_CartQuantityDialog> {
  static const _ink = Color(0xFF1A1A2E);
  static const _muted = Color(0xFF6B7280);
  static const _blue = Color(0xFF0025CC);
  static const _radius = 16.0;

  late final TextEditingController _ctrl;
  String? _error;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: "${widget.initialQty}");
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _close([int? result]) {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop(result);
  }

  void _apply() {
    final parsed = int.tryParse(_ctrl.text.trim());
    if (parsed == null || parsed < 1) {
      setState(() => _error = "Enter a quantity of at least 1.");
      return;
    }
    if (parsed > widget.maxQty) {
      setState(
        () => _error =
            "Only ${widget.maxQty} unit${widget.maxQty == 1 ? '' : 's'} available.",
      );
      return;
    }
    _close(parsed);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(_radius),
      ),
      title: const Text(
        "Set quantity",
        style: TextStyle(
          fontWeight: FontWeight.w800,
          fontSize: 17,
          color: _ink,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "${widget.label} (${widget.maxQty} available)",
            style: const TextStyle(
              fontSize: 13,
              color: _muted,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _ctrl,
            autofocus: true,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _apply(),
            decoration: widget.decoration,
            onChanged: (_) {
              if (_error != null) {
                setState(() => _error = null);
              }
            },
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(
              _error!,
              style: const TextStyle(
                color: Color(0xFFDC2626),
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => _close(),
          child: const Text("Cancel"),
        ),
        FilledButton(
          onPressed: _apply,
          style: FilledButton.styleFrom(backgroundColor: _blue),
          child: const Text("Apply"),
        ),
      ],
    );
  }
}

class _ChangeCartItemSheet extends StatefulWidget {
  final List<BorrowCatalogItem> options;
  final InputDecoration decoration;

  const _ChangeCartItemSheet({
    required this.options,
    required this.decoration,
  });

  @override
  State<_ChangeCartItemSheet> createState() => _ChangeCartItemSheetState();
}

class _ChangeCartItemSheetState extends State<_ChangeCartItemSheet> {
  static const _ink = Color(0xFF1A1A2E);
  static const _blue = Color(0xFF0025CC);
  static const _border = Color(0xFFE5E7EB);

  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  void _pick(BorrowCatalogItem item) {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop(item);
  }

  @override
  Widget build(BuildContext context) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final list = widget.options
        .where(
          (e) =>
              q.isEmpty ||
              e.name.toLowerCase().contains(q) ||
              e.room.toLowerCase().contains(q),
        )
        .toList();
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.58,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 10),
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE2E8F0),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 14, 20, 8),
                child: Text(
                  "Change item",
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: widget.decoration,
                ),
              ),
              Expanded(
                child: ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                  itemCount: list.length,
                  separatorBuilder: (_, _) =>
                      const Divider(height: 1, color: _border),
                  itemBuilder: (_, i) {
                    final item = list[i];
                    return ListTile(
                      title: Text(
                        item.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                          color: _ink,
                        ),
                      ),
                      trailing: const Icon(
                        Icons.swap_horiz_rounded,
                        color: _blue,
                      ),
                      onTap: () => _pick(item),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
