import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';

import '../../models/equipment.dart';
import '../../services/maintenance_service.dart';
import '../../utils/api_errors.dart';
import '../../utils/input_limits.dart';
import '../../utils/report_status.dart';

class RecordMaintenanceScreen extends StatefulWidget {
  final Equipment equipment;

  /// When set, save completes this schedule cycle (web parity) instead of
  /// only writing a standalone repair history row.
  final MaintenanceSchedule? completeSchedule;

  const RecordMaintenanceScreen({
    super.key,
    required this.equipment,
    this.completeSchedule,
  });

  @override
  State<RecordMaintenanceScreen> createState() =>
      _RecordMaintenanceScreenState();
}

class _RecordMaintenanceScreenState extends State<RecordMaintenanceScreen> {
  static const _ink = Color(0xFF111827);
  static const _muted = Color(0xFF9CA3AF);
  static const _page = Color(0xFFF3F4F6);
  static const _soft = Color(0xFFF3F4F6);
  static const _blue = Color(0xFF0025CC);
  static const _accent = Color(0xFFFFF200);
  static const _border = Color(0xFFE5E7EB);

  static const _statuses = [
    "Pending",
    "Processing",
    "Resolved",
    "For Replacement",
  ];

  static const _conditions = <(String?, String)>[
    (null, "Auto"),
    ("Good", "Operational"),
    ("Under Maintenance", "Under Maintenance"),
    ("Critical", "Critical"),
    ("Damaged", "Damaged"),
    ("Condemned", "Condemned"),
  ];

  final MaintenanceService _service = MaintenanceService();
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final ImagePicker _picker = ImagePicker();

  final TextEditingController _findings = TextEditingController();
  final TextEditingController _repairAction = TextEditingController();
  final TextEditingController _replacementRemarks = TextEditingController();
  final TextEditingController _partsUsed = TextEditingController();
  final TextEditingController _repairCost = TextEditingController();
  final TextEditingController _downtimeHours = TextEditingController();

  String _status = "Resolved";
  String? _conditionStatus;
  File? _proof;
  bool _saving = false;

  bool get _isReplacement => _status == "For Replacement";

  bool get _isCompleting => widget.completeSchedule != null;

  String get _title =>
      _isCompleting ? "Complete maintenance" : "Log repair";

  @override
  void dispose() {
    _findings.dispose();
    _repairAction.dispose();
    _replacementRemarks.dispose();
    _partsUsed.dispose();
    _repairCost.dispose();
    _downtimeHours.dispose();
    super.dispose();
  }

  Future<void> _pickImage() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera_rounded),
              title: const Text("Take a photo"),
              onTap: () => Navigator.pop(ctx, ImageSource.camera),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_rounded),
              title: const Text("Choose from gallery"),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );
    if (source == null) return;

    final picked = await _picker.pickImage(source: source, imageQuality: 70);
    if (!mounted) return;
    if (picked != null) setState(() => _proof = File(picked.path));
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_findings.text.trim().isEmpty) {
      _snack("Please describe your findings.");
      return;
    }
    if (_isCompleting && _repairAction.text.trim().isEmpty) {
      _snack("Please enter the repair / service action.");
      return;
    }
    if (_isReplacement && _replacementRemarks.text.trim().isEmpty) {
      _snack("Add replacement notes before saving.");
      return;
    }

    double? repairCost;
    double? downtimeHours;
    if (!_isCompleting) {
      final rawCost = _repairCost.text.trim();
      if (rawCost.isNotEmpty) {
        repairCost = double.tryParse(rawCost);
        if (repairCost == null || repairCost < 0) {
          _snack("Repair cost must be a valid non-negative number.");
          return;
        }
      }
      final rawHours = _downtimeHours.text.trim();
      if (rawHours.isNotEmpty) {
        downtimeHours = double.tryParse(rawHours);
        if (downtimeHours == null || downtimeHours < 0) {
          _snack("Downtime hours must be a valid non-negative number.");
          return;
        }
      }
    }

    setState(() => _saving = true);

    final personnelIdStr = await _storage.read(key: "user_id");
    if (!mounted) return;
    final personnelId = int.tryParse(personnelIdStr ?? "");
    if (personnelId == null) {
      setState(() => _saving = false);
      _snack("Your session is missing an account ID. Please sign in again.");
      return;
    }

    try {
      final Response res;
      if (_isCompleting) {
        res = await _service.completeSchedule(
          scheduleId: widget.completeSchedule!.id,
          findings: _findings.text.trim(),
          repairAction: _repairAction.text.trim(),
          maintenanceStatus: _status,
          replacementRemarks: _replacementRemarks.text.trim(),
          proofImagePath: _proof?.path,
        );
      } else {
        res = await _service.storeHistory(
          equipmentId: widget.equipment.id,
          personnelId: personnelId,
          findings: _findings.text.trim(),
          status: _status,
          repairAction: _repairAction.text.trim(),
          replacementRemarks: _replacementRemarks.text.trim(),
          partsUsed: _partsUsed.text.trim(),
          repairCost: repairCost,
          downtimeHours: downtimeHours,
          conditionStatus: _conditionStatus,
          proofImage: _proof,
        );
      }

      final statusOk = res.statusCode == 200 || res.statusCode == 201;
      final ok = statusOk && (res.data is! Map || res.data["success"] != false);

      if (!mounted) return;
      setState(() => _saving = false);

      if (!ok) {
        _snack(
          ApiErrors.failureMessage(
            res.data,
            statusCode: res.statusCode,
            fallback: _isCompleting
                ? "Could not complete this maintenance."
                : "Could not save the maintenance record.",
          ),
        );
        return;
      }

      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          icon: const Icon(Icons.check_circle_rounded,
              color: Color(0xFF22C55E), size: 40),
          title: Text(
            _isCompleting ? "Maintenance completed" : "Repair logged",
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
          content: Text(
            _isCompleting
                ? "Schedule advanced for ${widget.equipment.name}."
                : "${ReportStatuses.label(_status)} record saved for ${widget.equipment.name}.",
            textAlign: TextAlign.center,
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(ctx),
              style: FilledButton.styleFrom(
                backgroundColor: _blue,
                foregroundColor: Colors.white,
              ),
              child: const Text(
                "Done",
                style: TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
          ],
        ),
      );

      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      _snack("Couldn't reach the server. Check your connection.");
    }
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;

    return Scaffold(
      backgroundColor: _page,
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(20, top + 8, 20, 12),
            child: Row(
              children: [
                _CircleButton(
                  icon: Icons.arrow_back_rounded,
                  onTap: () => Navigator.pop(context),
                ),
                Expanded(
                  child: Text(
                    _title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: _ink,
                      letterSpacing: -0.2,
                    ),
                  ),
                ),
                const SizedBox(width: 44),
              ],
            ),
          ),
          Expanded(
            child: SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.fromLTRB(22, 22, 22, 24),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(28),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.06),
                      blurRadius: 24,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _isCompleting ? "Complete maintenance" : "Log repair",
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _muted,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.equipment.name,
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: _ink,
                        letterSpacing: -0.5,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      widget.equipment.qrId,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: _muted,
                        letterSpacing: 0.3,
                      ),
                    ),
                    if (_isCompleting) ...[
                      const SizedBox(height: 14),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEEF4FF),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Text(
                          "Schedule: ${widget.completeSchedule!.title}"
                          "${widget.completeSchedule!.relativeDueLabel.isNotEmpty ? ' · ${widget.completeSchedule!.relativeDueLabel}' : ''}"
                          "\nCompleting advances the next due date for recurring schedules.",
                          style: const TextStyle(
                            fontSize: 12.5,
                            height: 1.4,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF1E3A8A),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 22),
                    _label("Status"),
                    const SizedBox(height: 12),
                    _pills(
                      _statuses,
                      _status,
                      (v) => setState(() => _status = v),
                    ),
                    const SizedBox(height: 22),
                    _label("Findings"),
                    const SizedBox(height: 8),
                    _input(
                      _findings,
                      "What did you find during this maintenance?",
                      maxLines: 4,
                    ),
                    const SizedBox(height: 18),
                    _label("Repair Action", optional: true),
                    const SizedBox(height: 8),
                    _input(
                      _repairAction,
                      "What action did you take?",
                      maxLines: 3,
                      maxLength: InputLimits.remarks,
                    ),
                    if (_isReplacement) ...[
                      const SizedBox(height: 18),
                      _label("Replacement Remarks"),
                      const SizedBox(height: 8),
                      _input(
                        _replacementRemarks,
                        "Notes about the replacement (required).",
                        maxLines: 3,
                        maxLength: InputLimits.remarks,
                      ),
                    ],
                    if (!_isCompleting) ...[
                      const SizedBox(height: 18),
                      _label("Parts Used", optional: true),
                      const SizedBox(height: 8),
                      _input(
                        _partsUsed,
                        "e.g. HDMI cable, power supply, thermal paste",
                        maxLines: 2,
                        maxLength: 1000,
                      ),
                      const SizedBox(height: 18),
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _label("Repair Cost (₱)", optional: true),
                                const SizedBox(height: 8),
                                _input(
                                  _repairCost,
                                  "0.00",
                                  maxLines: 1,
                                  maxLength: 12,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _label("Downtime (hrs)", optional: true),
                                const SizedBox(height: 8),
                                _input(
                                  _downtimeHours,
                                  "0.0",
                                  maxLines: 1,
                                  maxLength: 8,
                                  keyboardType:
                                      const TextInputType.numberWithOptions(
                                    decimal: true,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      _label("Updated Condition", optional: true),
                      const SizedBox(height: 10),
                      _conditionPills(),
                    ],
                    const SizedBox(height: 18),
                    _label("Proof Photo", optional: true),
                    const SizedBox(height: 10),
                    _buildProofPicker(),
                  ],
                ),
              ),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              child: SizedBox(
                width: double.infinity,
                height: 56,
                child: FilledButton(
                  onPressed: _saving ? null : _save,
                  style: FilledButton.styleFrom(
                    backgroundColor: _blue,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor:
                        _blue.withValues(alpha: 0.55),
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                  ),
                  child: _saving
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              Colors.white,
                            ),
                          ),
                        )
                      : Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              _isCompleting
                                  ? Icons.event_available_rounded
                                  : Icons.build_rounded,
                              size: 18,
                              color: _accent,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              _isCompleting
                                  ? "Mark complete"
                                  : "Save repair log",
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.2,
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
    );
  }

  Widget _buildProofPicker() {
    if (_proof != null) {
      return Stack(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Image.file(
              _proof!,
              width: double.infinity,
              height: 180,
              fit: BoxFit.cover,
            ),
          ),
          Positioned(
            top: 8,
            right: 8,
            child: Material(
              color: Colors.black54,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => setState(() => _proof = null),
                child: const SizedBox(
                  width: 34,
                  height: 34,
                  child:
                      Icon(Icons.close_rounded, color: Colors.white, size: 20),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return Material(
      color: _soft,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: _pickImage,
        child: Container(
          width: double.infinity,
          height: 110,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
          ),
          child: const Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(Icons.add_a_photo_outlined, color: _ink, size: 26),
              SizedBox(height: 8),
              Text(
                "Attach a photo",
                style: TextStyle(
                  color: _muted,
                  fontWeight: FontWeight.w600,
                  fontSize: 13.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _label(String text, {bool optional = false}) {
    return Row(
      children: [
        Text(
          text,
          style: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        if (optional) ...[
          const SizedBox(width: 8),
          const Text(
            "Optional",
            style: TextStyle(fontSize: 11.5, color: _muted),
          ),
        ],
      ],
    );
  }

  Widget _input(
    TextEditingController c,
    String hint, {
    int maxLines = 1,
    int maxLength = InputLimits.findings,
    TextInputType? keyboardType,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _border, width: 1),
      ),
      child: TextField(
        controller: c,
        maxLines: maxLines,
        maxLength: maxLength,
        keyboardType: keyboardType,
        inputFormatters: [LengthLimitingTextInputFormatter(maxLength)],
        buildCounter: (
          context, {
          required currentLength,
          required isFocused,
          maxLength,
        }) =>
            null,
        style: const TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w600,
          color: _ink,
        ),
        decoration: InputDecoration(
          border: InputBorder.none,
          hintText: hint,
          hintStyle: const TextStyle(
            color: _muted,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }

  Widget _pills(
    List<String> options,
    String selected,
    ValueChanged<String> onChanged,
  ) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final option in options)
          GestureDetector(
            onTap: () => onChanged(option),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: selected == option ? _blue : _soft,
                borderRadius: BorderRadius.circular(22),
              ),
              child: Text(
                ReportStatuses.label(option),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: selected == option ? Colors.white : _ink,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _conditionPills() {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final entry in _conditions)
          GestureDetector(
            onTap: () => setState(() => _conditionStatus = entry.$1),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: _conditionStatus == entry.$1 ? _blue : _soft,
                borderRadius: BorderRadius.circular(22),
              ),
              child: Text(
                entry.$2,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: _conditionStatus == entry.$1 ? Colors.white : _ink,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _CircleButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onTap;

  const _CircleButton({required this.icon, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Icon(icon, size: 20, color: const Color(0xFF111827)),
        ),
      ),
    );
  }
}
