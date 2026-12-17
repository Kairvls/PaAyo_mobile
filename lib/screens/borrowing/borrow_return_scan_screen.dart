import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../models/borrowing.dart';
import '../../services/admin_borrow_service.dart';

/// System Admin QR-first bulk return scanner:
/// 1. Camera scans each returned unit's QR first.
/// 2. Immediately after each scan, admin marks Good or Damaged (+ optional note).
/// 3. When tapping Finish Return, any unscanned released units are revealed as Missing.
class BorrowReturnScanScreen extends StatefulWidget {
  final AdminBorrowSlip slip;

  const BorrowReturnScanScreen({super.key, required this.slip});

  @override
  State<BorrowReturnScanScreen> createState() => _BorrowReturnScanScreenState();
}

class _BorrowReturnScanScreenState extends State<BorrowReturnScanScreen> {
  static const _ink = Color(0xFF0F172A);
  static const _muted = Color(0xFF64748B);
  static const _blue = Color(0xFF0025CC);
  static const _border = Color(0xFFE5E7EB);

  final AdminBorrowService _service = AdminBorrowService();
  final MobileScannerController _scanner = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  /// Maps `equipmentId` → `{status: 'good' | 'damaged', remarks}`.
  final Map<int, ({String status, String? remarks})> _scannedResults = {};
  final List<AdminReleasedUnit> _scannedOrder = [];

  bool _handlingScan = false;
  bool _submitting = false;
  bool _torchOn = false;
  String? _bannerMessage;
  bool _bannerIsError = false;
  Timer? _bannerTimer;

  int get _totalReleased => widget.slip.releasedUnits.length;

  @override
  void dispose() {
    _bannerTimer?.cancel();
    _scanner.dispose();
    super.dispose();
  }

  void _clearBanner() {
    _bannerTimer?.cancel();
    _bannerTimer = null;
    if (!mounted || _bannerMessage == null) return;
    setState(() => _bannerMessage = null);
  }

  void _showBanner(String message, {bool isError = false}) {
    _bannerTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _bannerMessage = message;
      _bannerIsError = isError;
    });
    _bannerTimer = Timer(Duration(seconds: isError ? 8 : 4), _clearBanner);
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_handlingScan || _submitting) return;
    final code = capture.barcodes
        .map((b) => b.rawValue?.trim())
        .firstWhere((v) => v != null && v.isNotEmpty, orElse: () => null);
    if (code == null) return;
    await _processReturnCode(code);
  }

  Future<void> _promptManualReturnTag() async {
    if (_handlingScan || _submitting) return;
    _handlingScan = true;
    await _scanner.stop();
    if (!mounted) return;

    final ctrl = TextEditingController();
    final entered = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: const Text(
          "Enter asset tag or QR",
          style: TextStyle(
            fontSize: 16.5,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.characters,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
          decoration: InputDecoration(
            hintText: "e.g. CHR-001",
            filled: true,
            fillColor: const Color(0xFFF8FAFC),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Cancel"),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            style: FilledButton.styleFrom(backgroundColor: _blue),
            child: const Text("Verify"),
          ),
        ],
      ),
    );
    ctrl.dispose();

    if (!mounted) return;
    _handlingScan = false;
    if (entered == null || entered.isEmpty) {
      await _scanner.start();
      return;
    }
    await _processReturnCode(entered);
  }

  Future<void> _showReleasedChecklistSheet() async {
    await _scanner.stop();
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                "Released units (${widget.slip.releasedUnits.length})",
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: _ink,
                ),
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: widget.slip.releasedUnits.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final u = widget.slip.releasedUnits[i];
                    final rec = _scannedResults[u.equipmentId];
                    final label = rec == null
                        ? "Pending scan"
                        : rec.status == "good"
                            ? "Good"
                            : "Damaged";
                    final color = rec == null
                        ? _muted
                        : rec.status == "good"
                            ? const Color(0xFF047857)
                            : const Color(0xFFDC2626);
                    return Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: _border),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  u.name,
                                  style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: _ink,
                                  ),
                                ),
                                if (u.assetTag.isNotEmpty)
                                  Text(
                                    u.assetTag,
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontFamily: "monospace",
                                      color: _muted,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: color.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              label,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                                color: color,
                              ),
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  style: FilledButton.styleFrom(backgroundColor: _blue),
                  child: const Text("Close"),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (mounted && !_submitting) {
      await _scanner.start();
    }
  }

  Future<void> _processReturnCode(String code) async {
    if (_handlingScan || _submitting) return;
    _handlingScan = true;
    await _scanner.stop();

    AdminReleasedUnit? matched;
    final res = await _service.verifyReturnQr(
      slipNo: widget.slip.slipNo,
      qr: code,
    );
    if (!mounted) return;

    if (res.success && res.unit != null) {
      matched = res.unit;
    } else {
      HapticFeedback.heavyImpact();
      _showBanner(
        res.message ?? "QR code does not belong to this borrowed slip.",
        isError: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (mounted) {
        await _scanner.start();
        _handlingScan = false;
      }
      return;
    }

    final unit = matched!;
    HapticFeedback.mediumImpact();

    // QR scan happened first — now mark Good or Damaged right after the scan.
    final choice = await _promptConditionAfterScan(unit);
    if (!mounted) return;

    if (choice != null) {
      setState(() {
        final already = _scannedResults.containsKey(unit.equipmentId);
        _scannedResults[unit.equipmentId] = choice;
        if (!already) {
          _scannedOrder.insert(0, unit);
        }
      });
      _showBanner(
        "${unit.assetTag.isNotEmpty ? unit.assetTag : unit.name} marked ${choice.status.toUpperCase()}",
      );
    }

    if (mounted && !_submitting) {
      await _scanner.start();
      _handlingScan = false;
    }
  }

  String _formatPeso(double amount) =>
      NumberFormat.currency(locale: "en_PH", symbol: "₱").format(amount);

  Future<void> _showReturnReceipt({
    required bool partialReturn,
    required int remainingCount,
    required int goodCount,
    required int damagedCount,
    required int missingCount,
    required int lateDays,
    required double lateFee,
    required double damageFee,
    required double missingFee,
    required double totalFee,
    required String? feeStatus,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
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
                      color: const Color(0xFFECFDF5),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.assignment_turned_in_rounded,
                      color: Color(0xFF047857),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          partialReturn
                              ? "Partial Return Recorded"
                              : "Return Completed",
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: _ink,
                          ),
                        ),
                        Text(
                          "${widget.slip.slipNo} · ${widget.slip.borrowerName}",
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _countPill("Good: $goodCount", const Color(0xFF047857)),
                  _countPill("Damaged: $damagedCount", const Color(0xFFD97706)),
                  if (partialReturn && remainingCount > 0)
                    _countPill("Still out: $remainingCount", _blue)
                  else
                    _countPill("Missing: $missingCount", const Color(0xFFDC2626)),
                ],
              ),
              if (totalFee > 0) ...[
                const SizedBox(height: 14),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFEF2F2),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFFECACA)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Expanded(
                            child: Text(
                              "Assessed Charges",
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: Color(0xFFDC2626),
                              ),
                            ),
                          ),
                          if (feeStatus != null)
                            _countPill(feeStatus, const Color(0xFFDC2626)),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (lateFee > 0)
                        _feeRow(
                          lateDays > 0
                              ? "Overdue late fee ($lateDays day${lateDays == 1 ? '' : 's'})"
                              : "Overdue late fee",
                          _formatPeso(lateFee),
                        ),
                      if (damageFee > 0)
                        _feeRow("Damage assessment fee", _formatPeso(damageFee)),
                      if (missingFee > 0)
                        _feeRow("Missing / loss charge", _formatPeso(missingFee)),
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 6),
                        child: Divider(height: 1, color: Color(0xFFFECACA)),
                      ),
                      _feeRow("Total assessed", _formatPeso(totalFee), bold: true),
                      const SizedBox(height: 4),
                      const Text(
                        "Read-only on mobile · Settle or adjust fees in Admin Web.",
                        style: TextStyle(fontSize: 11, color: _muted),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  style: FilledButton.styleFrom(
                    backgroundColor: _blue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: const Text(
                    "Done",
                    style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _feeRow(String label, String amount, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                color: _ink,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ),
          Text(
            amount,
            style: TextStyle(
              fontSize: bold ? 13.5 : 12.5,
              color: bold ? const Color(0xFFDC2626) : _ink,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Future<({String status, String? remarks})?> _promptConditionAfterScan(
    AdminReleasedUnit unit,
  ) async {
    final remarksCtrl = TextEditingController(
      text: _scannedResults[unit.equipmentId]?.remarks ?? "",
    );
    var choosingDamage = false;

    final result = await showModalBottomSheet<({String status, String? remarks})>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final bottomInset = MediaQuery.of(ctx).viewInsets.bottom;
            return Padding(
              padding: EdgeInsets.fromLTRB(20, 18, 20, bottomInset + 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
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
                  const SizedBox(height: 16),
                  const Text(
                    "MARK RETURN CONDITION",
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.7,
                      color: _blue,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    unit.name,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: _ink,
                    ),
                  ),
                  if (unit.assetTag.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      unit.assetTag,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _muted,
                      ),
                    ),
                  ],
                  const SizedBox(height: 18),
                  if (!choosingDamage) ...[
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () => Navigator.pop(
                              ctx,
                              (status: "good", remarks: null),
                            ),
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFF047857),
                              foregroundColor: Colors.white,
                              minimumSize: const Size.fromHeight(50),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(Icons.check_circle_outline_rounded),
                            label: const Text(
                              "Good",
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () =>
                                setSheetState(() => choosingDamage = true),
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFFDC2626),
                              foregroundColor: Colors.white,
                              minimumSize: const Size.fromHeight(50),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            icon: const Icon(Icons.report_problem_outlined),
                            label: const Text(
                              "Damaged",
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ] else ...[
                    TextField(
                      controller: remarksCtrl,
                      maxLines: 2,
                      autofocus: true,
                      decoration: InputDecoration(
                        hintText: "Describe the damage (optional)",
                        filled: true,
                        fillColor: const Color(0xFFF8FAFC),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: const BorderSide(color: _border),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () =>
                                setSheetState(() => choosingDamage = false),
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size.fromHeight(46),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            child: const Text("Back"),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton(
                            onPressed: () => Navigator.pop(
                              ctx,
                              (
                                status: "damaged",
                                remarks: remarksCtrl.text.trim().isEmpty
                                    ? null
                                    : remarksCtrl.text.trim(),
                              ),
                            ),
                            style: FilledButton.styleFrom(
                              backgroundColor: const Color(0xFFDC2626),
                              foregroundColor: Colors.white,
                              minimumSize: const Size.fromHeight(46),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            child: const Text(
                              "Confirm Damaged",
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  Center(
                    child: TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text(
                        "Cancel scan",
                        style: TextStyle(color: _muted),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );

    remarksCtrl.dispose();
    return result;
  }

  /// Finishes scanning and reveals every unscanned released item as Missing.
  Future<void> _finishReturnAndReviewMissing() async {
    if (_submitting) return;
    await _scanner.stop();

    final summary = buildFinalReturnSummary(
      releasedUnits: widget.slip.releasedUnits,
      scannedResults: _scannedResults,
    );

    final goodCount =
        summary.where((u) => u.returnStatus == "good").length;
    final damagedCount =
        summary.where((u) => u.returnStatus == "damaged").length;
    final missingUnits =
        summary.where((u) => u.returnStatus == "missing").toList();
    final scannedCount = goodCount + damagedCount;
    final canPartial = scannedCount > 0 && missingUnits.isNotEmpty;

    if (!mounted) return;
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        return SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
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
                const SizedBox(height: 14),
                const Text(
                  "Return summary",
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    _countPill("Good: $goodCount", const Color(0xFF047857)),
                    _countPill("Damaged: $damagedCount", const Color(0xFFD97706)),
                    _countPill(
                      "Unscanned: ${missingUnits.length}",
                      const Color(0xFFDC2626),
                    ),
                  ],
                ),
                if (missingUnits.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEF2F2),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: const Color(0xFFFECACA)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          canPartial
                              ? "Unscanned units (${missingUnits.length}) — keep out or mark MISSING:"
                              : "Unscanned items will be marked MISSING:",
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFFB91C1C),
                          ),
                        ),
                        const SizedBox(height: 8),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 160),
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: missingUnits.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 6),
                            itemBuilder: (_, i) {
                              final m = missingUnits[i];
                              return Row(
                                children: [
                                  const Icon(
                                    Icons.error_outline_rounded,
                                    size: 16,
                                    color: Color(0xFFDC2626),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      m.assetTag.isNotEmpty
                                          ? "${m.name} (${m.assetTag})"
                                          : "${m.name} (#${m.equipmentId})",
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w700,
                                        color: Color(0xFF991B1B),
                                      ),
                                    ),
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                if (canPartial) ...[
                  SizedBox(
                    width: double.infinity,
                    height: 48,
                    child: FilledButton(
                      onPressed: () => Navigator.pop(ctx, "partial"),
                      style: FilledButton.styleFrom(
                        backgroundColor: _blue,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        "Return $scannedCount scanned only (keep ${missingUnits.length} out)",
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(ctx, "final"),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFDC2626),
                        side: const BorderSide(color: Color(0xFFFCA5A5)),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        "Finalize slip & mark ${missingUnits.length} missing",
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Center(
                    child: TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text(
                        "Keep scanning",
                        style: TextStyle(color: _muted, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ),
                ] else
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.pop(ctx),
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size.fromHeight(46),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            "Keep scanning",
                            style: TextStyle(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton(
                          onPressed: () => Navigator.pop(ctx, "final"),
                          style: FilledButton.styleFrom(
                            backgroundColor: _blue,
                            foregroundColor: Colors.white,
                            minimumSize: const Size.fromHeight(46),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          child: const Text(
                            "Submit return",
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
    if (action == null) {
      await _scanner.start();
      return;
    }

    final isPartialReturn = action == "partial";
    final itemsToSubmit = isPartialReturn
        ? buildPartialReturnSummary(
            releasedUnits: widget.slip.releasedUnits,
            scannedResults: _scannedResults,
          )
        : summary;

    setState(() => _submitting = true);
    final res = await _service.completeBulkReturn(
      slipNo: widget.slip.slipNo,
      items: itemsToSubmit,
      partialReturn: isPartialReturn,
    );
    if (!mounted) return;
    setState(() => _submitting = false);

    if (!res.success) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(behavior: SnackBarBehavior.floating, content: Text(res.message)),
      );
      await _scanner.start();
      return;
    }

    await _showReturnReceipt(
      partialReturn: res.partialReturn,
      remainingCount: res.remainingCount,
      goodCount: res.goodCount,
      damagedCount: res.damagedCount,
      missingCount: res.missingCount,
      lateDays: res.lateDays,
      lateFee: res.lateFee,
      damageFee: res.damageFee,
      missingFee: res.missingFee,
      totalFee: res.totalFee,
      feeStatus: res.feeStatus,
    );
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Widget _countPill(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w800,
          fontSize: 12,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: _ink,
        elevation: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Return · ${widget.slip.slipNo}",
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            ),
            Text(
              widget.slip.borrowerName,
              style: const TextStyle(fontSize: 12, color: _muted),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: "View released tags",
            onPressed: _showReleasedChecklistSheet,
            icon: const Icon(Icons.checklist_rounded),
          ),
          IconButton(
            tooltip: "Enter asset tag / QR",
            onPressed: _promptManualReturnTag,
            icon: const Icon(Icons.keyboard_alt_outlined),
          ),
          IconButton(
            tooltip: _torchOn ? "Turn off flash" : "Turn on flash",
            onPressed: () async {
              await _scanner.toggleTorch();
              if (mounted) setState(() => _torchOn = !_torchOn);
            },
            icon: Icon(
              _torchOn ? Icons.flash_on_rounded : Icons.flash_off_rounded,
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          // ── QR Scanner First ──
          SizedBox(
            height: 240,
            child: Stack(
              fit: StackFit.expand,
              children: [
                MobileScanner(controller: _scanner, onDetect: _onDetect),
                Center(
                  child: Container(
                    width: 170,
                    height: 170,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: const Color(0xFFFFF200),
                        width: 2.5,
                      ),
                    ),
                  ),
                ),
                Positioned(
                  top: 12,
                  left: 16,
                  right: 16,
                  child: Center(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        "${_scannedResults.length} / $_totalReleased scanned · scan QR first",
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 12.5,
                        ),
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 10,
                  left: 14,
                  right: 14,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: _bannerMessage == null
                        ? const SizedBox.shrink()
                        : GestureDetector(
                            key: ValueKey('$_bannerIsError-$_bannerMessage'),
                            onTap: _clearBanner,
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: _bannerIsError
                                    ? const Color(0xFFDC2626)
                                    : const Color(0xFF047857),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Text(
                                _bannerMessage!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                  ),
                ),
              ],
            ),
          ),

          // ── Scanned Items List ──
          Expanded(
            child: _scannedOrder.isEmpty
                ? const Center(
                    child: Padding(
                      padding: EdgeInsets.all(24),
                      child: Text(
                        "Scan each returned item's QR code.\nYou'll mark Good or Damaged after each scan.\nUnscanned items will be revealed as Missing when you finish.",
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: _muted,
                          fontSize: 13.5,
                          height: 1.45,
                        ),
                      ),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
                    itemCount: _scannedOrder.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, i) {
                      final u = _scannedOrder[i];
                      final rec = _scannedResults[u.equipmentId];
                      final isGood = rec?.status == "good";
                      final badgeColor = isGood
                          ? const Color(0xFF047857)
                          : const Color(0xFFDC2626);

                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () async {
                          await _scanner.stop();
                          final updated = await _promptConditionAfterScan(u);
                          if (mounted && updated != null) {
                            setState(() => _scannedResults[u.equipmentId] = updated);
                          }
                          if (mounted && !_submitting) {
                            await _scanner.start();
                          }
                        },
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: _border),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      u.name,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 14,
                                        color: _ink,
                                      ),
                                    ),
                                    if (u.assetTag.isNotEmpty)
                                      Text(
                                        u.assetTag,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: _muted,
                                        ),
                                      ),
                                    if ((rec?.remarks ?? "").isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 3),
                                        child: Text(
                                          "Note: ${rec!.remarks}",
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: Color(0xFFB91C1C),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: badgeColor.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  isGood ? "Good" : "Damaged",
                                  style: TextStyle(
                                    color: badgeColor,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),

          // ── Finish Return Button ──
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              child: SizedBox(
                width: double.infinity,
                height: 50,
                child: FilledButton.icon(
                  onPressed: _submitting ? null : _finishReturnAndReviewMissing,
                  style: FilledButton.styleFrom(
                    backgroundColor: _blue,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                  icon: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.fact_check_outlined, size: 18),
                  label: Text(
                    _submitting
                        ? "Submitting…"
                        : "Finish return (${_scannedResults.length}/$_totalReleased)",
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 14.5,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
