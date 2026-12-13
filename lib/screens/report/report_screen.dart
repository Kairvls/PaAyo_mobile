import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/computer_set_scan.dart';
import '../../services/api_service.dart';
import '../../utils/api_errors.dart';
import '../../utils/equipment_status.dart';
import '../../utils/input_limits.dart';
import '../../utils/proof_image.dart';
import '../../utils/report_status.dart';
import '../../widgets/computer_set_member_sheet.dart';
import '../qr/qr_scanner_screen.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:image_picker/image_picker.dart';
import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../widgets/coach_tour.dart';
import '../home/home_screen.dart';
class ReportScreen extends StatefulWidget {
  final String? preVerifiedEmployeeId;
  final String? preVerifiedName;

  const ReportScreen({
    super.key,
    this.preVerifiedEmployeeId,
    this.preVerifiedName,
  });

  @override
  State<ReportScreen> createState() => _ReportScreenState();
}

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

class _ReportEquipmentItem {
  final int id;
  final int roomId;
  final String locationLabel;
  final String displayLabel;
  /// Picked suggested issue; empty means the problem is only in [problemDetails] ("Other").
  final String issue;
  final String problemDetails;
  final String? openReportTicket;
  /// Raw equipment fields for uniqueness details (long-press).
  final Map<String, dynamic>? details;

  /// Quick-check answers (`{id, answer}`) given before this item was added.
  final List<Map<String, dynamic>> checks;

  /// Optional proof photo for this item (one per item, like the web).
  File? photo;

  _ReportEquipmentItem({
    required this.id,
    required this.roomId,
    required this.locationLabel,
    required this.displayLabel,
    required this.issue,
    this.problemDetails = "",
    this.openReportTicket,
    this.details,
    this.checks = const [],
  });

  int get triedChecks =>
      checks.where((check) => check["answer"] == "not_fixed").length;
}

/// Groups held computer-set members for the reporter form tree.
class _HeldComputerSet {
  final int id;
  final String tag;
  final String name;
  String roomName;
  final List<Map<String, dynamic>> items = [];

  _HeldComputerSet({
    required this.id,
    required this.tag,
    required this.name,
    required this.roomName,
  });
}

enum _QuickCheckStatus { done, fixed, cancelled }

class _QuickCheckOutcome {
  final _QuickCheckStatus status;
  final List<Map<String, dynamic>> answers;

  const _QuickCheckOutcome(this.status, [this.answers = const []]);
}

class _ReportScreenState extends State<ReportScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  /// Matches PaAyo / web Maintenance Report modal tokens.
  static const _ink = Color(0xFF1A1A2E);
  static const _muted = Color(0xFF6B7280);
  static const _soft = Color(0xFFF3F4F6);
  static const _blue = Color(0xFF0025CC);
  static const _blueSoft = Color(0xFFF3F6FF);
  static const _page = Color(0xFFFFFFFF);
  static const _amber = Color(0xFFFFF200);
  static const _border = Color(0xFFE5E7EB);
  static const _borderSoft = Color(0xFFECEFF4);
  static const _placeholder = Color(0xFF9CA3AF);
  static const _radius = 16.0;
  static const _radiusSm = 12.0;

  /// Matches web landing report modal: 15 min idle → 60s warning → close.
  static const _idleDuration = Duration(minutes: 15);
  static const _idleWarnDuration = Duration(seconds: 60);
  static const _idleClosedMessage =
      "No activity for 15 minutes. Your session was closed to protect this device. "
      "Your equipment list was kept — verify again to continue.";

  Timer? _issueSearchTimer;
  Timer? _locationSearchTimer;
  Timer? _equipmentSearchTimer;
  Timer? _idleTimer;
  bool _idleWatching = false;
  bool _idleWarningActive = false;
  DateTime? _lastActivityAt;

  /// Same cap as the web reporter (`RisWorkflow::MAX_ITEMS`).
  static const _maxReportItems = 50;

  /// Employee ID the current draft belongs to (cleared draft on a new ID).
  String? _draftOwnerId;
  final TextEditingController employeeIdController = TextEditingController();
  final TextEditingController descriptionController = TextEditingController();

  /// Step 1 (employee ID + PIN) passed; the report form (step 2) is shown.
  bool reporterVerified = false;
  String reporterName = "";
  final ApiService api = ApiService();

  final TextEditingController pinController = TextEditingController();
  final TextEditingController forgotIdController = TextEditingController();
  final FocusNode _pinFocus = FocusNode();
  bool showPin = false;
  late final AnimationController _pinShake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  bool showForgotPin = false;
  bool isVerifyingPin = false;
  bool isSendingForgot = false;
  String? gateMessage;
  _GateTone gateMessageTone = _GateTone.error;
  String? forgotMessage;
  _GateTone forgotMessageTone = _GateTone.info;
  bool _tourChecked = false;
  bool _addingItem = false;
  bool showAssigned = true;
  bool showItems = false;
  bool showDetails = false;
  /// Computer-set ids the user has collapsed in "Your held equipment".
  final Set<int> collapsedHeldSetIds = {};

  List<dynamic> suggestedIssues = [];
  int? selectedSuggestedIssueId;
  String? selectedSuggestedIssueName;

  List<dynamic> rooms = [];
  int? selectedRoomId;
  String? selectedLocation;

  List<dynamic> equipment = [];
  String? selectedEquipmentLabel;
  int? selectedEquipmentId;
  Map<String, dynamic>? selectedEquipmentDetails;

  final List<_ReportEquipmentItem> selectedItems = [];

  /// Equipment held by the verified reporter (property assignment).
  List<Map<String, dynamic>> assignedEquipment = [];

  String? locationError;
  String? equipmentError;
  String? issueError;
  String? descriptionError;
  String? itemsError;

  /// Shown under Add to report: nothing added yet, or a picked item not added.
  String? addError;

  final employeeKey = GlobalKey();
  final locationKey = GlobalKey();
  final equipmentKey = GlobalKey();
  final issueKey = GlobalKey();
  final descriptionKey = GlobalKey();
  final itemsKey = GlobalKey();
  final assignedKey = GlobalKey();
  final scanKey = GlobalKey();
  final addKey = GlobalKey();
  final submitKey = GlobalKey();

  static const _tourSeenPref = "report_tour_seen";
  static const _tourBannerHiddenPref = "report_tour_banner_hidden";

  /// Top "how to report" banner; stays until the tour is finished or dismissed.
  bool showTourBanner = false;

  final ScrollController scrollController = ScrollController();

  /// True when launched from the unified EmployeePortalScreen after PIN verify.
  bool get _isManagedByPortal => widget.preVerifiedEmployeeId != null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    loadRooms();
    _pinFocus.addListener(() {
      if (mounted) setState(() {});
    });
    scrollController.addListener(_onUserActivity);

    if (_isManagedByPortal &&
        api.hasReporterToken &&
        !api.reporterTokenExpired) {
      final verifiedId = widget.preVerifiedEmployeeId!.trim();
      employeeIdController.text = verifiedId;
      _draftOwnerId = verifiedId;
      reporterName = widget.preVerifiedName?.trim() ?? "";
      reporterVerified = true;
      _startIdleWatch();
      _loadAssignedEquipment(verifiedId);
      _tourChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _initTour();
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    // Timers may not run while the app is in the background, so measure the
    // real time away instead of just restarting the countdown.
    final last = _lastActivityAt;
    if (_idleWatching &&
        !_idleWarningActive &&
        reporterVerified &&
        last != null &&
        DateTime.now().difference(last) >= _idleDuration) {
      unawaited(_forceIdleClose());
      return;
    }
    if (reporterVerified && api.reporterTokenExpired) {
      _stopIdleWatch();
      _returnToGate(message: _reverifyMessage);
      return;
    }
    _onUserActivity();
  }

  Future<void> _initTour() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      showTourBanner = !(prefs.getBool(_tourBannerHiddenPref) ?? false);
    });
    if (prefs.getBool(_tourSeenPref) ?? false) return;
    await Future<void>.delayed(const Duration(milliseconds: 600));
    if (!mounted) return;
    await startTour();
  }

  Future<void> _hideTourBanner() async {
    setState(() => showTourBanner = false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_tourBannerHiddenPref, true);
  }

  Future<void> startTour() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final finished = await CoachTour.show(context, _tourSteps());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_tourSeenPref, true);
    if (finished && mounted) await _hideTourBanner();
    if (mounted && scrollController.hasClients) {
      scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 400),
        curve: Curves.easeInOut,
      );
    }
  }

  List<CoachStep> _tourSteps() => [
        CoachStep(
          targetKey: employeeKey,
          title: "You're verified",
          body:
              "Your employee ID was confirmed with your PIN. Close the form to sign out and verify again.",
        ),
        CoachStep(
          targetKey: assignedKey,
          title: "Your held equipment",
          body:
              "Equipment assigned to you, including computer-set components. Tap one to fill room and equipment. Units already queued for replacement stay visible but can't be reported again.",
        ),
        CoachStep(
          targetKey: scanKey,
          title: "Scan the equipment's QR",
          body:
              "The fastest way. Scan the QR sticker and the room and equipment fill in for you.",
        ),
        CoachStep(
          targetKey: locationKey,
          title: "Or choose manually",
          body:
              "Select a room (each shows N available equipment to report), then the equipment. Room only fills from held equipment or QR — not on its own. Switch rooms anytime; your report list stays.",
        ),
        CoachStep(
          targetKey: issueKey,
          title: "Pick the problem",
          body:
              "Suggested issues appear after you select equipment. Choose the one that matches.",
        ),
        CoachStep(
          targetKey: descriptionKey,
          title: "Additional details",
          body:
              "Optional notes for the selected equipment. Expand only if you need them — details alone are fine when no suggested issue fits.",
        ),
        CoachStep(
          targetKey: addKey,
          title: "Add to report",
          body:
              "Saves this equipment with its issue and details. Repeat for every unit, even from other rooms.",
        ),
        CoachStep(
          targetKey: itemsKey,
          title: "In your report",
          body:
              "Shows near your held equipment once you add something. Open it anytime — each equipment can have one photo.",
        ),
        CoachStep(
          targetKey: submitKey,
          title: "Send your report",
          body:
              "Everything goes out as one report. Priority is set automatically.",
        ),
      ];

  String _reportableCountLabel(int count) {
    if (count <= 0) return "0 available equipment to report";
    return "$count available equipment to report";
  }

  /// Room title only (count shows as subtitle in the picker).
  String formatRoomLocationLabel(dynamic room) {
    final map = room is Map ? Map<String, dynamic>.from(room) : <String, dynamic>{};
    var location = (map["location"]?.toString() ?? "").trim();
    // Strip any count the API already appended (emoji / Eq. N).
    location = location
        .replaceFirst(RegExp(r'\s*[•·]\s*📦\s*\d+\s*$'), "")
        .replaceFirst(RegExp(r'\s*📦\s*\d+\s*$'), "")
        .replaceFirst(RegExp(r'\s*-\s*Eq\.\s*\d+\s*$'), "")
        .replaceFirst(
          RegExp(
            r'\s*[•·]\s*\d+\s+available (?:equipment|items?) to report\s*$',
            caseSensitive: false,
          ),
          "",
        )
        .replaceFirst(
          RegExp(
            r'\s*[•·]\s*\d+\s+available to report\s*$',
            caseSensitive: false,
          ),
          "",
        )
        .trim();
    if (location.isNotEmpty) return location;
    final name = (map["room_name"]?.toString() ?? "").trim();
    return name.isNotEmpty ? name : "Room";
  }

  String formatRoomCountSubtitle(dynamic room) {
    final map = room is Map ? Map<String, dynamic>.from(room) : <String, dynamic>{};
    final count = int.tryParse(map["equipment_count"]?.toString() ?? "") ?? 0;
    return _reportableCountLabel(count);
  }

  String formatEquipmentLabel(dynamic item) {
    final map = item is Map ? Map<String, dynamic>.from(item) : <String, dynamic>{};
    final baseName = (map["equipment_name"]?.toString() ?? "Equipment").trim();
    final role = (map["computer_set_member_role"]?.toString() ?? "").trim();
    final name = role.isEmpty
        ? baseName
        : "$baseName · ${role.replaceAll("_", " ")}";

    final assetTag = formatEquipmentAssetTag(
      map["equipment_asset_tag"]?.toString(),
    );
    final serial = (map["equipment_serial_number"]?.toString() ?? "").trim();
    final code = _equipmentCode(map["equipment_id"]);

    final unique = assetTag.isNotEmpty
        ? assetTag
        : serial.isNotEmpty
            ? "SN: $serial"
            : (code ?? "");

    return unique.isEmpty ? name : "$name · $unique";
  }

  String? _equipmentCode(dynamic rawId) {
    final id = int.tryParse(rawId?.toString() ?? "");
    if (id == null) return null;
    return "EQ-${id.toString().padLeft(6, "0")}";
  }

  int? _equipmentIdOf(dynamic item) {
    if (item is! Map) return null;
    return int.tryParse(item["equipment_id"]?.toString() ?? "");
  }

  String? _openReportTicketOf(dynamic item) {
    if (item is! Map) return null;
    final ticket = item["open_report_ticket_code"]?.toString().trim() ?? "";
    return ticket.isEmpty ? null : ticket;
  }

  Set<int> get _addedEquipmentIds => selectedItems.map((e) => e.id).toSet();

  List<dynamic> get _availableEquipment => equipment.where((item) {
        final id = _equipmentIdOf(item);
        if (id == null) return true;
        return !_addedEquipmentIds.contains(id);
      }).toList();

  Map<String, dynamic>? _detailsFromEquipment(dynamic item) {
    if (item is! Map) return null;
    return Map<String, dynamic>.from(item);
  }

  List<(String, String)> _uniquenessRows({
    Map<String, dynamic>? details,
    String? displayLabel,
    String? issue,
    String? problemDetails,
  }) {
    final rows = <(String, String)>[];
    final map = details ?? <String, dynamic>{};

    void add(String label, dynamic value) {
      final text = value?.toString().trim() ?? "";
      if (text.isEmpty || text == "null" || text == "—") return;
      rows.add((label, text));
    }

    add("Name", map["equipment_name"] ?? displayLabel);
    add("Classification", map["equipment_category_name"] ?? map["category"]);
    add("Asset tag", normalizeEquipmentAssetTag(map["equipment_asset_tag"]?.toString()));
    add("Serial number", map["equipment_serial_number"]);
    add("Brand", map["equipment_brand_name"]);
    add("Model", map["equipment_model"]);
    add("Equipment ID", _equipmentCode(map["equipment_id"]));
    add("Open report", map["open_report_ticket_code"]);
    add("Report status", ReportStatuses.label(map["open_report_status"]?.toString()));

    if (issue != null && issue.trim().isNotEmpty) {
      add("Issue", issue);
    }
    add("Details", problemDetails);

    if (rows.isEmpty && (displayLabel ?? "").trim().isNotEmpty) {
      add("Label", displayLabel);
    }

    return rows;
  }

  Future<void> showEquipmentDetailsDialog({
    required String title,
    Map<String, dynamic>? details,
    String? displayLabel,
    String? issue,
    String? problemDetails,
  }) async {
    final rows = _uniquenessRows(
      details: details,
      displayLabel: displayLabel,
      issue: issue,
      problemDetails: problemDetails,
    );

    if (!mounted) return;

    await showDialog<void>(
      context: context,
      barrierColor: const Color(0x660F172A),
      builder: (dialogContext) {
        return Dialog(
          backgroundColor: Colors.white,
          elevation: 0,
          insetPadding: const EdgeInsets.symmetric(horizontal: 28),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(_radius),
            side: const BorderSide(color: _border),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 22, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: _soft,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: _border),
                      ),
                      child: const Icon(
                        Icons.info_outline_rounded,
                        color: _ink,
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                              color: _ink,
                            ),
                          ),
                          const SizedBox(height: 2),
                          const Text(
                            "Hold to verify uniqueness",
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: _muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                if (rows.isEmpty)
                  const Text(
                    "No additional details available.",
                    style: TextStyle(
                      color: _muted,
                      fontWeight: FontWeight.w500,
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.of(context).size.height * 0.45,
                    ),
                    child: SingleChildScrollView(
                      child: Column(
                        children: rows.map((row) {
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: 110,
                                  child: Text(
                                    row.$1,
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: _muted,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: SelectableText(
                                    row.$2,
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      color: _ink,
                                      height: 1.35,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: FilledButton(
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    style: FilledButton.styleFrom(
                      backgroundColor: _blue,
                      foregroundColor: Colors.white,
                      elevation: 0,
                      shadowColor: Colors.transparent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(_radius),
                      ),
                    ),
                    child: const Text(
                      "Close",
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  String get _draftIssue => selectedSuggestedIssueName?.trim() ?? "";

  String get _draftDetails => descriptionController.text.trim();

  /// Details describe one item, so the box only opens once equipment is chosen.
  bool get _canWriteDetails => selectedEquipmentId != null;

  bool get _draftPicked => selectedEquipmentId != null;

  /// Ready once the item has equipment plus an issue or details.
  bool get _draftReady =>
      _draftPicked && (_draftIssue.isNotEmpty || _draftDetails.isNotEmpty);

  /// Submit sends only the added list; picking an issue alone isn't enough.
  bool get _canSubmit => selectedItems.isNotEmpty;

  bool _submitFlowActive = false;

  Future<void> _onSubmitPressed() async {
    if (_submitFlowActive) return;
    _submitFlowActive = true;
    try {
      if (api.reporterTokenExpired) {
        _returnToGate(message: _reverifyMessage);
        return;
      }
      if (await validateFormForSubmit()) {
        await confirmSubmitReport();
      }
    } finally {
      _submitFlowActive = false;
    }
  }

  /// Faded until ready but still tappable, so the reporter is told what's missing.
  Widget _addToReportButton() {
    final ready = _draftReady;
    return Column(
      children: [
        AnimatedOpacity(
          duration: const Duration(milliseconds: 150),
          opacity: ready ? 1 : 0.45,
          child: SizedBox(
            width: double.infinity,
            height: 48,
            child: OutlinedButton.icon(
              onPressed: () => addEquipmentItem(),
              style: OutlinedButton.styleFrom(
                backgroundColor: const Color(0xFFEEF2FF),
                foregroundColor: _blue,
                side: const BorderSide(color: Color(0xFFC7D2FE), width: 1.5),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(_radius),
                ),
              ),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text(
                "Add to report",
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
        if (addError != null) ...[
          const SizedBox(height: 8),
          Text(
            addError!,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: Color(0xFFEF4444),
              height: 1.4,
            ),
          ),
        ] else if (!ready) ...[
          const SizedBox(height: 8),
          Text(
            _draftPicked
                ? "Pick a suggested issue or describe the problem."
                : "Pick the equipment first.",
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
          ),
        ],
      ],
    );
  }

  String _issueLabel(_ReportEquipmentItem item) =>
      item.issue.isEmpty ? "Other" : item.issue;

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.of(context).padding.top;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark, // Android: dark icons on white
        statusBarBrightness: Brightness.light, // iOS: dark icons on white
        systemNavigationBarColor: Colors.white,
        systemNavigationBarIconBrightness: Brightness.dark,
      ),
      child: PopScope(
        canPop: !reporterVerified,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop || !reporterVerified) return;
          unawaited(_confirmCloseToPhase1());
        },
        child: Scaffold(
      backgroundColor: _page,
      body: !reporterVerified
          ? _buildGate(topInset)
          : Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) => _onUserActivity(),
              onPointerMove: (_) => _onUserActivity(),
              child: SingleChildScrollView(
        controller: scrollController,
        padding: EdgeInsets.fromLTRB(20, topInset + 16, 20, 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Header (web modal mobile) ──
            Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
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
                  "REPORT EQUIPMENT",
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
                  child: const Icon(
                    Icons.edit_note_rounded,
                    color: Colors.white,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                const Expanded(
                  child: Text(
                    "Report Problem",
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.4,
                      height: 1.15,
                      color: _ink,
                    ),
                  ),
                ),
                Material(
                  color: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: const BorderSide(color: Color(0xFFE8ECF4)),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: startTour,
                    child: const Tooltip(
                      message: "How to report",
                      child: SizedBox(
                        width: 36,
                        height: 36,
                        child: Icon(
                          Icons.help_outline_rounded,
                          size: 18,
                          color: _blue,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Material(
                  color: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: const BorderSide(color: Color(0xFFE8ECF4)),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: () => unawaited(_confirmCloseToPhase1()),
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
                          color: const Color(0xFF6B7280),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (showTourBanner) ...[
              const SizedBox(height: 16),
              _tourBanner(),
            ],
            const SizedBox(height: 22),

            // ── Reporter ──
            KeyedSubtree(key: employeeKey, child: _reporterCard()),
            if (_heldVisibleEquipment.isNotEmpty) ...[
              const SizedBox(height: 8),
              KeyedSubtree(key: assignedKey, child: _assignedEquipmentBox()),
            ],
            // Cart stays near the top so staged items are easy to see.
            KeyedSubtree(
              key: itemsKey,
              child: selectedItems.isEmpty
                  ? const SizedBox.shrink()
                  : Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: _reportItemsBox(),
                    ),
            ),

            const SizedBox(height: 20),

            // ── Room & equipment ──
            _buildSectionTitle("Room & equipment"),
            const SizedBox(height: 8),
            KeyedSubtree(key: scanKey, child: _scanQrButton()),
            const SizedBox(height: 10),
            Row(
              children: [
                const Expanded(child: Divider(color: _border)),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    "or choose manually",
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: _muted.withValues(alpha: 0.9),
                    ),
                  ),
                ),
                const Expanded(child: Divider(color: _border)),
              ],
            ),
            const SizedBox(height: 10),
            if (_heldVisibleEquipment.any(_heldCanReport)) ...[
              _heldQuickPickStrip(),
              const SizedBox(height: 10),
            ],
            KeyedSubtree(
              key: locationKey,
              child: Container(
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(_radius),
                  border: Border.all(color: _border),
                ),
                child: Column(
                  children: [
                    _selectRow(
                      icon: Icons.location_on_outlined,
                      value: selectedLocation,
                      placeholder: "Select room",
                      errorText: locationError,
                      onTap: () {
                        showSelectionPicker(
                          title: "Select room",
                          searchHint: "Search rooms",
                          items: rooms,
                          selectedItem: selectedRoomId,
                          label: formatRoomLocationLabel,
                          subtitle: formatRoomCountSubtitle,
                          idOf: (room) =>
                              int.tryParse(room["room_id"]?.toString() ?? ""),
                          onSelected: (room) {
                            locationError = null;
                            setState(() {
                              selectedLocation = formatRoomLocationLabel(room);
                              selectedRoomId = int.tryParse(
                                room["room_id"]?.toString() ?? "",
                              );
                              selectedEquipmentLabel = null;
                              selectedEquipmentId = null;
                              selectedEquipmentDetails = null;
                              selectedSuggestedIssueId = null;
                              selectedSuggestedIssueName = null;
                              suggestedIssues.clear();
                              descriptionController.clear();
                              showDetails = false;
                              itemsError = null;
                            });
                            if (selectedRoomId != null) {
                              loadEquipment(selectedRoomId!);
                            }
                          },
                        );
                      },
                    ),
                    const Divider(height: 1, thickness: 1, color: _border),
                    KeyedSubtree(
                      key: equipmentKey,
                      child: _selectRow(
                        icon: Icons.monitor_outlined,
                        value: selectedEquipmentLabel,
                        placeholder: "Select Equipment",
                        errorText: equipmentError,
                        onTap: () {
                          if (selectedRoomId == null) {
                            setState(() {
                              locationError = "Please select a room first.";
                            });
                            scrollToField(locationKey);
                            return;
                          }
                          showSelectionPicker(
                            title: "Select equipment",
                            searchHint: "Search equipment",
                            items: _availableEquipment,
                            selectedItem: selectedEquipmentId,
                            label: formatEquipmentLabel,
                            idOf: _equipmentIdOf,
                            enableLongPressDetails: true,
                            enableCategoryFilter: true,
                            onSelected: (item) {
                              equipmentError = null;
                              final id = _equipmentIdOf(item);
                              setState(() {
                                selectedEquipmentLabel =
                                    formatEquipmentLabel(item);
                                selectedEquipmentId = id;
                                selectedEquipmentDetails =
                                    _detailsFromEquipment(item);
                                selectedSuggestedIssueId = null;
                                selectedSuggestedIssueName = null;
                              });
                              if (id != null) loadSuggestedIssues(id);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 18),

            // ── Suggested issues ──
            _buildSectionTitle(
              "Suggested issues (${suggestedIssues.length})",
            ),
            const SizedBox(height: 8),
            KeyedSubtree(
              key: issueKey,
              child: Container(
                width: double.infinity,
                constraints: BoxConstraints(
                  minHeight: suggestedIssues.isEmpty ? 64 : 0,
                ),
                padding: suggestedIssues.isEmpty
                    ? const EdgeInsets.symmetric(horizontal: 14, vertical: 12)
                    : const EdgeInsets.fromLTRB(10, 10, 0, 10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(_radiusSm),
                  border: Border.all(color: _border),
                ),
                child: suggestedIssues.isEmpty
                    ? Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Text(
                            "Select equipment first to see suggested issues.",
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: _placeholder,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              height: 1.4,
                            ),
                          ),
                          if (issueError != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              issueError!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Color(0xFFEF4444),
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: suggestedIssues.map((issue) {
                                final id = int.tryParse(
                                  issue["issue_template_id"]?.toString() ??
                                      "",
                                );
                                final name = issue["issue_template_name"]
                                        ?.toString() ??
                                    "";
                                final selected =
                                    selectedSuggestedIssueId == id;
                                return Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: Material(
                                    color: selected
                                        ? _amber
                                        : _blueSoft,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(999),
                                      side: BorderSide(
                                        color: selected
                                            ? Colors.transparent
                                            : const Color(0xFFE0E7FF),
                                      ),
                                    ),
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(999),
                                      onTap: () {
                                        setState(() {
                                          if (selected) {
                                            selectedSuggestedIssueId = null;
                                            selectedSuggestedIssueName = null;
                                          } else {
                                            selectedSuggestedIssueId = id;
                                            selectedSuggestedIssueName = name;
                                            issueError = null;
                                            descriptionError = null;
                                          }
                                        });
                                      },
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 14,
                                          vertical: 10,
                                        ),
                                        child: Text(
                                          name,
                                          style: TextStyle(
                                            fontWeight: FontWeight.w600,
                                            fontSize: 13,
                                            color: selected
                                                ? _ink
                                                : _blue,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                );
                              }).toList(),
                            ),
                          ),
                          if (issueError != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(
                                issueError!,
                                style: const TextStyle(
                                  color: Color(0xFFEF4444),
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
            ),

            const SizedBox(height: 16),

            // ── Additional details (collapsible) ──
            KeyedSubtree(
              key: descriptionKey,
              child: _additionalDetailsBox(),
            ),

            // ── Add to report: last step for each item ──
            const SizedBox(height: 16),
            KeyedSubtree(key: addKey, child: _addToReportButton()),

            const SizedBox(height: 28),

            SizedBox(
              key: submitKey,
              width: double.infinity,
              height: 52,
              child: FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: _blue,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: const Color(0xFFCBD5E1),
                  disabledForegroundColor: Colors.white,
                  elevation: 0,
                  shadowColor: _blue.withValues(alpha: 0.18),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                onPressed: _canSubmit ? _onSubmitPressed : null,
                icon: const Icon(Icons.send_rounded, size: 18),
                label: Text(
                  selectedItems.isEmpty
                      ? "Submit Report"
                      : "Submit Report (${selectedItems.length})",
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15.5,
                  ),
                ),
              ),
            ),
            if (!_canSubmit) ...[
              const SizedBox(height: 8),
              const Center(
                child: Text(
                  "Add at least one equipment to submit.",
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: Color(0xFF94A3B8)),
                ),
              ),
            ],
            const SizedBox(height: 8),
            Center(
              child: TextButton(
                onPressed: () => unawaited(_confirmCloseToPhase1()),
                child: const Text(
                  "Cancel",
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: Color(0xFF6B7280),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      ),
      ),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopIdleWatch();
    scrollController.removeListener(_onUserActivity);
    if (!_isManagedByPortal) {
      unawaited(api.logoutReporter());
    }
    employeeIdController.dispose();
    pinController.dispose();
    forgotIdController.dispose();
    _pinFocus.dispose();
    _pinShake.dispose();
    descriptionController.dispose();
    scrollController.dispose();
    _issueSearchTimer?.cancel();
    _locationSearchTimer?.cancel();
    _equipmentSearchTimer?.cancel();
    super.dispose();
  }

  void _startIdleWatch() {
    _idleWatching = true;
    _idleWarningActive = false;
    _resetIdleTimer();
  }

  void _stopIdleWatch() {
    _idleWatching = false;
    _idleWarningActive = false;
    _idleTimer?.cancel();
    _idleTimer = null;
  }

  void _onUserActivity() {
    if (!_idleWatching || _idleWarningActive || !reporterVerified) return;
    _resetIdleTimer();
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    if (!_idleWatching || _idleWarningActive) return;
    _lastActivityAt = DateTime.now();
    _idleTimer = Timer(_idleDuration, () {
      unawaited(_runIdleWarningFlow());
    });
  }

  Future<void> _runIdleWarningFlow() async {
    if (!_idleWatching || _idleWarningActive || !mounted || !reporterVerified) {
      return;
    }

    _idleWarningActive = true;
    _idleTimer?.cancel();

    Timer? countdown;
    final stay = await showDialog<bool>(
      context: context,
      barrierDismissible: true,
      barrierColor: const Color(0xBF0B1220),
      builder: (dialogContext) {
        var secondsLeft = _idleWarnDuration.inSeconds;

        return StatefulBuilder(
          builder: (context, setDialogState) {
            countdown ??= Timer.periodic(const Duration(seconds: 1), (timer) {
              if (!dialogContext.mounted) {
                timer.cancel();
                return;
              }
              secondsLeft -= 1;
              if (secondsLeft <= 0) {
                timer.cancel();
                Navigator.of(dialogContext).pop(false);
                return;
              }
              setDialogState(() {});
            });

            return Dialog(
              backgroundColor: Colors.white,
              elevation: 0,
              insetPadding: const EdgeInsets.symmetric(horizontal: 28),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(_radius),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 22, 22, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "REPORT SECURITY",
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                        color: _muted,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      "Still there?",
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: _ink,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      "No activity detected for 15 minutes. This report form will close in "
                      "$secondsLeft seconds to protect your session on this device.",
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: _muted,
                        height: 1.4,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () {
                              countdown?.cancel();
                              Navigator.of(dialogContext).pop(false);
                            },
                            style: OutlinedButton.styleFrom(
                              foregroundColor: _muted,
                              side: const BorderSide(color: _border),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(_radiusSm),
                              ),
                              minimumSize: const Size.fromHeight(44),
                            ),
                            child: const Text(
                              "Close now",
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton(
                            onPressed: () {
                              countdown?.cancel();
                              Navigator.of(dialogContext).pop(true);
                            },
                            style: FilledButton.styleFrom(
                              backgroundColor: _blue,
                              foregroundColor: Colors.white,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(_radiusSm),
                              ),
                              minimumSize: const Size.fromHeight(44),
                            ),
                            child: const Text(
                              "Yes",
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
      },
    );

    countdown?.cancel();
    _idleWarningActive = false;

    if (!mounted) return;

    // Keep reporting, or dismiss barrier → stay open (same as web).
    if (stay == true || stay == null) {
      if (_idleWatching && reporterVerified) {
        _resetIdleTimer();
      }
      return;
    }

    await _forceIdleClose();
  }

  Future<void> _forceIdleClose() async {
    _stopIdleWatch();
    unawaited(api.logoutReporter());
    if (!mounted) return;

    // Close any open dialogs (idle warning, pickers, etc.) without leaving the page.
    Navigator.of(context).popUntil((route) => route is! PopupRoute);

    if (!mounted) return;
    _returnToGate(
      clearId: true,
      clearDraft: true,
      message: _idleClosedMessage,
      tone: _GateTone.warn,
    );
  }

  /// Adds the equipment being filled in. Returns true when it was added.
  Future<bool> addEquipmentItem() async {
    setState(() {
      equipmentError = null;
      issueError = null;
      descriptionError = null;
      itemsError = null;
      addError = null;
    });

    if (selectedRoomId == null) {
      setState(() => locationError = "Please select a room.");
      scrollToField(locationKey);
      return false;
    }

    // Validate equipment first so issue errors don't show before a selection.
    if (selectedEquipmentId == null ||
        (selectedEquipmentLabel ?? "").trim().isEmpty) {
      setState(() {
        equipmentError = "Please select equipment.";
        issueError = null;
        descriptionError = null;
      });
      scrollToField(equipmentKey);
      return false;
    }

    final exists = selectedItems.any((item) => item.id == selectedEquipmentId);
    if (exists) {
      setState(() => equipmentError = "That equipment is already added.");
      scrollToField(equipmentKey);
      return false;
    }

    if (selectedItems.length >= _maxReportItems) {
      setState(
        () => itemsError =
            "A report can have up to $_maxReportItems equipment. "
            "Submit this one, then start another.",
      );
      scrollToField(itemsKey);
      return false;
    }

    if (_draftIssue.isEmpty && _draftDetails.isEmpty) {
      _showMissingIssueError();
      return false;
    }

    final equipmentId = selectedEquipmentId!;
    final issue = _draftIssue;
    var checkAnswers = <Map<String, dynamic>>[];

    if (issue.isNotEmpty) {
      if (_addingItem) return false;
      _addingItem = true;
      try {
        FocusManager.instance.primaryFocus?.unfocus();
        final checks = await api.getIssueChecks(equipmentId, issue);
        if (!mounted) return false;
        if (checks.isNotEmpty) {
          final outcome = await _showQuickChecks(
            equipmentId: equipmentId,
            name: _equipmentNameOf(selectedEquipmentDetails) ??
                selectedEquipmentLabel!,
            issue: issue,
            checks: checks,
          );
          if (!mounted) return false;
          if (outcome.status == _QuickCheckStatus.cancelled) return false;
          if (outcome.status == _QuickCheckStatus.fixed) {
            _clearListedDraft();
            return false;
          }
          checkAnswers = outcome.answers;
        }
      } finally {
        _addingItem = false;
      }
      // The picker may have changed while the checks were open.
      if (selectedEquipmentId != equipmentId) return false;
    }

    final cappedIssue = issue.length > InputLimits.issue
        ? issue.substring(0, InputLimits.issue)
        : issue;
    final cappedDetails = _draftDetails.length > InputLimits.problemDetails
        ? _draftDetails.substring(0, InputLimits.problemDetails)
        : _draftDetails;

    final item = _ReportEquipmentItem(
      roomId: selectedRoomId!,
      locationLabel: selectedLocation ?? "",
      id: equipmentId,
      displayLabel: selectedEquipmentLabel!,
      issue: cappedIssue,
      problemDetails: cappedDetails,
      openReportTicket: _openReportTicketOf(selectedEquipmentDetails ?? {}),
      details: selectedEquipmentDetails,
      checks: checkAnswers,
    );
    setState(() {
      if (selectedItems.isEmpty) showItems = true;
      selectedItems.add(item);
    });
    _clearListedDraft();

    if (!showItems) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(
              "Added ${_itemShortName(item)} · ${selectedItems.length} in your report.",
            ),
          ),
        );
    }
    return true;
  }

  void _clearListedDraft() {
    setState(() {
      selectedEquipmentId = null;
      selectedEquipmentLabel = null;
      selectedEquipmentDetails = null;
      selectedSuggestedIssueId = null;
      selectedSuggestedIssueName = null;
      suggestedIssues.clear();
      descriptionController.clear();
      showDetails = false;
      addError = null;
    });
  }

  Widget _additionalDetailsBox() {
    final canWrite = _canWriteDetails;
    final draft = descriptionController.text.trim();
    final subtitle = !canWrite
        ? "Select equipment first"
        : draft.isEmpty
            ? "Optional · tap to add notes"
            : draft;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(_radiusSm),
        border: Border.all(
          color: descriptionError != null
              ? const Color(0xFFFECACA)
              : _border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(_radiusSm),
            onTap: !canWrite
                ? null
                : () => setState(() => showDetails = !showDetails),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              child: Row(
                children: [
                  Icon(
                    Icons.notes_rounded,
                    size: 18,
                    color: canWrite ? _blue : _placeholder,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          "Additional details",
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: _ink,
                          ),
                        ),
                        if (!showDetails) ...[
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: descriptionError != null
                                  ? const Color(0xFFEF4444)
                                  : _placeholder,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  Icon(
                    showDetails
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: canWrite ? _muted : _placeholder,
                  ),
                ],
              ),
            ),
          ),
          if (showDetails && canWrite) ...[
            const Divider(height: 1, color: _border),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: TextField(
                controller: descriptionController,
                enabled: canWrite,
                autofocus: true,
                maxLines: 4,
                maxLength: InputLimits.problemDetails,
                inputFormatters: [
                  LengthLimitingTextInputFormatter(InputLimits.problemDetails),
                ],
                buildCounter: (
                  context, {
                  required currentLength,
                  required isFocused,
                  maxLength,
                }) =>
                    null,
                style: const TextStyle(
                  fontSize: 15,
                  height: 1.5,
                  fontWeight: FontWeight.w500,
                  color: _ink,
                ),
                decoration: _fieldDecoration(
                  hintText: "Describe this equipment's problem...",
                  errorText: descriptionError,
                  contentPadding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                ),
                onChanged: (_) {
                  setState(() {
                    if (descriptionController.text.trim().isNotEmpty) {
                      descriptionError = null;
                      issueError = null;
                    }
                  });
                },
              ),
            ),
          ] else if (descriptionError != null && !showDetails)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Text(
                descriptionError!,
                style: const TextStyle(
                  color: Color(0xFFEF4444),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
        ],
      ),
    );
  }

  String? _equipmentNameOf(Map<String, dynamic>? details) {
    final name = details?["equipment_name"]?.toString().trim() ?? "";
    return name.isEmpty ? null : name;
  }

  /// Walks the reporter through the issue's quick checks, like the web.
  Future<_QuickCheckOutcome> _showQuickChecks({
    required int equipmentId,
    required String name,
    required String issue,
    required List<Map<String, dynamic>> checks,
  }) async {
    final outcome = await showDialog<_QuickCheckOutcome>(
      context: context,
      barrierDismissible: true,
      barrierColor: const Color(0x660F172A),
      builder: (_) => _QuickChecksDialog(
        name: name,
        issue: issue,
        checks: checks,
        onFixed: (checkId) => api.reportSelfFixed(
          equipmentId: equipmentId,
          checkId: checkId,
        ),
      ),
    );
    return outcome ?? const _QuickCheckOutcome(_QuickCheckStatus.cancelled);
  }

  void _showMissingIssueError() {
    const message =
        "Select a suggested issue or describe the problem before adding.";
    setState(() {
      issueError = message;
      descriptionError = message;
      showDetails = true;
    });
    scrollToField(descriptionKey);
  }

  void _setGateMessage(String? message, [_GateTone tone = _GateTone.error]) {
    setState(() {
      gateMessage = message;
      gateMessageTone = tone;
    });
  }

  /// Step 1 → step 2: the server checks the employee ID and PIN.
  Future<void> _submitPin() async {
    if (isVerifyingPin) return;
    final employeeId = employeeIdController.text.trim();
    final pin = pinController.text.trim();

    if (employeeId.isEmpty) {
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
    });

    final result = await api.verifyReporterPin(employeeId, pin);
    if (!mounted) return;

    final reporter = result["reporter"];
    if (result["success"] == true && reporter is Map) {
      final verifiedId =
          (reporter["reporter_employee_id"]?.toString() ?? employeeId).trim();
      employeeIdController.text = verifiedId;
      pinController.clear();
      setState(() {
        isVerifyingPin = false;
        showPin = false;
      });

      final previousOwner = _draftOwnerId;
      final ownerChanged = previousOwner != null &&
          previousOwner.toUpperCase() != verifiedId.toUpperCase();
      _draftOwnerId = verifiedId;
      setState(() {
        reporterVerified = true;
        reporterName = reporter["reporter_full_name"]?.toString().trim() ?? "";
        assignedEquipment = [];
        collapsedHeldSetIds.clear();
        // A kept draft belongs to the previous reporter only.
        if (ownerChanged) _clearReportDraftFields();
      });
      if (ownerChanged) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(
              "Different employee ID — the previous report list was cleared.",
            ),
          ),
        );
      }
      _startIdleWatch();
      _loadAssignedEquipment(verifiedId);
      if (!_tourChecked) {
        _tourChecked = true;
        _initTour();
      }
      return;
    }

    pinController.clear();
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
    forgotIdController.text = employeeIdController.text.trim();
    setState(() {
      showForgotPin = true;
      forgotMessage = null;
      gateMessage = null;
    });
  }

  void _backToVerify() {
    if (employeeIdController.text.trim().isEmpty) {
      employeeIdController.text = forgotIdController.text.trim();
    }
    setState(() => showForgotPin = false);
  }

  Future<void> _sendForgotPin() async {
    if (isSendingForgot) return;
    final employeeId = forgotIdController.text.trim();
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

    final result = await api.forgotReporterPin(employeeId);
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

  /// True when the reporter has started filling the form or staged equipment.
  bool get _hasReportAction {
    if (selectedItems.isNotEmpty) return true;
    if (selectedRoomId != null) return true;
    if (selectedEquipmentId != null) return true;
    if (selectedSuggestedIssueId != null) return true;
    if (descriptionController.text.trim().isNotEmpty) return true;
    return false;
  }

  /// Ask before leaving when the form already has action; otherwise leave right away.
  /// Same discard design/logic as borrow — report copy only differs.
  Future<void> _confirmCloseToPhase1() async {
    if (!reporterVerified || !mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();

    if (!_hasReportAction) {
      _closeToPhase1();
      return;
    }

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
                  "You'll need to verify again. Your report list and "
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
    _closeToPhase1();
  }

  /// Leave the report form: back to Choice Hub if managed by portal,
  /// otherwise sign out and go back to landing.
  void _closeToPhase1() {
    if (_isManagedByPortal) {
      FocusManager.instance.primaryFocus?.unfocus();
      _stopIdleWatch();
      if (mounted) Navigator.of(context).pop();
      return;
    }
    unawaited(api.logoutReporter());
    _leaveToLanding();
  }

  void _leaveToLanding() {
    FocusManager.instance.primaryFocus?.unfocus();
    _stopIdleWatch();
    goToLanding(context, page: HomeScreen.portalPage);
  }

  void _clearReportDraftFields() {
    descriptionController.clear();
    selectedRoomId = null;
    selectedLocation = null;
    selectedEquipmentLabel = null;
    selectedEquipmentId = null;
    selectedEquipmentDetails = null;
    selectedSuggestedIssueId = null;
    selectedSuggestedIssueName = null;
    suggestedIssues.clear();
    equipment.clear();
    selectedItems.clear();
    showItems = false;
    showDetails = false;
    showAssigned = true;
    locationError = null;
    equipmentError = null;
    issueError = null;
    descriptionError = null;
    itemsError = null;
    addError = null;
  }

  /// Back to step 1. Pass [clearDraft] when leaving so a later login starts fresh.
  void _returnToGate({
    bool clearId = false,
    bool clearDraft = false,
    String? message,
    _GateTone tone = _GateTone.error,
  }) {
    _stopIdleWatch();
    api.clearReporterToken();
    if (_isManagedByPortal) {
      if (mounted) {
        Navigator.of(context).pop(message ?? _reverifyMessage);
      }
      return;
    }
    if (clearId) employeeIdController.clear();
    pinController.clear();
    setState(() {
      reporterVerified = false;
      reporterName = "";
      assignedEquipment = [];
      collapsedHeldSetIds.clear();
      showForgotPin = false;
      showPin = false;
      gateMessage = message;
      gateMessageTone = tone;
      if (clearDraft) _clearReportDraftFields();
    });
  }

  Future<void> _loadAssignedEquipment(String employeeId) async {
    final result = await api.getAssignedEquipment(employeeId);
    if (!mounted ||
        !reporterVerified ||
        employeeIdController.text.trim() != employeeId) {
      return;
    }
    if (result.pinRequired) {
      _returnToGate(message: _reverifyMessage);
      return;
    }
    setState(() {
      assignedEquipment = result.equipment;
      collapsedHeldSetIds.clear();
      showAssigned = result.equipment.isNotEmpty;
    });
    // Do not auto-select room — only fill from QR / held pick / manual choice.
  }

  bool _heldCanReport(Map<String, dynamic> item) {
    if (item.containsKey("can_report")) {
      return item["can_report"] == true || item["can_report"] == 1;
    }
    return (item["room_id"]?.toString() ?? "").trim().isNotEmpty;
  }

  String _heldItemLabel(Map<String, dynamic> item) {
    final role =
        (item["computer_set_member_role"]?.toString() ?? "").trim();
    final name =
        (item["equipment_name"]?.toString() ?? "Equipment").trim();
    if (role.isEmpty) return name;
    return "$name · ${role.replaceAll("_", " ")}";
  }

  String _heldItemMeta(Map<String, dynamic> item) {
    final tag = formatEquipmentAssetTag(
      item["equipment_asset_tag"]?.toString(),
    );
    final ticket = _openReportTicketOf(item);
    final block = !_heldCanReport(item)
        ? (item["report_block_reason"]?.toString().trim().isNotEmpty == true
            ? item["report_block_reason"].toString().trim()
            : "Not reportable")
        : null;
    return [
      if (tag.isNotEmpty) tag,
      if (ticket != null) "Open report: $ticket",
      if (block != null) block,
    ].join(" · ");
  }

  List<Map<String, dynamic>> get _heldVisibleEquipment => assignedEquipment
      .where((item) => (item["room_id"]?.toString() ?? "").trim().isNotEmpty)
      .toList();

  Future<void> pickAssignedEquipment(Map<String, dynamic> item) async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!_heldCanReport(item)) {
      final reason = item["report_block_reason"]?.toString().trim();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(
            (reason == null || reason.isEmpty)
                ? "That held item cannot be reported right now."
                : reason,
          ),
        ),
      );
      return;
    }
    final id = _equipmentIdOf(item);
    if (id != null && _addedEquipmentIds.contains(id)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text("That equipment is already in your list."),
        ),
      );
      return;
    }
    final error = await _selectEquipmentItem(item);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          error ??
              "${_heldItemLabel(item)} selected. "
                  "Choose an issue or describe the problem, then tap Add.",
        ),
      ),
    );
  }

  Future<void> loadRooms() async {
    try {
      final data = await api.getRooms();
      if (!mounted) return;
      setState(() => rooms = data);
    } catch (_) {}
  }

  Future<void> loadEquipment(int roomId) async {
    final data = await api.getEquipment(roomId);
    // A newer room pick (or QR / held pick) may have replaced this one.
    if (!mounted || selectedRoomId != roomId) return;
    setState(() {
      equipment = data;
      selectedEquipmentLabel = null;
      selectedEquipmentId = null;
      selectedEquipmentDetails = null;
    });
  }

  Widget _tourBanner() {
    return Material(
      color: _blueSoft,
      borderRadius: BorderRadius.circular(_radiusSm),
      child: InkWell(
        borderRadius: BorderRadius.circular(_radiusSm),
        onTap: startTour,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
          child: Row(
            children: [
              const Icon(
                Icons.tips_and_updates_outlined,
                size: 18,
                color: _blue,
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  "New here? See how to report",
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: _blue,
                  ),
                ),
              ),
              IconButton(
                onPressed: _hideTourBanner,
                tooltip: "Dismiss",
                visualDensity: VisualDensity.compact,
                icon: const Icon(
                  Icons.close_rounded,
                  size: 18,
                  color: _muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Verified reporter in one row: name and employee ID.
  Widget _reporterCard() {
    final employeeId = employeeIdController.text.trim();
    final title = reporterName.isNotEmpty ? reporterName : employeeId;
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
                  title,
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
                  reporterName.isNotEmpty
                      ? "$employeeId · Verified with PIN"
                      : "Verified with PIN",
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

  /// Held equipment card — computer sets expand into components (web parity).
  Widget _assignedEquipmentBox() {
    final visible = _heldVisibleEquipment;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x402947F0)),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Color(0xFFEEF2FF),
            Color(0xFFF3F6FF),
            Colors.white,
          ],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
            onTap: () => setState(() => showAssigned = !showAssigned),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: _blue,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.work_outline_rounded,
                      size: 16,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          "Your held equipment",
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w800,
                            color: _ink,
                          ),
                        ),
                        if (!showAssigned) ...[
                          const SizedBox(height: 2),
                          Text(
                            "${visible.length} unit${visible.length == 1 ? "" : "s"} · tap to open",
                            style: const TextStyle(
                              fontSize: 11,
                              height: 1.35,
                              fontWeight: FontWeight.w500,
                              color: _muted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  AnimatedRotation(
                    turns: showAssigned ? 0.5 : 0,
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
            child: !showAssigned
                ? const SizedBox(width: double.infinity)
                : Padding(
                    padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                    child: _heldEquipmentList(visible),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _heldEquipmentList(List<Map<String, dynamic>> visible) {
    final sets = <int, _HeldComputerSet>{};
    final loose = <Map<String, dynamic>>[];

    for (final item in visible) {
      final setId = int.tryParse(item["computer_set_id"]?.toString() ?? "") ?? 0;
      if (setId > 0) {
        final bucket = sets.putIfAbsent(
          setId,
          () => _HeldComputerSet(
            id: setId,
            tag: (item["computer_set_tag"]?.toString() ?? "").trim(),
            name: (item["computer_set_name"]?.toString() ?? "").trim(),
            roomName: (item["computer_set_room_name"]?.toString() ??
                    item["room_name"]?.toString() ??
                    "")
                .trim(),
          ),
        );
        if (bucket.roomName.isEmpty) {
          final room = (item["room_name"]?.toString() ?? "").trim();
          if (room.isNotEmpty) bucket.roomName = room;
        }
        bucket.items.add(item);
      } else {
        loose.add(item);
      }
    }

    return Column(
      children: [
        for (final set in sets.values) ...[
          _heldComputerSetCard(set),
          const SizedBox(height: 8),
        ],
        for (var i = 0; i < loose.length; i++) ...[
          _heldEquipmentRow(loose[i], tree: false),
          if (i < loose.length - 1) const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _heldComputerSetCard(_HeldComputerSet set) {
    final open = !collapsedHeldSetIds.contains(set.id);
    final label = set.name.isNotEmpty ? set.name : "Computer set";
    final title = set.tag.isNotEmpty ? "$label · ${set.tag}" : label;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xCCE2E8F0)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          InkWell(
            onTap: () => setState(() {
              if (open) {
                collapsedHeldSetIds.add(set.id);
              } else {
                collapsedHeldSetIds.remove(set.id);
              }
            }),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              child: Row(
                children: [
                  AnimatedRotation(
                    turns: open ? 0 : -0.25,
                    duration: const Duration(milliseconds: 160),
                    child: const Icon(
                      Icons.expand_more_rounded,
                      size: 18,
                      color: Color(0xFF94A3B8),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: _ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          set.roomName.isNotEmpty
                              ? "Set room · ${set.roomName}"
                              : "Open to pick a component",
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                            color: Color(0xFF94A3B8),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      "${set.items.length}",
                      style: const TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF64748B),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (open) ...[
            const Divider(height: 1, thickness: 1, color: Color(0xFFF1F5F9)),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
              child: Column(
                children: [
                  for (var i = 0; i < set.items.length; i++)
                    _heldEquipmentRow(
                      set.items[i],
                      tree: true,
                      isLast: i == set.items.length - 1,
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _heldEquipmentRow(
    Map<String, dynamic> item, {
    required bool tree,
    bool isLast = true,
  }) {
    final canReport = _heldCanReport(item);
    final id = _equipmentIdOf(item);
    final isAdded = id != null && _addedEquipmentIds.contains(id);
    final isSelected = id != null && id == selectedEquipmentId;
    final enabled = canReport && !isAdded;
    final meta = _heldItemMeta(item);

    final body = Padding(
      padding: EdgeInsets.fromLTRB(tree ? 4 : 12, 8, tree ? 4 : 12, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (tree) ...[
            SizedBox(
              width: 16,
              child: Column(
                children: [
                  Container(width: 1, height: 8, color: const Color(0xFFCBD5E1)),
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white,
                      border: Border.all(color: _blue, width: 2),
                    ),
                  ),
                  if (!isLast)
                    Container(
                      width: 1,
                      height: 28,
                      color: const Color(0xFFE2E8F0),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _heldItemLabel(item),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: enabled ? _ink : _placeholder,
                  ),
                ),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    meta,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                      color: canReport
                          ? const Color(0xFF94A3B8)
                          : const Color(0xFFB45309),
                    ),
                  ),
                ],
                if (isAdded) ...[
                  const SizedBox(height: 4),
                  const Text(
                    "Already in your report",
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF22C55E),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );

    if (tree) {
      return Material(
        color: isSelected ? const Color(0x142947F0) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: enabled ? () => pickAssignedEquipment(item) : null,
          child: Opacity(opacity: canReport ? 1 : 0.65, child: body),
        ),
      );
    }

    return Material(
      color: isSelected ? const Color(0xFFF8FAFF) : Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: enabled ? () => pickAssignedEquipment(item) : null,
        child: Opacity(
          opacity: canReport ? 1 : 0.65,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: isSelected
                    ? const Color(0x662947F0)
                    : const Color(0xFFE2E8F0),
              ),
            ),
            child: body,
          ),
        ),
      ),
    );
  }

  /// Compact chips under Scan QR — same quick-pick strip as the web form.
  Widget _heldQuickPickStrip() {
    final quick = _heldVisibleEquipment
        .where(_heldCanReport)
        .take(6)
        .toList();
    if (quick.isEmpty) return const SizedBox.shrink();

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0x332947F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  "QUICK PICK FROM HELD",
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.8,
                    color: _blue,
                  ),
                ),
              ),
              GestureDetector(
                onTap: () {
                  setState(() => showAssigned = true);
                  final ctx = assignedKey.currentContext;
                  if (ctx != null) {
                    Scrollable.ensureVisible(
                      ctx,
                      duration: const Duration(milliseconds: 280),
                      curve: Curves.easeOut,
                      alignment: 0.1,
                    );
                  }
                },
                child: const Text(
                  "View all",
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: _blue,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: quick.map((item) {
              final id = _equipmentIdOf(item);
              final isAdded = id != null && _addedEquipmentIds.contains(id);
              final isSelected = id != null && id == selectedEquipmentId;
              return Material(
                color: isSelected ? _amber : Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(999),
                  side: BorderSide(
                    color: isSelected
                        ? Colors.transparent
                        : const Color(0x332947F0),
                  ),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: isAdded ? null : () => pickAssignedEquipment(item),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    child: Text(
                      _heldItemLabel(item),
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: isAdded ? _placeholder : _ink,
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  String _itemShortName(_ReportEquipmentItem item) =>
      _equipmentNameOf(item.details) ?? item.displayLabel.split(" · ").first;

  /// Items already added, folded into one row so the form stays short.
  Widget _reportItemsBox() {
    final count = selectedItems.length;
    final names = selectedItems.map(_itemShortName).toList();
    final summary = names.length <= 2
        ? names.join(", ")
        : "${names.take(2).join(", ")} +${names.length - 2} more";

    return Container(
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
            onTap: () => setState(() => showItems = !showItems),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              child: Row(
                children: [
                  const Icon(
                    Icons.assignment_outlined,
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
                              "In your report",
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: _ink,
                              ),
                            ),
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
                                "$count",
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (!showItems) ...[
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
                    turns: showItems ? 0.5 : 0,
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
            child: !showItems
                ? const SizedBox(width: double.infinity)
                : Column(
                    children: [
                      for (var i = 0; i < count; i++) ...[
                        const Divider(height: 1, thickness: 1, color: _border),
                        _reportItemRow(i, selectedItems[i]),
                      ],
                    ],
                  ),
          ),
          if (itemsError != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Text(
                itemsError!,
                style: const TextStyle(
                  color: Color(0xFFEF4444),
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _reportItemRow(int index, _ReportEquipmentItem item) {
    final ticket = item.openReportTicket ?? "";
    final tried = item.triedChecks;
    final meta = [
      "Issue: ${_issueLabel(item)}",
      if (tried > 0) "Tried $tried check${tried == 1 ? "" : "s"}",
    ].join(" · ");

    return InkWell(
      onLongPress: () {
        showEquipmentDetailsDialog(
          title: "Equipment details",
          details: item.details,
          displayLabel: item.displayLabel,
          issue: _issueLabel(item),
          problemDetails: item.problemDetails,
        );
      },
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 2, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.details != null
                        ? formatEquipmentLabel(item.details)
                        : item.displayLabel,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      color: _ink,
                    ),
                  ),
                  if (item.locationLabel.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        const Icon(
                          Icons.location_on_outlined,
                          size: 12,
                          color: _blue,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            item.locationLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: _blue,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 3),
                  Text(
                    meta,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: _muted,
                    ),
                  ),
                  if (item.problemDetails.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      "\u201C${item.problemDetails}\u201D",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                        fontWeight: FontWeight.w500,
                        color: _ink,
                      ),
                    ),
                  ],
                  if (ticket.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    _alreadyReportedBadge(ticket),
                  ],
                  const SizedBox(height: 8),
                  _itemPhotoControl(item),
                ],
              ),
            ),
            IconButton(
              tooltip: "Remove",
              onPressed: () => _removeItem(index),
              visualDensity: VisualDensity.compact,
              icon: const Icon(
                Icons.close_rounded,
                size: 20,
                color: Color(0xFF94A3B8),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _alreadyReportedBadge(String ticket) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: const Color(0xFFFFFBEB),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFFDE68A)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            size: 13,
            color: Color(0xFFB45309),
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              "Already reported · $ticket",
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: Color(0xFFB45309),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _removeItem(int index) {
    final item = selectedItems[index];
    setState(() {
      selectedItems.removeAt(index);
      itemsError = null;
    });
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text("Removed ${_itemShortName(item)}."),
          action: SnackBarAction(
            label: "Undo",
            onPressed: () {
              if (!mounted || selectedItems.any((e) => e.id == item.id)) {
                return;
              }
              setState(() {
                selectedItems.insert(
                  math.min(index, selectedItems.length),
                  item,
                );
              });
            },
          ),
        ),
      );
  }

  Widget _scanQrButton() {
    final enabled = reporterVerified;
    return Material(
      color: enabled ? _blue : _soft,
      borderRadius: BorderRadius.circular(_radius),
      child: InkWell(
        borderRadius: BorderRadius.circular(_radius),
        onTap: scanEquipmentQr,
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
                      enabled
                          ? "Fills in the room and equipment for you"
                          : "Enter your Employee ID first",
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

  Future<void> scanEquipmentQr() async {
    FocusManager.instance.primaryFocus?.unfocus();
    if (!reporterVerified) return;

    String? scannedName;
    final accepted = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => QRScannerScreen(
          hint: "Scan the QR label on the equipment to report",
          onCodeScanned: (code) async {
            final result = await _applyScannedEquipment(code);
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
          "${scannedName ?? "Equipment"} selected from QR. "
          "Choose an issue, then tap Add.",
        ),
      ),
    );
  }

  /// Validates a scanned QR and fills location + equipment on success.
  /// Computer-set QRs open a member picker first (same as held-equipment tree).
  Future<({String? error, String? name})> _applyScannedEquipment(
    String code,
  ) async {
    // Without a live token the server can't tell "your held unit" apart.
    if (api.reporterTokenExpired) {
      return (error: _reverifyMessage, name: null);
    }
    final res = await api.getReportEquipmentByQr(code);
    if (res["pin_required"] == true) {
      return (error: _reverifyMessage, name: null);
    }
    if (res["success"] != true) {
      final msg = res["message"]?.toString().trim();
      return (
        error: (msg == null || msg.isEmpty)
            ? "No equipment matches this QR code."
            : msg,
        name: null,
      );
    }

    Map<String, dynamic>? item;

    if (res["type"]?.toString() == "computer_set" &&
        res["computer_set"] is Map &&
        res["members"] is List) {
      if (!mounted) {
        return (error: "Couldn't open the computer set picker.", name: null);
      }
      final set = ComputerSetScan.fromJson(
        Map<String, dynamic>.from(res["computer_set"] as Map),
        res["members"] as List,
      );
      if (set.memberMaps.isEmpty) {
        return (
          error: "This computer set has no reportable equipment.",
          name: null,
        );
      }
      // Use root navigator context so the sheet appears above the scanner.
      final overlayCtx =
          Navigator.of(context, rootNavigator: true).context;
      item = await showComputerSetReportMemberPicker(
        context: overlayCtx,
        computerSet: set,
      );
      if (item == null) {
        return (error: "", name: null); // cancelled picker — keep scanning
      }
      if (!_heldCanReport(item)) {
        final reason = item["report_block_reason"]?.toString().trim();
        return (
          error: (reason == null || reason.isEmpty)
              ? "That set member cannot be reported right now."
              : reason,
          name: null,
        );
      }
    } else if (res["equipment"] is Map) {
      item = Map<String, dynamic>.from(res["equipment"] as Map);
    } else {
      return (error: "No equipment matches this QR code.", name: null);
    }

    final id = _equipmentIdOf(item);
    if (id != null && _addedEquipmentIds.contains(id)) {
      return (error: "That equipment is already in your list.", name: null);
    }

    final error = await _selectEquipmentItem(item);
    return (
      error: error,
      name: error == null
          ? item["equipment_name"]?.toString() ??
              item["name"]?.toString() ??
              "Equipment"
          : null,
    );
  }

  /// Fills location + equipment from an equipment row that carries `room_id`.
  Future<String?> _selectEquipmentItem(Map<String, dynamic> item) async {
    final id = _equipmentIdOf(item);
    final roomId = int.tryParse(item["room_id"]?.toString() ?? "");
    if (id == null || roomId == null) {
      return "This equipment has no room yet.";
    }

    final roomChanged = roomId != selectedRoomId;
    var room = rooms.cast<dynamic>().firstWhere(
          (r) => r is Map && r["room_id"]?.toString() == roomId.toString(),
          orElse: () => null,
        );

    // Held units may live in a room not yet in the picker list.
    if (room == null) {
      final roomName = (item["room_name"]?.toString() ??
              item["location"]?.toString() ??
              "")
          .trim();
      if (roomName.isNotEmpty) {
        room = {
          "room_id": roomId,
          "room_name": roomName,
          "location": item["location"]?.toString() ?? roomName,
          "equipment_count": 0,
        };
        setState(() => rooms = [...rooms, room]);
      }
    }

    final roomEquipment = await api.getEquipment(roomId);
    if (!mounted) return null;

    // Person-held units are often omitted from the shared room list — inject.
    final list = List<dynamic>.from(
      roomEquipment.isNotEmpty ? roomEquipment : const [],
    );
    if (!list.any((e) => _equipmentIdOf(e) == id)) {
      list.insert(0, item);
    }

    setState(() {
      if (roomChanged) descriptionController.clear();
      selectedRoomId = roomId;
      selectedLocation = room != null
          ? formatRoomLocationLabel(room)
          : (item["location"]?.toString() ??
              item["room_name"]?.toString() ??
              "");
      equipment = list;
      selectedEquipmentId = id;
      selectedEquipmentLabel = formatEquipmentLabel(item);
      selectedEquipmentDetails = _detailsFromEquipment(item);
      selectedSuggestedIssueId = null;
      selectedSuggestedIssueName = null;
      suggestedIssues.clear();
      locationError = null;
      equipmentError = null;
      itemsError = null;
    });
    loadSuggestedIssues(id);
    return null;
  }

  Future<void> loadSuggestedIssues(int equipmentId) async {
    final data = await api.getSuggestedIssues(equipmentId);
    if (!mounted || selectedEquipmentId != equipmentId) return;
    setState(() {
      suggestedIssues = data;
      selectedSuggestedIssueId = null;
      selectedSuggestedIssueName = null;
    });
  }

  Widget _itemPhotoControl(_ReportEquipmentItem item) {
    final photo = item.photo;
    if (photo == null) {
      return Material(
        color: _blueSoft,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
          side: const BorderSide(color: Color(0xFFE0E7FF)),
        ),
        child: InkWell(
          customBorder: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          onTap: () => pickItemPhoto(item),
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.photo_camera_outlined, size: 14, color: _blue),
                SizedBox(width: 6),
                Text(
                  "Add photo",
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: _blue,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        GestureDetector(
          onTap: () => showProofImageFullscreen(photo),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.file(
              photo,
              width: 52,
              height: 52,
              fit: BoxFit.cover,
            ),
          ),
        ),
        const SizedBox(width: 10),
        TextButton(
          onPressed: () => pickItemPhoto(item),
          style: TextButton.styleFrom(
            foregroundColor: _blue,
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          child: const Text(
            "Change",
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ),
        TextButton(
          onPressed: () => setState(() => item.photo = null),
          style: TextButton.styleFrom(
            foregroundColor: const Color(0xFFDC2626),
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.symmetric(horizontal: 8),
          ),
          child: const Text(
            "Remove photo",
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ),
      ],
    );
  }

  Future<void> pickItemPhoto(_ReportEquipmentItem item) async {
    final file = await _pickPhoto();
    if (!mounted || file == null) return;
    final accepted = await ProofImage.acceptOrNull(
      file,
      onInvalid: (msg) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(behavior: SnackBarBehavior.floating, content: Text(msg)),
        );
      },
    );
    if (!mounted || accepted == null) return;
    setState(() => item.photo = accepted);
  }

  Future<File?> _pickPhoto() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final picker = ImagePicker();

    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: const Color(0xFFE2E8F0),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                const SizedBox(height: 16),
                _sheetActionTile(
                  icon: Icons.photo_camera_rounded,
                  title: "Take photo",
                  subtitle: "Use your camera",
                  onTap: () => Navigator.pop(context, ImageSource.camera),
                ),
                const SizedBox(height: 10),
                _sheetActionTile(
                  icon: Icons.photo_library_rounded,
                  title: "Choose from gallery",
                  subtitle: "Pick an existing image",
                  onTap: () => Navigator.pop(context, ImageSource.gallery),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (source == null) return null;

    final image = await picker.pickImage(
      source: source,
      imageQuality: 55,
      maxWidth: 1280,
      maxHeight: 1280,
    );
    return image == null ? null : File(image.path);
  }

  Future<void> showProofImageFullscreen(File image) async {
    if (!mounted) return;
    await Navigator.of(context).push(
      PageRouteBuilder(
        opaque: false,
        barrierColor: Colors.black,
        pageBuilder: (context, animation, secondaryAnimation) {
          return FadeTransition(
            opacity: animation,
            child: Scaffold(
              backgroundColor: Colors.black,
              body: SafeArea(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: InteractiveViewer(
                        minScale: 1,
                        maxScale: 4,
                        child: Center(
                          child: Image.file(
                            image,
                            fit: BoxFit.contain,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 8,
                      left: 8,
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => Navigator.of(context).pop(),
                          child: Ink(
                            width: 44,
                            height: 44,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: Colors.black.withValues(alpha: 0.55),
                              border: Border.all(
                                color: Colors.white.withValues(alpha: 0.9),
                                width: 1.5,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.45),
                                  blurRadius: 10,
                                  offset: const Offset(0, 2),
                                ),
                                BoxShadow(
                                  color: Colors.white.withValues(alpha: 0.25),
                                  blurRadius: 6,
                                  spreadRadius: 0.5,
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.close_rounded,
                              color: Colors.white,
                              size: 22,
                              shadows: [
                                Shadow(
                                  color: Colors.black54,
                                  blurRadius: 4,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const Positioned(
                      bottom: 20,
                      left: 0,
                      right: 0,
                      child: Text(
                        "Pinch to zoom",
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white70,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  String _submitConfirmMessage() {
    final openReportItems = selectedItems
        .where((item) => (item.openReportTicket ?? "").isNotEmpty)
        .length;
    final locationCount = selectedItems.map((item) => item.roomId).toSet().length;
    if (selectedItems.length > 1) {
      final scope = locationCount > 1
          ? "from $locationCount rooms in one maintenance report"
          : "in one maintenance report";
      if (openReportItems == selectedItems.length) {
        return "Submit ${selectedItems.length} equipment items $scope? "
            "All of them were already reported, so maintenance will see them flagged as priority.";
      }
      if (openReportItems > 0) {
        return "Submit ${selectedItems.length} equipment items $scope? "
            "$openReportItems ${openReportItems == 1 ? "was" : "were"} already reported "
            "and will be flagged as priority.";
      }
      return "Submit ${selectedItems.length} equipment items $scope?";
    }
    final ticket = selectedItems
        .map((item) => item.openReportTicket)
        .firstWhere((ticket) => (ticket ?? "").isNotEmpty, orElse: () => null);
    if (ticket != null) {
      return "This equipment was already reported in $ticket. "
          "Maintenance will see it flagged as priority.";
    }
    return "Send this maintenance report now?";
  }

  /// Same id for retries of the same item list, so a retry after a lost reply
  /// replays the first result instead of filing a second ticket.
  String? _submissionId;
  String? _submissionSignature;

  String _submissionIdFor(List<_ReportEquipmentItem> items) {
    final signature = items
        .map((e) => "${e.id}|${e.issue}|${e.problemDetails}|${e.photo?.path}")
        .join(";");
    if (_submissionId == null || _submissionSignature != signature) {
      _submissionId = ApiErrors.newSubmissionId();
      _submissionSignature = signature;
    }
    return _submissionId!;
  }

  Future<void> confirmSubmitReport() async {
    var needsReverify = false;
    var succeeded = false;
    final submitted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color(0x660F172A),
      builder: (dialogContext) {
        var phase = "confirm";
        String errorTitle = "Submission failed";
        String errorMessage = "Failed to submit report.";
        var canRetry = false;
        String successMessage = "Your maintenance report was sent successfully.";
        String successTicket = "";
        String successLevel = "";
        List<String> successReasons = const [];
        var isSending = false;

        // Back must not close the dialog mid-request (the report may still be
        // saved); after success it counts as Done.
        return PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            if (phase == "confirm" || phase == "error") {
              Navigator.of(dialogContext).pop(false);
            } else if (phase == "success") {
              Navigator.of(dialogContext).pop(true);
            }
          },
          child: StatefulBuilder(
          builder: (context, setDialogState) {
            Future<void> sendReport() async {
              if (isSending) return;
              isSending = true;
              errorTitle = "Submission failed";
              canRetry = false;
              setDialogState(() => phase = "submitting");

              try {
                final items = selectedItems;
                final totalItems = items.length;

                final response = await api.submitReport(
                  submissionId: _submissionIdFor(items),
                  employeeId: employeeIdController.text.trim(),
                  roomId: items.first.roomId,
                  equipmentIds: items.map((e) => e.id).toList(),
                  equipmentIssues: items.map((e) => e.issue).toList(),
                  equipmentDetails:
                      items.map((e) => e.problemDetails).toList(),
                  equipmentChecks: items
                      .map((e) => e.checks.isEmpty ? "" : jsonEncode(e.checks))
                      .toList(),
                  equipmentPhotos: {
                    for (final e in items)
                      if (e.photo != null) e.id: e.photo!,
                  },
                );

                if (!dialogContext.mounted) return;

                final data = response.data;
                if (data is Map && data["pin_required"] == true) {
                  needsReverify = true;
                  errorTitle = "Verify again";
                  errorMessage = _reverifyMessage;
                  isSending = false;
                  setDialogState(() => phase = "error");
                  return;
                }
                final ok = response.statusCode != null &&
                    response.statusCode! < 400 &&
                    data is Map &&
                    data["success"] != false;

                if (!ok) {
                  errorMessage = ApiErrors.failureMessage(
                    data,
                    statusCode: response.statusCode,
                    fallback: errorMessage,
                  );
                  canRetry = response.statusCode == 409 ||
                      (response.statusCode ?? 0) >= 500;
                  isSending = false;
                  setDialogState(() => phase = "error");
                  return;
                }

                succeeded = true;

                final body = Map<String, dynamic>.from(data);
                final serverMessage = ApiErrors.messageFrom(body);
                if (serverMessage != null && serverMessage.isNotEmpty) {
                  successMessage = serverMessage;
                } else if (totalItems > 1) {
                  successMessage =
                      "Your report with $totalItems equipment items was sent successfully.";
                }

                successTicket = body["ticket_code"]?.toString().trim() ?? "";
                if (successTicket.isEmpty) {
                  successTicket = RegExp(r'RPT-[\w-]+')
                          .firstMatch(successMessage)
                          ?.group(0) ??
                      "";
                }
                // The ticket gets its own chip, so drop the
                // "Report RPT-… submitted successfully." lead sentence.
                successMessage = successMessage
                    .replaceFirst(
                      RegExp(
                        r'^Report\s+\S+\s+submitted successfully\.?\s*',
                        caseSensitive: false,
                      ),
                      "",
                    )
                    .trim();
                if (successMessage.isNotEmpty) {
                  successMessage = successMessage[0].toUpperCase() +
                      successMessage.substring(1);
                }

                successLevel = body["severity"]?.toString().trim() ?? "";
                final reason = body["severity_reason"]?.toString().trim() ?? "";
                successReasons = reason
                    .split(RegExp(r'(?<=[.!])\s+(?=[A-Z])'))
                    .map((s) => s.trim())
                    .where((s) => s.isNotEmpty)
                    .toList();

                setDialogState(() => phase = "success");
              } catch (e) {
                errorMessage = "Failed to submit report.";
                if (e is DioException) {
                  final data = e.response?.data;
                  if (data is Map && data["pin_required"] == true) {
                    needsReverify = true;
                    errorTitle = "Verify again";
                    errorMessage = _reverifyMessage;
                  } else if (data is Map) {
                    errorMessage = ApiErrors.failureMessage(
                      data,
                      statusCode: e.response?.statusCode,
                      fallback: errorMessage,
                    );
                  } else if (data is String) {
                    final trimmed = data.trim();
                    if (trimmed.startsWith("<!DOCTYPE") ||
                        trimmed.startsWith("<html")) {
                      final status = e.response?.statusCode;
                      errorMessage = status == null
                          ? "Server error while submitting the report. Please try again."
                          : "Server error ($status) while submitting the report. Please try again.";
                    } else {
                      errorMessage = ApiErrors.sanitize(trimmed) ??
                          (trimmed.isEmpty ? errorMessage : trimmed);
                    }
                  } else if (e.response == null) {
                    errorTitle = "No connection";
                    errorMessage = ApiErrors.noConnection;
                    canRetry = true;
                  } else {
                    errorMessage = ApiErrors.sanitize(e.message) ?? errorMessage;
                    canRetry = true;
                  }
                }

                if (!dialogContext.mounted) return;
                isSending = false;
                setDialogState(() => phase = "error");
              }
            }

            if (phase == "submitting") {
              return Dialog(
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
                        "Submitting report...",
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          color: _ink,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }

            if (phase == "success") {
              return Dialog(
                backgroundColor: Colors.white,
                elevation: 0,
                insetPadding: const EdgeInsets.symmetric(horizontal: 36),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(_radius),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: SingleChildScrollView(
                          child: _SubmittedReportSummary(
                            ticket: successTicket,
                            message: successMessage,
                            level: successLevel,
                            reasons: successReasons,
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: FilledButton(
                          onPressed: () =>
                              Navigator.of(dialogContext).pop(true),
                          style: FilledButton.styleFrom(
                            backgroundColor: _blue,
                            foregroundColor: Colors.white,
                            elevation: 0,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(_radius),
                            ),
                          ),
                          child: const Text(
                            "Done",
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14.5,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            }

            if (phase == "error") {
              return Dialog(
                backgroundColor: Colors.white,
                elevation: 0,
                insetPadding: const EdgeInsets.symmetric(horizontal: 36),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(_radius),
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(22, 26, 22, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 52,
                        height: 52,
                        decoration: const BoxDecoration(
                          color: Color(0xFFFEF2F2),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.error_outline_rounded,
                          color: Color(0xFFDC2626),
                          size: 26,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        errorTitle,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: _ink,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        errorMessage,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          color: _muted,
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 22),
                      if (canRetry && !needsReverify) ...[
                        SizedBox(
                          width: double.infinity,
                          height: 46,
                          child: FilledButton(
                            onPressed: sendReport,
                            style: FilledButton.styleFrom(
                              backgroundColor: _blue,
                              foregroundColor: Colors.white,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(_radius),
                              ),
                            ),
                            child: const Text(
                              "Try again",
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                fontSize: 14.5,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      SizedBox(
                        width: double.infinity,
                        height: 46,
                        child: canRetry && !needsReverify
                            ? OutlinedButton(
                                onPressed: () =>
                                    Navigator.of(dialogContext).pop(false),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: _ink,
                                  side: const BorderSide(
                                    color: Color(0xFFE2E8F0),
                                  ),
                                  shape: RoundedRectangleBorder(
                                    borderRadius:
                                        BorderRadius.circular(_radius),
                                  ),
                                ),
                                child: const Text(
                                  "Close",
                                  style: TextStyle(fontWeight: FontWeight.w700),
                                ),
                              )
                            : FilledButton(
                                onPressed: () =>
                                    Navigator.of(dialogContext).pop(false),
                                style: FilledButton.styleFrom(
                                  backgroundColor: _blue,
                                  foregroundColor: Colors.white,
                                  elevation: 0,
                                  shape: RoundedRectangleBorder(
                                    borderRadius:
                                        BorderRadius.circular(_radius),
                                  ),
                                ),
                                child: const Text(
                                  "OK",
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14.5,
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
              );
            }

            return Dialog(
              backgroundColor: Colors.white,
              elevation: 0,
              insetPadding: const EdgeInsets.symmetric(horizontal: 36),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(_radius),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 26, 22, 18),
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
                    const SizedBox(height: 16),
                    const Text(
                      "Submit report?",
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: _ink,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _submitConfirmMessage(),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: _muted,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 22),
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
                            onPressed: sendReport,
                            style: FilledButton.styleFrom(
                              backgroundColor: _blue,
                              foregroundColor: Colors.white,
                              elevation: 0,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(_radius),
                              ),
                              minimumSize: const Size.fromHeight(46),
                            ),
                            child: const Text(
                              "Submit",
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
          ),
        );
      },
    );

    if (!mounted) return;
    if (submitted == true || succeeded) {
      _submissionId = null;
      // Like the web, verification ends after each submitted report.
      unawaited(api.logoutReporter());
      _leaveToLanding();
    } else if (needsReverify) {
      _returnToGate(message: _reverifyMessage);
    }
  }

  static const _reverifyMessage =
      "Your verification expired. Enter your employee ID and PIN again. "
      "Your equipment list is kept.";

  bool validateForm() {
    GlobalKey? firstErrorKey;
    var hasError = false;

    setState(() {
      locationError = null;
      equipmentError = null;
      issueError = null;
      descriptionError = null;
      itemsError = null;
      addError = null;
    });

    if (selectedItems.isEmpty && selectedRoomId == null) {
      locationError = "Please select a room.";
      firstErrorKey ??= locationKey;
      hasError = true;
    }

    if (selectedItems.isEmpty) {
      addError = "Tap Add to report to add the equipment first.";
      firstErrorKey ??= addKey;
      hasError = true;
    } else if (_draftReady) {
      final name = _equipmentNameOf(selectedEquipmentDetails) ??
          selectedEquipmentLabel ??
          "this equipment";
      addError = "You picked $name but didn't add it. "
          "Tap Add to report to include it, or clear the selection.";
      firstErrorKey ??= addKey;
      hasError = true;
    }

    for (final item in selectedItems) {
      if (item.issue.trim().isEmpty && item.problemDetails.trim().isEmpty) {
        itemsError =
            "Each item needs a suggested issue or additional details.";
        firstErrorKey ??= itemsKey;
        hasError = true;
        break;
      }
      if (item.issue.length > InputLimits.issue) {
        itemsError =
            "Issue text is too long (max ${InputLimits.issue} characters).";
        firstErrorKey ??= itemsKey;
        hasError = true;
        break;
      }
      if (item.problemDetails.length > InputLimits.problemDetails) {
        itemsError =
            "Details are too long (max ${InputLimits.problemDetails} characters).";
        firstErrorKey ??= itemsKey;
        hasError = true;
        break;
      }
    }

    setState(() {});

    if (hasError) {
      final key = firstErrorKey;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (key != null) scrollToField(key);
      });
      return false;
    }

    return true;
  }

  /// Sync field checks + proof photo mime/size (web validateProofFile parity).
  Future<bool> validateFormForSubmit() async {
    if (!validateForm()) return false;

    for (final item in selectedItems) {
      final photoErr = await ProofImage.validate(item.photo);
      if (photoErr != null) {
        if (!mounted) return false;
        setState(() => itemsError = photoErr);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text("${item.displayLabel}: $photoErr"),
          ),
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          scrollToField(itemsKey);
        });
        return false;
      }
    }
    return true;
  }

  void scrollToField(GlobalKey key) {
    final ctx = key.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 500),
        curve: Curves.easeInOut,
        alignment: 0.15,
      );
    }
  }

  void resetForm() {
    _stopIdleWatch();
    employeeIdController.clear();
    pinController.clear();
    descriptionController.clear();
    api.clearReporterToken();

    setState(() {
      reporterVerified = false;
      reporterName = "";
      showForgotPin = false;
      showPin = false;
      gateMessage = null;
      assignedEquipment = [];
      collapsedHeldSetIds.clear();
      selectedRoomId = null;
      selectedLocation = null;
      selectedEquipmentLabel = null;
      selectedEquipmentId = null;
      selectedEquipmentDetails = null;
      selectedSuggestedIssueId = null;
      selectedSuggestedIssueName = null;
      suggestedIssues.clear();
      equipment.clear();
      selectedItems.clear();
      showItems = false;
      locationError = null;
      equipmentError = null;
      issueError = null;
      descriptionError = null;
      itemsError = null;
    });
  }

  String _equipmentCategoryNameOf(dynamic item) {
    if (item is! Map) return "";
    final named = (item["equipment_category_name"] ?? item["category"] ?? "")
        .toString()
        .trim();
    if (named.isNotEmpty) return named;
    // Fallback from asset-tag prefix when category fields are missing.
    final tag = (item["equipment_asset_tag"] ?? "").toString().trim().toUpperCase();
    if (tag.startsWith("CEQ") || tag.startsWith("CE-")) {
      return "Computer Equipment";
    }
    if (tag.startsWith("AVE") || tag.startsWith("AV-")) {
      return "Audio-Visual Equipment";
    }
    if (tag.startsWith("FAF") || tag.startsWith("FF-")) {
      return "Furniture & Fixture";
    }
    return "";
  }

  String _equipmentCategoryIdOf(dynamic item) {
    if (item is! Map) return "";
    final id = (item["equipment_category_id"] ?? "").toString().trim();
    if (id.isNotEmpty) return id;
    // Stable key when we only have a derived name.
    final name = _equipmentCategoryNameOf(item);
    return name;
  }

  /// User-facing category labels (full words — chips scroll horizontally).
  String _equipmentCategoryShortLabel(String name) {
    final n = name.trim().toLowerCase();
    if (n.isEmpty) return "Other";
    if (n.contains("audio") || n == "ave") return "Audio-Visual Equipment";
    if (n.contains("computer") || n == "ce") return "Computer Equipment";
    if (n.contains("furniture") || n.contains("fixture")) {
      return "Furniture & Fixture";
    }
    return name.trim();
  }

  /// Full category name for a chip's long-press tooltip.
  String _equipmentCategoryFullName(String name) {
    final trimmed = name.trim();
    final lower = trimmed.toLowerCase();
    if (lower.isEmpty) return "Other / unclassified";
    if (lower == "ave" || lower.contains("audio")) {
      return "Audio-Visual Equipment";
    }
    if (lower == "ce" || lower.contains("computer")) {
      return "Computer Equipment";
    }
    if (lower.contains("furniture") || lower.contains("fixture")) {
      return "Furniture & Fixture";
    }
    return trimmed;
  }

  List<({String key, String label, String fullName})>
      _collectEquipmentCategories(List<dynamic> items) {
    final map = <String, ({String label, String fullName})>{};
    for (final item in items) {
      final id = _equipmentCategoryIdOf(item);
      final name = _equipmentCategoryNameOf(item);
      if (id.isEmpty && name.isEmpty) continue;
      final key = id.isNotEmpty ? id : name;
      map.putIfAbsent(
        key,
        () => (
          label: _equipmentCategoryShortLabel(name),
          fullName: _equipmentCategoryFullName(name),
        ),
      );
    }
    final list = map.entries
        .map((e) =>
            (key: e.key, label: e.value.label, fullName: e.value.fullName))
        .toList()
      ..sort((a, b) => a.label.compareTo(b.label));
    return list;
  }

  Future<void> showSelectionPicker({
    required String title,
    required List<dynamic> items,
    required String Function(dynamic) label,
    required Function(dynamic) onSelected,
    required dynamic selectedItem,
    String searchHint = "Search",
    String Function(dynamic)? subtitle,
    int? Function(dynamic)? idOf,
    bool enableLongPressDetails = false,
    bool enableCategoryFilter = false,
  }) async {
    final categories =
        enableCategoryFilter ? _collectEquipmentCategories(items) : const <({
              String key,
              String label,
              String fullName
            })>[];

    // Pop first, then apply selection — avoids rebuild-under-sheet crash.
    final selected = await showModalBottomSheet<dynamic>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        return _ReportSelectionPickerSheet(
          title: title,
          searchHint: searchHint,
          items: items,
          label: label,
          subtitle: subtitle,
          idOf: idOf,
          selectedItem: selectedItem,
          enableLongPressDetails: enableLongPressDetails,
          categories: categories,
          categoryIdOf: _equipmentCategoryIdOf,
          categoryNameOf: _equipmentCategoryNameOf,
          openReportTicketOf: _openReportTicketOf,
          onLongPressDetails: enableLongPressDetails
              ? (item, text) {
                  showEquipmentDetailsDialog(
                    title: "Equipment details",
                    details: _detailsFromEquipment(item),
                    displayLabel: text,
                  );
                }
              : null,
        );
      },
    );

    if (!mounted || selected == null) return;
    onSelected(selected);
  }

  Widget _sheetActionTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: _soft,
      borderRadius: BorderRadius.circular(_radiusSm),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(_radiusSm),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _border),
                ),
                child: Icon(icon, color: _blue, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 14.5,
                        color: _ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: _muted,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: Color(0xFFCBD5E1)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionTitle(String title) {
    return Text(
      title,
      style: const TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
        color: Color(0xFF0F172A),
        height: 1.25,
      ),
    );
  }

  Widget _selectRow({
    required IconData icon,
    required String placeholder,
    String? value,
    String? errorText,
    required VoidCallback onTap,
  }) {
    final hasValue = value != null && value.trim().isNotEmpty;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          FocusManager.instance.primaryFocus?.unfocus();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: _soft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(icon, color: const Color(0xFF64748B), size: 18),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          hasValue ? "Selected" : "Tap to choose",
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF94A3B8),
                            height: 1.2,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          hasValue ? value : placeholder,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: hasValue
                                ? const Color(0xFF0F172A)
                                : _placeholder,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: _soft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.keyboard_arrow_down_rounded,
                      color: Color(0xFF64748B),
                      size: 18,
                    ),
                  ),
                ],
              ),
              if (errorText != null) ...[
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.only(left: 48),
                  child: Text(
                    errorText,
                    style: const TextStyle(
                      color: Color(0xFFEF4444),
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static final _employeeIdFormatters = <TextInputFormatter>[
    FilteringTextInputFormatter.deny(RegExp(r'\s')),
    LengthLimitingTextInputFormatter(InputLimits.employeeId),
    const _UpperCaseTextFormatter(),
  ];

  /// Step 1 of 2: employee ID + PIN (or the forgot-PIN form).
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
              "Report equipment",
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
          controller: employeeIdController,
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
            if (pinController.text.length == 6) {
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

  /// Six dot slots drawn over an invisible field, so the system number
  /// keyboard, paste and autofill keep working.
  Widget _pinField() {
    final pin = pinController.text;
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
                        controller: pinController,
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
                        onTap: () => pinController.selection =
                            TextSelection.collapsed(
                          offset: pinController.text.length,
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

  /// Grey dot while empty; dark dot (or the digit when shown) once typed.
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
          controller: forgotIdController,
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
    String? errorText,
    Widget? prefixIcon,
    EdgeInsetsGeometry? contentPadding,
  }) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(_radius),
      borderSide: const BorderSide(color: _borderSoft),
    );
    return InputDecoration(
      hintText: hintText,
      errorText: errorText,
      prefixIcon: prefixIcon,
      filled: true,
      fillColor: Colors.white,
      isDense: true,
      contentPadding: contentPadding ??
          const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      hintStyle: const TextStyle(
        color: Color(0xFF9AA1B5),
        fontWeight: FontWeight.w500,
        fontSize: 14,
        letterSpacing: 0.4,
      ),
      errorStyle: const TextStyle(
        color: Color(0xFFEF4444),
        fontSize: 12,
        fontWeight: FontWeight.w500,
      ),
      border: border,
      enabledBorder: border,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(_radius),
        borderSide: const BorderSide(color: _blue),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(_radius),
        borderSide: const BorderSide(color: Color(0xFFEF4444)),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(_radius),
        borderSide: const BorderSide(color: Color(0xFFEF4444)),
      ),
    );
  }
}

/// Quick checks shown after picking a suggested issue, before the item is added.
/// "That fixed it" ends with no report; a safety "Yes" goes straight to the report.
class _QuickChecksDialog extends StatefulWidget {
  final String name;
  final String issue;
  final List<Map<String, dynamic>> checks;
  final void Function(int checkId) onFixed;

  const _QuickChecksDialog({
    required this.name,
    required this.issue,
    required this.checks,
    required this.onFixed,
  });

  @override
  State<_QuickChecksDialog> createState() => _QuickChecksDialogState();
}

enum _QuickCheckPanel { step, fixed, danger }

class _QuickChecksDialogState extends State<_QuickChecksDialog> {
  static const _ink = Color(0xFF1A1A2E);
  static const _muted = Color(0xFF6B7280);
  static const _blue = Color(0xFF0025CC);
  static const _border = Color(0xFFE5E7EB);
  static const _green = Color(0xFF059669);
  static const _red = Color(0xFFDC2626);

  int index = 0;
  late final List<Map<String, dynamic>?> answers =
      List.filled(widget.checks.length, null);
  _QuickCheckPanel panel = _QuickCheckPanel.step;
  String dangerText = "";

  Map<String, dynamic> get check => widget.checks[index];

  bool get isQuestion => check["kind"] == "question";

  int? _idOf(Map<String, dynamic> check) =>
      int.tryParse(check["id"]?.toString() ?? "");

  List<Map<String, dynamic>> get _givenAnswers => answers
      .take(index + 1)
      .whereType<Map<String, dynamic>>()
      .toList();

  void _answer(String answer) {
    final id = _idOf(check);
    answers[index] = {"id": id, "answer": answer};

    if (answer == "fixed") {
      if (id != null) widget.onFixed(id);
      setState(() => panel = _QuickCheckPanel.fixed);
      return;
    }

    if (check["safety"] == true && answer == "yes") {
      final hint = check["hint"]?.toString().trim() ?? "";
      setState(() {
        dangerText = "${hint.isEmpty ? "" : "$hint "}"
            "Maintenance will get this report as Critical.";
        panel = _QuickCheckPanel.danger;
      });
      return;
    }

    if (index + 1 < widget.checks.length) {
      setState(() => index += 1);
      return;
    }

    _finish(_QuickCheckStatus.done);
  }

  void _finish(_QuickCheckStatus status, {bool skipChecks = false}) {
    Navigator.of(context).pop(
      _QuickCheckOutcome(
        status,
        (status == _QuickCheckStatus.cancelled || skipChecks)
            ? const []
            : _givenAnswers,
      ),
    );
  }

  /// Add the item without answering checks — severity still uses the
  /// suggested issue (+ free-text / room rules) on submit.
  void _skipChecks() => _finish(_QuickCheckStatus.done, skipChecks: true);

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.white,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
        child: AnimatedSize(
          duration: const Duration(milliseconds: 180),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _header(),
              const SizedBox(height: 14),
              switch (panel) {
                _QuickCheckPanel.step => _stepPanel(),
                _QuickCheckPanel.fixed => _resultPanel(
                    icon: Icons.check_rounded,
                    color: _green,
                    background: const Color(0xFFECFDF5),
                    title: "Great, it works now",
                    text:
                        "No report needed for this equipment. Thanks for checking first.",
                    buttonLabel: "Done",
                    buttonColor: _blue,
                    onPressed: () => _finish(_QuickCheckStatus.fixed),
                  ),
                _QuickCheckPanel.danger => _resultPanel(
                    icon: Icons.warning_amber_rounded,
                    color: _red,
                    background: const Color(0xFFFEF2F2),
                    title: "Report this right away",
                    text: dangerText,
                    buttonLabel: "Add to report",
                    buttonColor: _red,
                    onPressed: () => _finish(_QuickCheckStatus.done),
                  ),
              },
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                "QUICK CHECKS",
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.8,
                  color: _blue,
                ),
              ),
              const SizedBox(height: 3),
              const Text(
                "Let's try a few things first",
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: _ink,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                "${widget.name} · ${widget.issue}",
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: _muted),
              ),
            ],
          ),
        ),
        Material(
          color: Colors.white,
          shape: const CircleBorder(side: BorderSide(color: _border)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: () => _finish(_QuickCheckStatus.cancelled),
            child: const SizedBox(
              width: 34,
              height: 34,
              child: Icon(Icons.close_rounded, size: 18, color: _muted),
            ),
          ),
        ),
      ],
    );
  }

  Widget _stepPanel() {
    final hint = check["hint"]?.toString().trim() ?? "";
    final buttons = isQuestion
        ? [
            _answerButton("Yes", "yes"),
            _answerButton("No", "no"),
          ]
        : [
            _answerButton(
              "That fixed it",
              "fixed",
              background: const Color(0xFFECFDF5),
              foreground: _green,
              borderColor: const Color(0xFFA7F3D0),
            ),
            _answerButton(
              "Still not working",
              "not_fixed",
              background: _blue,
              foreground: Colors.white,
              borderColor: _blue,
            ),
          ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (var i = 0; i < widget.checks.length; i++) ...[
              if (i > 0) const SizedBox(width: 6),
              Expanded(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  height: 4,
                  decoration: BoxDecoration(
                    color: i < index
                        ? _blue
                        : i == index
                            ? const Color(0xFFA5B4FC)
                            : const Color(0xFFE2E8F0),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 12),
        Text(
          "Step ${index + 1} of ${widget.checks.length}",
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: _muted,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          check["question"]?.toString() ?? "",
          style: const TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: _ink,
            height: 1.3,
          ),
        ),
        if (hint.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFEEF2F7)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.lightbulb_outline_rounded,
                  size: 16,
                  color: Color(0xFFF59E0B),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    hint,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Color(0xFF475569),
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(child: buttons[0]),
            const SizedBox(width: 10),
            Expanded(child: buttons[1]),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Visibility(
              visible: index > 0,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: TextButton(
                onPressed: () => setState(() => index -= 1),
                style: TextButton.styleFrom(
                  foregroundColor: _blue,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text(
                  "Back",
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
                ),
              ),
            ),
            const Spacer(),
            TextButton(
              onPressed: _skipChecks,
              style: TextButton.styleFrom(
                foregroundColor: const Color(0xFF64748B),
                padding: const EdgeInsets.symmetric(horizontal: 4),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                "Skip — just report",
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        const Text(
          "Close cancels. Skip adds this issue without the checks.",
          style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8), height: 1.3),
        ),
      ],
    );
  }

  Widget _answerButton(
    String label,
    String answer, {
    Color background = Colors.white,
    Color foreground = _ink,
    Color borderColor = _border,
  }) {
    return SizedBox(
      height: 46,
      child: OutlinedButton(
        onPressed: () => _answer(answer),
        style: OutlinedButton.styleFrom(
          backgroundColor: background,
          foregroundColor: foreground,
          side: BorderSide(color: borderColor),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: Text(
          label,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }

  Widget _resultPanel({
    required IconData icon,
    required Color color,
    required Color background,
    required String title,
    required String text,
    required String buttonLabel,
    required Color buttonColor,
    required VoidCallback onPressed,
  }) {
    return Column(
      children: [
        const SizedBox(height: 6),
        Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(color: background, shape: BoxShape.circle),
          child: Icon(icon, color: color, size: 28),
        ),
        const SizedBox(height: 14),
        Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 13, color: _muted, height: 1.4),
        ),
        const SizedBox(height: 18),
        SizedBox(
          width: double.infinity,
          height: 46,
          child: FilledButton(
            onPressed: onPressed,
            style: FilledButton.styleFrom(
              backgroundColor: buttonColor,
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text(
              buttonLabel,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }
}

/// Room / equipment picker — owns focus/controllers so closing the sheet
/// does not hit InheritedWidget `_dependents.isEmpty` during dispose.
class _ReportSelectionPickerSheet extends StatefulWidget {
  final String title;
  final String searchHint;
  final List<dynamic> items;
  final String Function(dynamic) label;
  final String Function(dynamic)? subtitle;
  final int? Function(dynamic)? idOf;
  final dynamic selectedItem;
  final bool enableLongPressDetails;
  final List<({String key, String label, String fullName})> categories;
  final String Function(dynamic) categoryIdOf;
  final String Function(dynamic) categoryNameOf;
  final String? Function(dynamic) openReportTicketOf;
  final void Function(dynamic item, String text)? onLongPressDetails;

  const _ReportSelectionPickerSheet({
    required this.title,
    required this.searchHint,
    required this.items,
    required this.label,
    required this.subtitle,
    required this.idOf,
    required this.selectedItem,
    required this.enableLongPressDetails,
    required this.categories,
    required this.categoryIdOf,
    required this.categoryNameOf,
    required this.openReportTicketOf,
    this.onLongPressDetails,
  });

  @override
  State<_ReportSelectionPickerSheet> createState() =>
      _ReportSelectionPickerSheetState();
}

class _ReportSelectionPickerSheetState
    extends State<_ReportSelectionPickerSheet> {
  static const _ink = Color(0xFF1A1A2E);
  static const _muted = Color(0xFF6B7280);
  static const _blue = Color(0xFF0025CC);
  static const _blueSoft = Color(0xFFF3F6FF);

  final _search = TextEditingController();
  String _categoryFilter = "";

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _close([dynamic result]) {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final search = _search.text.trim().toLowerCase();
    final showCategoryChips = widget.categories.isNotEmpty;
    final filtered = widget.items.where((item) {
      if (_categoryFilter.isNotEmpty) {
        final catId = widget.categoryIdOf(item);
        final catName = widget.categoryNameOf(item);
        if (catId != _categoryFilter && catName != _categoryFilter) {
          return false;
        }
      }
      if (search.isEmpty) return true;
      final haystack = [
        widget.label(item),
        widget.categoryNameOf(item),
        if (item is Map) ...[
          item["equipment_asset_tag"]?.toString() ?? "",
          item["equipment_serial_number"]?.toString() ?? "",
          item["equipment_brand_name"]?.toString() ?? "",
          item["equipment_model"]?.toString() ?? "",
        ],
      ].join(" ").toLowerCase();
      return haystack.contains(search);
    }).toList();

    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final sheetHeight = MediaQuery.sizeOf(context).height *
        (showCategoryChips ? 0.68 : 0.58);

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: sheetHeight,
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
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              color: _ink,
                            ),
                          ),
                          if (widget.enableLongPressDetails) ...[
                            const SizedBox(height: 4),
                            const Text(
                              "Hold an item to see full details",
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: _muted,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: "Close",
                      onPressed: () => _close(),
                      icon: const Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: Color(0xFF6B7280),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: TextField(
                  controller: _search,
                  autofocus: false,
                  textInputAction: TextInputAction.search,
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
                  decoration: InputDecoration(
                    hintText: widget.searchHint,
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
                      borderSide: const BorderSide(color: _blue),
                    ),
                  ),
                ),
              ),
              if (showCategoryChips)
                SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    children: [
                      _chip(
                        label: "All",
                        selected: _categoryFilter.isEmpty,
                        onTap: () => setState(() => _categoryFilter = ""),
                      ),
                      ...widget.categories.map(
                        (cat) => Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: _chip(
                            label: cat.label,
                            selected: _categoryFilter == cat.key,
                            onTap: () =>
                                setState(() => _categoryFilter = cat.key),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(28),
                          child: Text(
                            widget.items.isEmpty &&
                                    widget.enableLongPressDetails
                                ? "All equipment for this room is already added."
                                : _categoryFilter.isNotEmpty
                                    ? "No equipment in this classification."
                                    : "No matches. Try another search.",
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                              color: _muted,
                            ),
                          ),
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                        itemCount: filtered.length,
                        itemBuilder: (_, index) {
                          final item = filtered[index];
                          final itemId = widget.idOf?.call(item) ??
                              (item is Map ? item.values.first : null);
                          final isReportable =
                              item is! Map || item["reportable"] != false;
                          final unavailableStatus = item is Map
                              ? (item["unavailable_status"]?.toString().trim() ??
                                  "")
                              : "";
                          final unavailableReason = item is Map
                              ? (item["unavailable_reason"]?.toString().trim() ??
                                  "")
                              : "";
                          final selected = isReportable &&
                              widget.selectedItem != null &&
                              widget.selectedItem == itemId;
                          final openReportTicket = isReportable
                              ? widget.openReportTicketOf(item)
                              : null;
                          final text = widget.label(item);
                          final sub =
                              (widget.subtitle?.call(item) ?? "").trim();

                          final statusPillTone = unavailableStatus.isNotEmpty
                              ? EquipmentBadgeTone.forInventoryStatus(
                                  unavailableStatus,
                                )
                              : null;

                          return ListTile(
                            dense: true,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                            tileColor: !isReportable
                                ? const Color(0xFFF8FAFC)
                                : openReportTicket != null && !selected
                                    ? const Color(0xFFFFFBEB)
                                    : null,
                            selected: selected,
                            selectedTileColor: _blueSoft,
                            onTap: isReportable ? () => _close(item) : null,
                            onLongPress: widget.onLongPressDetails != null
                                ? () =>
                                    widget.onLongPressDetails!(item, text)
                                : null,
                            title: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    text,
                                    style: TextStyle(
                                      fontWeight: selected
                                          ? FontWeight.w800
                                          : FontWeight.w600,
                                      fontSize: 14,
                                      color: !isReportable
                                          ? const Color(0xFF94A3B8)
                                          : selected
                                              ? _blue
                                              : _ink,
                                    ),
                                  ),
                                ),
                                if (!isReportable &&
                                    unavailableStatus.isNotEmpty &&
                                    statusPillTone != null) ...[
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: statusPillTone.background,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: statusPillTone.border,
                                      ),
                                    ),
                                    child: Text(
                                      unavailableStatus,
                                      style: TextStyle(
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        color: statusPillTone.foreground,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            subtitle: (sub.isEmpty &&
                                    openReportTicket == null &&
                                    unavailableReason.isEmpty)
                                ? null
                                : Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (sub.isNotEmpty)
                                        Text(
                                          sub,
                                          style: const TextStyle(
                                            color: Color(0xFF64748B),
                                            fontSize: 12,
                                            fontWeight: FontWeight.w500,
                                          ),
                                        ),
                                      if (!isReportable &&
                                          unavailableReason.isNotEmpty)
                                        Text(
                                          unavailableReason,
                                          style: TextStyle(
                                            color: statusPillTone?.foreground ??
                                                const Color(0xFF64748B),
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      if (openReportTicket != null)
                                        Text(
                                          "Open report: $openReportTicket",
                                          style: const TextStyle(
                                            color: Color(0xFFB45309),
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                    ],
                                  ),
                            trailing: selected
                                ? const Icon(
                                    Icons.check_rounded,
                                    color: _blue,
                                    size: 20,
                                  )
                                : null,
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

  Widget _chip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? const Color(0xFFEEF2FF) : Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
        side: BorderSide(
          color: selected ? _blue : const Color(0xFFE5E7EB),
        ),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: selected ? _blue : const Color(0xFF475569),
            ),
          ),
        ),
      ),
    );
  }
}

/// Success dialog body: ticket chip, summary, priority card, email notice.
class _SubmittedReportSummary extends StatelessWidget {
  final String ticket;
  final String message;
  final String level;
  final List<String> reasons;

  const _SubmittedReportSummary({
    required this.ticket,
    required this.message,
    required this.level,
    required this.reasons,
  });

  static const _ink = Color(0xFF1A1A2E);
  static const _muted = Color(0xFF6B7280);
  static const _blue = Color(0xFF0025CC);
  static const _border = Color(0xFFE2E8F0);

  @override
  Widget build(BuildContext context) {
    final levelColor = ReportPriorities.color(level);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 52,
          height: 52,
          decoration: const BoxDecoration(
            color: Color(0xFFECFDF5),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.check_rounded,
            color: Color(0xFF059669),
            size: 26,
          ),
        ),
        const SizedBox(height: 14),
        const Text(
          "Report submitted",
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        if (ticket.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: const Color(0xFFF3F6FF),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: const Color(0xFFC7D2FE)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.confirmation_number_outlined,
                  size: 15,
                  color: _blue,
                ),
                const SizedBox(width: 6),
                Text(
                  ticket,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.3,
                    color: _blue,
                  ),
                ),
              ],
            ),
          ),
        ],
        if (message.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              color: _muted,
              height: 1.4,
            ),
          ),
        ],
        if (level.isNotEmpty) ...[
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Text(
                      "Priority",
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: _ink,
                      ),
                    ),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: ReportPriorities.softBackground(level),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        level,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: levelColor,
                        ),
                      ),
                    ),
                  ],
                ),
                if (reasons.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  for (final reason in reasons)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 5,
                            height: 5,
                            margin: const EdgeInsets.only(top: 7, right: 8),
                            decoration: BoxDecoration(
                              color: levelColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              reason,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: Color(0xFF475569),
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
          decoration: BoxDecoration(
            color: const Color(0xFFF3F6FF),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.mail_outline_rounded, size: 18, color: _blue),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      "Confirmation emailed",
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: _ink,
                      ),
                    ),
                    SizedBox(height: 3),
                    Text(
                      "Sent to the address on file for this employee ID. "
                      "You'll also get an email when the status changes.",
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: Color(0xFF475569),
                        height: 1.4,
                      ),
                    ),
                    SizedBox(height: 6),
                    Text(
                      "Not you? Tell Maintenance right away so they can "
                      "reset your PIN.",
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFFB45309),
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
    );
  }
}
