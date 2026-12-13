import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart';

import 'package:flutter/services.dart';

import '../../models/maintenance_report.dart';
import '../../services/maintenance_service.dart';
import '../../services/role_session.dart';
import '../../utils/api_errors.dart';
import '../../utils/input_limits.dart';
import '../../utils/proof_image.dart';
import '../../utils/report_status.dart';
import '../../widgets/anchored_dropdown.dart';
import '../../widgets/report_photo_attachment.dart';
import '../../widgets/sweet_alert.dart';

class ReportDetailScreen extends StatefulWidget {
  final int reportId;

  const ReportDetailScreen({super.key, required this.reportId});

  @override
  State<ReportDetailScreen> createState() => _ReportDetailScreenState();
}

class _ReportDetailScreenState extends State<ReportDetailScreen> {
  static const _ink = Color(0xFF0F172A);
  static const _muted = Color(0xFF64748B);
  static const _bg = Color(0xFFF3F4F6);
  static const _statusAction = Color(0xFF0025CC);

  final MaintenanceService _service = MaintenanceService();
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final TextEditingController _remarks = TextEditingController();
  final Set<int> _selectedItemIds = {};
  final Map<int, String> _itemDecisions = {};

  late Future<MaintenanceReport?> _future;
  bool _submitting = false;
  bool _hasChanges = false;
  int? _personnelId;
  bool _isSystemAdmin = false;
  File? _image;
  String? _selectedStatus;
  String? _statusValidationError;
  String? _equipmentValidationError;

  @override
  void initState() {
    super.initState();
    _loadPersonnelId();
    _reload();
  }

  @override
  void dispose() {
    _remarks.dispose();
    super.dispose();
  }

  Future<void> _loadPersonnelId() async {
    final raw = await _storage.read(key: "user_id");
    final roleIdRaw = await _storage.read(key: RoleSession.roleIdKey);
    final roleIdsRaw = await _storage.read(key: RoleSession.roleIdsKey);
    final activeRole = int.tryParse(roleIdRaw ?? "");
    final roleIds = (roleIdsRaw ?? "")
        .split(",")
        .map((e) => int.tryParse(e.trim()))
        .whereType<int>()
        .toList();
    if (!mounted) return;
    setState(() {
      _personnelId = int.tryParse(raw ?? "");
      _isSystemAdmin = activeRole == RoleSession.adminRoleId ||
          roleIds.contains(RoleSession.adminRoleId);
    });
  }

  void _reload() {
    setState(() {
      _future = _service.getReport(widget.reportId);
      _selectedItemIds.clear();
      _itemDecisions.clear();
      _selectedStatus = null;
      _image = null;
      _statusValidationError = null;
      _equipmentValidationError = null;
    });
  }

  void _clearValidationErrors() {
    if (_statusValidationError == null && _equipmentValidationError == null) {
      return;
    }
    setState(() {
      _statusValidationError = null;
      _equipmentValidationError = null;
    });
  }

  Widget _inlineValidationText(String? message) {
    if (message == null || message.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 16,
            color: Color(0xFFDC2626),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: Color(0xFFDC2626),
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<String> _allowedStatuses(MaintenanceReport report) {
    switch (report.status) {
      case ReportStatuses.pending:
        return const [
          ReportStatuses.processing,
          ReportStatuses.rejected,
          ReportStatuses.closedCancelled,
        ];
      case ReportStatuses.processing:
        return const [
          ReportStatuses.waitingForParts,
          ReportStatuses.forReplacement,
          ReportStatuses.resolved,
        ];
      case ReportStatuses.waitingForParts:
        return const [
          ReportStatuses.processing,
          ReportStatuses.forReplacement,
          ReportStatuses.resolved,
          ReportStatuses.closedCancelled,
        ];
      case ReportStatuses.forReplacement:
        return const [
          ReportStatuses.resolved,
          ReportStatuses.closedCancelled,
        ];
      default:
        return const [];
    }
  }

  bool _canUpdate(MaintenanceReport report) {
    if (_allowedStatuses(report).isEmpty) return false;
    if (_isSystemAdmin) return true;
    // In Progress / Waiting for Parts: must be the assigned handler.
    if (report.status == ReportStatuses.processing ||
        report.status == ReportStatuses.waitingForParts) {
      return report.assignedPersonnelId != null &&
          report.assignedPersonnelId == _personnelId;
    }
    // For Replacement: allow when unassigned (API) or assigned to me.
    if (report.status == ReportStatuses.forReplacement) {
      return report.assignedPersonnelId == null ||
          report.assignedPersonnelId == _personnelId;
    }
    return true;
  }

  Color _statusColor(String status) => ReportStatuses.color(status);

  bool _isWorkingStatus(String status) =>
      status == ReportStatuses.processing ||
      status == ReportStatuses.waitingForParts;

  bool _useMultiItemDecisions(MaintenanceReport report) =>
      _isWorkingStatus(report.status) &&
      report.isMultiItem &&
      report.openItems.isNotEmpty;

  List<String> _itemTargetStatuses(MaintenanceReportItem item) {
    if (item.status == ReportStatuses.waitingForParts) {
      return const [
        ReportStatuses.processing,
        ReportStatuses.resolved,
        ReportStatuses.forReplacement,
      ];
    }
    return const [
      ReportStatuses.waitingForParts,
      ReportStatuses.resolved,
      ReportStatuses.forReplacement,
    ];
  }

  void _applyAllItemStatus(MaintenanceReport report, String target) {
    setState(() {
      for (final item in report.openItems) {
        if (item.status != target) {
          _itemDecisions[item.id] = target;
        }
      }
      _equipmentValidationError = null;
    });
  }

  Future<String?> _fetchReplacementStockNotice(
    int reportId, {
    List<int>? itemIds,
  }) async {
    try {
      final data = await _service.getReplacementStock(
        reportId: reportId,
        itemIds: itemIds,
      );
      if (data == null || data["has_stock"] != true) return null;
      final rawItems = data["items"];
      if (rawItems is! List) return null;

      final lines = <String>[];
      for (final raw in rawItems) {
        if (raw is! Map) continue;
        final candidates = raw["candidates"];
        if (candidates is! List || candidates.isEmpty) continue;
        final name = (raw["name"] ?? "Equipment").toString();
        final rooms = candidates
            .whereType<Map>()
            .map((c) => (c["storage"] ?? "").toString().trim())
            .where((r) => r.isNotEmpty)
            .toSet()
            .join(", ");
        final count = candidates.length;
        final roomPart = rooms.isNotEmpty ? " in $rooms" : "";
        lines.add(
          "• $name: $count spare unit${count == 1 ? '' : 's'}$roomPart",
        );
      }

      if (lines.isEmpty) return null;
      return "Spare stock available:\n${lines.join('\n')}\nYou can swap from stock on the web portal instead of procuring.";
    } catch (_) {
      return null;
    }
  }

  Widget _buildReplacementStockBanner(String notice) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFBFDBFE)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.inventory_2_outlined,
              size: 18,
              color: Color(0xFF1D4ED8),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              notice,
              style: const TextStyle(
                fontSize: 12.5,
                color: Color(0xFF1E3A8A),
                fontWeight: FontWeight.w600,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _submitItemDecisions(MaintenanceReport report) async {
    if (_submitting) return;
    if (_itemDecisions.isEmpty) {
      setState(() {
        _equipmentValidationError =
            "Choose a new status for at least one open equipment item.";
      });
      return;
    }

    if (_image != null) {
      final photoError = await ProofImage.validate(_image);
      if (photoError != null && mounted) {
        await showSweetAlertError(
          context: context,
          title: "Invalid photo",
          message: photoError,
        );
        return;
      }
    }

    final counts = <String, int>{};
    final replacementItemIds = <int>[];
    for (final entry in _itemDecisions.entries) {
      final lbl = ReportStatuses.label(entry.value);
      counts[lbl] = (counts[lbl] ?? 0) + 1;
      if (entry.value == ReportStatuses.forReplacement) {
        replacementItemIds.add(entry.key);
      }
    }
    final summaryLines =
        counts.entries.map((e) => "• ${e.value} ${e.key}").join("\n");

    String? stockNotice;
    if (replacementItemIds.isNotEmpty) {
      stockNotice = await _fetchReplacementStockNotice(
        report.id,
        itemIds: replacementItemIds,
      );
    }

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          "Update ${_itemDecisions.length} equipment item${_itemDecisions.length == 1 ? '' : 's'}?",
          style: const TextStyle(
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
              "Apply these status changes:\n\n$summaryLines",
              style:
                  const TextStyle(fontSize: 13.5, color: _muted, height: 1.45),
            ),
            if (stockNotice != null) ...[
              const SizedBox(height: 12),
              _buildReplacementStockBanner(stockNotice),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text("Cancel"),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: _statusAction),
            child: Text("Update status (${_itemDecisions.length})"),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _submitting = true);
    try {
      final response = await _service.updateReportStatus(
        reportId: report.id,
        itemStatuses: Map<int, String>.from(_itemDecisions),
        remarks: _remarks.text.trim(),
        proofImage: _image,
      );
      if (!mounted) return;

      final data = response.data;
      final ok = response.statusCode != null &&
          response.statusCode! < 400 &&
          data is Map &&
          data["success"] == true;

      if (!ok) {
        final message = ApiErrors.failureMessage(
          data,
          statusCode: response.statusCode,
          fallback: "Unable to update report.",
        );
        await showSweetAlertError(
          context: context,
          title: "Unable to update",
          message: message,
        );
        return;
      }

      final body = Map<String, dynamic>.from(data);
      final message = ApiErrors.messageFrom(body) ?? "Report updated.";

      await showSweetAlertSuccess(
        context: context,
        title: "Status updated",
        message: message,
      );

      if (!mounted) return;
      _hasChanges = true;
      _remarks.clear();
      _image = null;
      _itemDecisions.clear();

      if (body["report"] is Map) {
        final updated = MaintenanceReport.fromJson(
          Map<String, dynamic>.from(body["report"] as Map),
        );
        if (updated.openItems.isEmpty &&
            !const {
              ReportStatuses.pending,
              ReportStatuses.processing,
              ReportStatuses.waitingForParts,
            }.contains(updated.status)) {
          Navigator.pop(context, true);
          return;
        }
      }

      _reload();
    } catch (_) {
      if (!mounted) return;
      await showSweetAlertError(
        context: context,
        title: "Unable to update",
        message: ApiErrors.noConnection,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Widget _buildEquipmentDecisionsSection(MaintenanceReport report) {
    final openItems = report.openItems;
    final hasWaiting =
        openItems.any((i) => i.status == ReportStatuses.waitingForParts);
    final applyAllTargets = <String>[
      if (hasWaiting) ReportStatuses.processing,
      ReportStatuses.waitingForParts,
      ReportStatuses.resolved,
      ReportStatuses.forReplacement,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text(
              "Equipment decisions",
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 14,
                color: _ink,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: _statusAction.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                "${_itemDecisions.length} selected",
                style: const TextStyle(
                  color: _statusAction,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const Spacer(),
            Text(
              "${openItems.length} open item${openItems.length == 1 ? '' : 's'}",
              style: const TextStyle(
                color: _muted,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFE2E8F0)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const BouncingScrollPhysics(),
            child: Row(
              children: [
                const Text(
                  "APPLY ALL:",
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                    color: _muted,
                  ),
                ),
                const SizedBox(width: 8),
                for (var idx = 0; idx < applyAllTargets.length; idx++) ...[
                  if (idx > 0) const SizedBox(width: 6),
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: _submitting
                        ? null
                        : () =>
                            _applyAllItemStatus(report, applyAllTargets[idx]),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: ReportStatuses.color(applyAllTargets[idx])
                              .withValues(alpha: 0.4),
                        ),
                      ),
                      child: Text(
                        ReportStatuses.label(applyAllTargets[idx]),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: ReportStatuses.color(applyAllTargets[idx]),
                        ),
                      ),
                    ),
                  ),
                ],
                if (_itemDecisions.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: _submitting
                        ? null
                        : () => setState(() => _itemDecisions.clear()),
                    child: const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      child: Text(
                        "Clear",
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: _muted,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        for (final item in openItems) ...[
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: _itemDecisions.containsKey(item.id)
                    ? ReportStatuses.color(_itemDecisions[item.id]!)
                        .withValues(alpha: 0.55)
                    : const Color(0xFFE2E8F0),
                width: _itemDecisions.containsKey(item.id) ? 1.4 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.equipmentName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 14,
                              color: _ink,
                            ),
                          ),
                          if ((item.assetTag ?? "").trim().isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF1F5F9),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: const Color(0xFFE2E8F0),
                                ),
                              ),
                              child: Text(
                                item.assetTag!.trim(),
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF475569),
                                  letterSpacing: 0.2,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: _statusColor(item.status).withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        ReportStatuses.label(item.status),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: _statusColor(item.status),
                        ),
                      ),
                    ),
                  ],
                ),
                if (item.issue != null && item.issue!.trim().isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    item.issue!.trim(),
                    style: const TextStyle(
                      fontSize: 12,
                      color: _muted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  physics: const BouncingScrollPhysics(),
                  child: Row(
                    children: [
                      for (var tIdx = 0;
                          tIdx < _itemTargetStatuses(item).length;
                          tIdx++) ...[
                        if (tIdx > 0) const SizedBox(width: 6),
                        () {
                          final target = _itemTargetStatuses(item)[tIdx];
                          final selected = _itemDecisions[item.id] == target;
                          final color = ReportStatuses.color(target);
                          return InkWell(
                            borderRadius: BorderRadius.circular(10),
                            onTap: _submitting
                                ? null
                                : () {
                                    setState(() {
                                      if (selected) {
                                        _itemDecisions.remove(item.id);
                                      } else {
                                        _itemDecisions[item.id] = target;
                                      }
                                      _equipmentValidationError = null;
                                    });
                                  },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: selected
                                    ? color.withValues(alpha: 0.12)
                                    : Colors.white,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(
                                  color: selected
                                      ? color
                                      : const Color(0xFFE2E8F0),
                                  width: selected ? 1.5 : 1,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: color,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    ReportStatuses.label(target),
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: selected
                                          ? FontWeight.w800
                                          : FontWeight.w700,
                                      color: selected ? color : _ink,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }(),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
        _inlineValidationText(_equipmentValidationError),
        const SizedBox(height: 8),
        TextField(
          controller: _remarks,
          minLines: 2,
          maxLines: 4,
          maxLength: InputLimits.remarks,
          inputFormatters: [
            LengthLimitingTextInputFormatter(InputLimits.remarks),
          ],
          buildCounter: (
            context, {
            required currentLength,
            required isFocused,
            maxLength,
          }) =>
              null,
          decoration: InputDecoration(
            hintText: "Remarks (optional)",
            filled: true,
            fillColor: Colors.white,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        const SizedBox(height: 12),
        ReportPhotoAttachment(
          image: _image,
          enabled: !_submitting,
          maxBytes: ProofImage.maxBytesMaintenance,
          onChanged: (file) => setState(() => _image = file),
        ),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: _submitting || _itemDecisions.isEmpty
                ? null
                : () => _submitItemDecisions(report),
            style: FilledButton.styleFrom(
              backgroundColor: _statusAction,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text(
              _itemDecisions.isEmpty
                  ? "Update status"
                  : "Update status (${_itemDecisions.length})",
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ),
        ),
      ],
    );
  }

  bool _mustSelectEquipment(MaintenanceReport report) {
    if (!_isWorkingStatus(report.status) ||
        !report.isMultiItem ||
        report.openItems.isEmpty) {
      return false;
    }
    // Matches web: item selection is required only for Resolved or For Replacement.
    if (_selectedStatus != null &&
        _selectedStatus != ReportStatuses.resolved &&
        _selectedStatus != ReportStatuses.forReplacement) {
      return false;
    }
    return true;
  }

  bool _canSubmitInProgressUpdate(MaintenanceReport report) {
    if (report.openItems.isEmpty) return false;
    if (!_mustSelectEquipment(report)) return true;
    return _selectedItemIds.isNotEmpty;
  }

  String _selectedEquipmentSummary(MaintenanceReport report) {
    if (_mustSelectEquipment(report) && _selectedItemIds.isNotEmpty) {
      return report.items
          .where((item) => _selectedItemIds.contains(item.id))
          .map((item) => item.equipmentName)
          .join(", ");
    }

    return report.equipmentDisplay;
  }

  Future<bool> _confirmStatusUpdate({
    required MaintenanceReport report,
    required String status,
  }) async {
    final equipmentLine = _selectedEquipmentSummary(report);
    final remarks = _remarks.text.trim();

    String title;
    String message;
    IconData icon;
    Color iconBg;
    Color iconColor;
    String confirmLabel;

    switch (status) {
      case ReportStatuses.processing:
        title = report.status == ReportStatuses.waitingForParts
            ? "Resume in progress?"
            : "Mark as in progress?";
        message = report.status == ReportStatuses.waitingForParts
            ? "Move this report back to In Progress now that parts are ready?"
            : (report.isMultiItem
                ? "You will be assigned to handle this report with ${report.items.length} equipment items. You can resolve or replace each item separately afterward."
                : "You will be assigned to handle this report. This action cannot be undone.");
        icon = Icons.play_arrow_rounded;
        iconBg = const Color(0xFFEFF6FF);
        iconColor = const Color(0xFF2563EB);
        confirmLabel = report.status == ReportStatuses.waitingForParts
            ? "Resume"
            : "Start";
        break;
      case ReportStatuses.waitingForParts:
        title = "Mark waiting for parts?";
        message =
            "This report will stay open as Waiting for Parts until replacement parts arrive.";
        icon = Icons.hourglass_top_rounded;
        iconBg = const Color(0xFFFFF7ED);
        iconColor = const Color(0xFFEA580C);
        confirmLabel = "Confirm";
        break;
      case "Rejected":
        title = "Reject report?";
        message =
            "This will reject the entire report for $equipmentLine. This action cannot be undone.";
        icon = Icons.block_rounded;
        iconBg = const Color(0xFFFEF2F2);
        iconColor = const Color(0xFFDC2626);
        confirmLabel = "Reject";
        break;
      case "Resolved":
        title = "Mark as resolved?";
        message = _mustSelectEquipment(report)
            ? "Mark the selected equipment as resolved:\n$equipmentLine"
            : "Mark this report as resolved for $equipmentLine.";
        icon = Icons.check_circle_outline_rounded;
        iconBg = const Color(0xFFECFDF5);
        iconColor = const Color(0xFF16A34A);
        confirmLabel = "Resolve";
        break;
      case "For Replacement":
        title = "Send for replacement?";
        message = _mustSelectEquipment(report)
            ? "Submit the selected equipment for replacement:\n$equipmentLine\n\nThis may create a procurement request."
            : "Submit this report for replacement. This may create a procurement request.";
        icon = Icons.sync_problem_rounded;
        iconBg = const Color(0xFFFFF7ED);
        iconColor = const Color(0xFFEA580C);
        confirmLabel = "Submit";
        break;
      case "Closed / Cancelled":
        title = "Close / cancel report?";
        message =
            "This will close the report for $equipmentLine as an administrative close. This action cannot be undone.";
        icon = Icons.cancel_outlined;
        iconBg = const Color(0xFFF1F5F9);
        iconColor = const Color(0xFF64748B);
        confirmLabel = "Close";
        break;
      default:
        title = "Update status?";
        message = "Change this report to $status?";
        icon = Icons.info_outline_rounded;
        iconBg = const Color(0xFFF1F5F9);
        iconColor = _ink;
        confirmLabel = "Confirm";
    }

    if (remarks.isNotEmpty &&
        (status == "Resolved" ||
            status == "For Replacement" ||
            status == "Rejected" ||
            status == "Closed / Cancelled")) {
      message = "$message\n\nRemarks: $remarks";
    }

    String? stockNotice;
    if (status == ReportStatuses.forReplacement) {
      stockNotice = await _fetchReplacementStockNotice(
        report.id,
        itemIds:
            _mustSelectEquipment(report) ? _selectedItemIds.toList() : null,
      );
      if (!mounted) return false;
    }

    final result = await showDialog<bool>(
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
            padding: const EdgeInsets.fromLTRB(22, 26, 22, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: iconBg,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(icon, color: iconColor, size: 24),
                ),
                const SizedBox(height: 16),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  message,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: _muted,
                    height: 1.35,
                  ),
                ),
                if (stockNotice != null) ...[
                  const SizedBox(height: 14),
                  _buildReplacementStockBanner(stockNotice),
                ],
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
                            borderRadius: BorderRadius.circular(16),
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
                        onPressed: () =>
                            Navigator.of(dialogContext).pop(true),
                        style: FilledButton.styleFrom(
                          backgroundColor: status == "Rejected"
                              ? const Color(0xFFDC2626)
                              : _statusAction,
                          foregroundColor: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                          minimumSize: const Size.fromHeight(46),
                        ),
                        child: Text(
                          confirmLabel,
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

    return result == true;
  }

  Future<void> _submitStatus(
    MaintenanceReport report,
    String status,
  ) async {
    if (_submitting) return;

    if (status.isEmpty) {
      setState(() {
        _statusValidationError = "Select a status first.";
        _equipmentValidationError = null;
      });
      return;
    }

    if (_mustSelectEquipment(report) && _selectedItemIds.isEmpty) {
      setState(() {
        _equipmentValidationError =
            "Select at least one equipment item before updating status.";
        _statusValidationError = null;
      });
      return;
    }

    final remarksRequired = status == "Resolved" ||
        status == "For Replacement" ||
        status == "Rejected" ||
        status == "Closed / Cancelled";
    if (remarksRequired && _remarks.text.trim().isEmpty) {
      setState(() {
        _statusValidationError = status == "For Replacement"
            ? "Add replacement notes before submitting."
            : "Remarks are required for this status.";
        _equipmentValidationError = null;
      });
      return;
    }

    final photoErr = await ProofImage.validate(
      _image,
      maxBytes: ProofImage.maxBytesMaintenance,
    );
    if (photoErr != null) {
      if (!mounted) return;
      setState(() => _statusValidationError = photoErr);
      return;
    }

    _clearValidationErrors();

    final confirmed = await _confirmStatusUpdate(
      report: report,
      status: status,
    );
    if (!confirmed || !mounted) return;

    final usePartial = _isWorkingStatus(report.status) &&
        report.isMultiItem &&
        _selectedItemIds.isNotEmpty &&
        (status == ReportStatuses.resolved ||
            status == ReportStatuses.forReplacement);

    setState(() => _submitting = true);

    try {
      final response = await _service.updateReportStatus(
        reportId: report.id,
        status: status,
        remarks: _remarks.text.trim(),
        reportItemIds: usePartial ? _selectedItemIds.toList() : null,
        proofImage: _image,
      );

      if (!mounted) return;

      final data = response.data;
      final ok = response.statusCode != null &&
          response.statusCode! < 400 &&
          data is Map &&
          data["success"] == true;

      if (!ok) {
        final message = ApiErrors.failureMessage(
          data,
          statusCode: response.statusCode,
          fallback: "Unable to update report.",
        );
        await showSweetAlertError(
          context: context,
          title: "Unable to update",
          message: message,
        );
        return;
      }

      final body = Map<String, dynamic>.from(data);
      final message = ApiErrors.messageFrom(body) ?? "Report updated.";
      final partial = body["partial"] == true;

      await showSweetAlertSuccess(
        context: context,
        title: sweetAlertTitleForStatus(status, partial: partial),
        message: message,
      );

      if (!mounted) return;

      _hasChanges = true;
      _remarks.clear();
      _image = null;

      if (body["report"] is Map) {
        final updated = MaintenanceReport.fromJson(
          Map<String, dynamic>.from(body["report"] as Map),
        );
        if (updated.openItems.isEmpty &&
            !const {
              ReportStatuses.pending,
              ReportStatuses.processing,
              ReportStatuses.waitingForParts,
            }.contains(updated.status)) {
          Navigator.pop(context, true);
          return;
        }
      }

      if (partial ||
          report.isMultiItem ||
          status == ReportStatuses.processing ||
          status == ReportStatuses.waitingForParts) {
        _reload();
        return;
      }

      Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      await showSweetAlertError(
        context: context,
        title: "Update failed",
        message: "Failed to update report. Please try again.",
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _startInProgress(MaintenanceReport report) async {
    await _submitStatus(report, ReportStatuses.processing);
  }

  Future<void> _promptInProgressUpdate(MaintenanceReport report) async {
    final status = _selectedStatus;
    if (status == null || status.isEmpty) {
      setState(() {
        _statusValidationError = "Select a status first.";
        _equipmentValidationError = null;
      });
      return;
    }

    await _submitStatus(report, status);
  }

  String _updateSubtitle(MaintenanceReport report) {
    if (_isWorkingStatus(report.status) && report.isMultiItem) {
      return "Resolve fixable items and send others for replacement — one decision at a time.";
    }
    return "Confirm before every status change. Updates cannot be undone on mobile.";
  }

  @override
  Widget build(BuildContext context) {
    final dateFmt = DateFormat("MMM d, yyyy · h:mm a");

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_hasChanges);
      },
      child: Scaffold(
      backgroundColor: _bg,
      appBar: AppBar(
        backgroundColor: _bg,
        elevation: 0,
        foregroundColor: _ink,
        title: const Text(
          "Report Details",
          style: TextStyle(fontWeight: FontWeight.w700, color: _ink),
        ),
      ),
      body: FutureBuilder<MaintenanceReport?>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }

          if (snapshot.hasError) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      "Couldn't load report details.",
                      style: TextStyle(color: _muted),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: _reload,
                      child: const Text("Retry"),
                    ),
                  ],
                ),
              ),
            );
          }

          final report = snapshot.data;
          if (report == null) {
            return const Center(child: Text("Report not found."));
          }

          final allowed = _allowedStatuses(report);
          final canUpdate = _canUpdate(report);

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              _InfoCard(
                title: report.ticketCode,
                subtitle: report.equipmentDisplay,
                children: [
                  _RowLabel("Status", ReportStatuses.label(report.status)),
                  _RowLabel("Priority", report.priority),
                  if (report.priorityReason != null &&
                      report.priorityReason!.trim().isNotEmpty)
                    _RowLabel("Priority reason", report.priorityReason!),
                  _RowLabel("Issue", report.issueDisplay),
                  if (report.room.isNotEmpty) _RowLabel("Room", report.room),
                  if (report.reporterName != null)
                    _RowLabel("Reporter", report.reporterName!),
                  _RowLabel("Assigned", report.assignedHandler),
                  if (report.submittedAt != null)
                    _RowLabel(
                      "Submitted",
                      dateFmt.format(report.submittedAt!),
                    ),
                  if (report.description != null &&
                      report.description!.trim().isNotEmpty)
                    _RowLabel("Notes", report.description!),
                  if (report.hasMixedItemStatuses)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        "Items on this ticket can have different outcomes (e.g. one resolved, another for replacement).",
                        style: TextStyle(
                          color: Colors.blue.shade800,
                          fontSize: 12,
                          height: 1.35,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              _InfoCard(
                title: "Equipment items · ${report.items.length}",
                subtitle: report.items.length > 5
                    ? "Swipe horizontally to browse all ${report.items.length} items."
                    : (report.isMultiItem
                        ? "Each item can be handled separately once work is in progress."
                        : "Single equipment report"),
                children: report.items.length > 5
                    ? [
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final cardWidth =
                                (constraints.maxWidth * 0.86).clamp(240.0, 340.0);
                            return SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              physics: const BouncingScrollPhysics(),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (var i = 0; i < report.items.length; i++) ...[
                                    if (i > 0) const SizedBox(width: 10),
                                    SizedBox(
                                      width: cardWidth,
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Padding(
                                            padding: const EdgeInsets.only(
                                              left: 2,
                                              bottom: 4,
                                            ),
                                            child: Text(
                                              "Item ${i + 1} of ${report.items.length}",
                                              style: const TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w700,
                                                color: _muted,
                                              ),
                                            ),
                                          ),
                                          _EquipmentItemCard(
                                            item: report.items[i],
                                            statusColor: _statusColor(
                                              report.items[i].status,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            );
                          },
                        ),
                      ]
                    : report.items
                        .map((item) => _EquipmentItemCard(
                              item: item,
                              statusColor: _statusColor(item.status),
                            ))
                        .toList(),
              ),
              if (canUpdate) ...[
                const SizedBox(height: 12),
                _InfoCard(
                  title: "Update status",
                  subtitle: _updateSubtitle(report),
                  children: [
                    if (_useMultiItemDecisions(report)) ...[
                      _buildEquipmentDecisionsSection(report),
                    ] else if (report.status == "Pending") ...[
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: _submitting
                              ? null
                              : () => _startInProgress(report),
                          style: FilledButton.styleFrom(
                            backgroundColor: _statusAction,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            "Mark as In Progress",
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        report.isMultiItem
                            ? "After starting, you can resolve or send individual equipment for replacement."
                            : "Starting this report will make you responsible for handling it.",
                        style: const TextStyle(color: _muted, fontSize: 12),
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        "Or close this report",
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: _ink,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _remarks,
                        minLines: 2,
                        maxLines: 4,
                        maxLength: InputLimits.remarks,
                        inputFormatters: [
                          LengthLimitingTextInputFormatter(InputLimits.remarks),
                        ],
                        buildCounter: (
                          context, {
                          required currentLength,
                          required isFocused,
                          maxLength,
                        }) =>
                            null,
                        onChanged: (_) {
                          if (_statusValidationError != null) {
                            setState(() => _statusValidationError = null);
                          }
                        },
                        decoration: InputDecoration(
                          hintText: "Remarks required to reject or close",
                          filled: true,
                          fillColor: Colors.white,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                      _inlineValidationText(_statusValidationError),
                      const SizedBox(height: 12),
                      ReportPhotoAttachment(
                        image: _image,
                        enabled: !_submitting,
                        maxBytes: ProofImage.maxBytesMaintenance,
                        onChanged: (file) => setState(() => _image = file),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          onPressed: _submitting
                              ? null
                              : () => _submitStatus(report, "Rejected"),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFFDC2626),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            "Reject Report",
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton(
                          onPressed: _submitting
                              ? null
                              : () => _submitStatus(
                                    report,
                                    ReportStatuses.closedCancelled,
                                  ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: const Color(0xFF64748B),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            "Close / Cancel",
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ] else if (_isWorkingStatus(report.status) ||
                        report.status == ReportStatuses.forReplacement) ...[
                      AnchoredDropdown<String?>(
                        labelText: "Change status",
                        placeholder: "Select status",
                        value: _selectedStatus,
                        height: 50,
                        enabled: !_submitting,
                        hasError: _statusValidationError != null,
                        maxVisibleItems: 5,
                        options: allowed
                            .map(
                              (status) => AnchoredDropdownOption<String?>(
                                value: status,
                                label: ReportStatuses.label(status),
                              ),
                            )
                            .toList(),
                        onChanged: (value) => setState(() {
                          _selectedStatus = value;
                          _statusValidationError = null;
                        }),
                      ),
                      _inlineValidationText(_statusValidationError),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _remarks,
                        minLines: 2,
                        maxLines: 4,
                        maxLength: InputLimits.remarks,
                        inputFormatters: [
                          LengthLimitingTextInputFormatter(InputLimits.remarks),
                        ],
                        buildCounter: (
                          context, {
                          required currentLength,
                          required isFocused,
                          maxLength,
                        }) =>
                            null,
                        onChanged: (_) {
                          if (_statusValidationError != null) {
                            setState(() => _statusValidationError = null);
                          }
                        },
                        decoration: InputDecoration(
                          hintText: _selectedStatus == ReportStatuses.forReplacement
                              ? "Replacement notes (required)"
                              : _selectedStatus == ReportStatuses.waitingForParts
                                  ? "Parts needed or supplier notes (optional)"
                                  : _selectedStatus == ReportStatuses.resolved ||
                                          _selectedStatus == ReportStatuses.rejected ||
                                          _selectedStatus == ReportStatuses.closedCancelled
                                      ? "Remarks (required)"
                                      : "Remarks (optional)",
                          filled: true,
                          fillColor: Colors.white,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      ReportPhotoAttachment(
                        image: _image,
                        enabled: !_submitting,
                        maxBytes: ProofImage.maxBytesMaintenance,
                        onChanged: (file) => setState(() => _image = file),
                      ),
                      const SizedBox(height: 12),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: _submitting ||
                                  !_canSubmitInProgressUpdate(report)
                              ? null
                              : () => _promptInProgressUpdate(report),
                          style: FilledButton.styleFrom(
                            backgroundColor: _statusAction,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            "Update Status",
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              if (!canUpdate && allowed.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _isWorkingStatus(report.status) ||
                            report.status == ReportStatuses.forReplacement
                        ? "Only the assigned personnel can update this report."
                        : "This report cannot be updated from its current status.",
                    style: const TextStyle(color: _muted),
                  ),
                ),
            ],
          );
        },
      ),
    ),
    );
  }
}

class _EquipmentItemCard extends StatefulWidget {
  final MaintenanceReportItem item;
  final Color statusColor;

  const _EquipmentItemCard({
    required this.item,
    required this.statusColor,
  });

  @override
  State<_EquipmentItemCard> createState() => _EquipmentItemCardState();
}

class _EquipmentItemCardState extends State<_EquipmentItemCard> {
  bool _expanded = false;

  /// Always-visible identity fields (collapsed).
  List<MapEntry<String, String>> get _importantRows {
    String dash(String? v) =>
        (v == null || v.trim().isEmpty) ? "—" : v.trim();
    final item = widget.item;
    final brandModel = [
      if ((item.brand ?? "").trim().isNotEmpty) item.brand!.trim(),
      if ((item.model ?? "").trim().isNotEmpty) item.model!.trim(),
    ].join(" · ");

    return [
      MapEntry("Room", dash(item.room)),
      MapEntry("Asset tag", dash(item.assetTag)),
      MapEntry("Condition", dash(item.condition)),
      MapEntry(
        "Brand / Model",
        brandModel.isEmpty ? "—" : brandModel,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final statusColor = widget.statusColor;

    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.equipmentName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF0F172A),
                        fontSize: 15,
                      ),
                    ),
                    if (item.issue != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        "Issue: ${item.issue}",
                        style: const TextStyle(
                          color: Color(0xFF64748B),
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              _StatusChip(
                label: ReportStatuses.label(item.status),
                color: statusColor,
              ),
            ],
          ),
          if (!item.isListed) ...[
            const SizedBox(height: 8),
            const Text(
              "Manual entry — no inventory record linked.",
              style: TextStyle(color: Color(0xFF94A3B8), fontSize: 11),
            ),
          ] else ...[
            const SizedBox(height: 12),
            const Text(
              "Important details",
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: Color(0xFF64748B),
                fontSize: 11,
                letterSpacing: 0.4,
              ),
            ),
            const SizedBox(height: 8),
            _DetailGrid(rows: _importantRows),
            const SizedBox(height: 4),
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Text(
                        _expanded ? "Hide full profile" : "Show full profile",
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          color: Color(0xFF0025CC),
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(width: 4),
                      AnimatedRotation(
                        turns: _expanded ? 0.5 : 0,
                        duration: const Duration(milliseconds: 180),
                        child: const Icon(
                          Icons.expand_more_rounded,
                          size: 20,
                          color: Color(0xFF0025CC),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            AnimatedCrossFade(
              firstChild: const SizedBox(width: double.infinity),
              secondChild: Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      "Full profile",
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF64748B),
                        fontSize: 11,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _DetailGrid(rows: item.profileRows),
                  ],
                ),
              ),
              crossFadeState: _expanded
                  ? CrossFadeState.showSecond
                  : CrossFadeState.showFirst,
              duration: const Duration(milliseconds: 200),
            ),
          ],
        ],
      ),
    );
  }
}

class _DetailGrid extends StatelessWidget {
  final List<MapEntry<String, String>> rows;

  const _DetailGrid({
    required this.rows,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        return Wrap(
          spacing: 12,
          runSpacing: 10,
          children: rows.map((row) {
            final wide = row.key == "Asset tag";
            final width = wide
                ? constraints.maxWidth
                : (constraints.maxWidth - 12) / 2;

            return SizedBox(
              width: width,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    row.key.toUpperCase(),
                    style: const TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF94A3B8),
                      letterSpacing: 0.3,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    row.value,
                    maxLines: wide ? 3 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF0F172A),
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        );
      },
    );
  }
}

class _StatusChip extends StatelessWidget {
  final String label;
  final Color color;

  const _StatusChip({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final List<Widget> children;

  const _InfoCard({
    required this.title,
    required this.subtitle,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: Color(0xFF0F172A),
              fontSize: 16,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: const TextStyle(color: Color(0xFF64748B)),
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }
}

class _RowLabel extends StatelessWidget {
  final String label;
  final String value;

  const _RowLabel(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: const TextStyle(
                color: Color(0xFF64748B),
                fontWeight: FontWeight.w600,
                fontSize: 12,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                color: Color(0xFF0F172A),
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
