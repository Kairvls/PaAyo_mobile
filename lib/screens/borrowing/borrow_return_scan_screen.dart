import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

    _handlingScan = true;
    await _scanner.stop();

    // First try fast local match against releasedUnits; also verify via API.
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

    if (!mounted) return;
    final confirm = await showModalBottomSheet<bool>(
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
                      "Missing: ${missingUnits.length}",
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
                        const Text(
                          "Unscanned items will be marked MISSING:",
                          style: TextStyle(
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
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.pop(ctx, false),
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
                        onPressed: () => Navigator.pop(ctx, true),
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
    if (confirm != true) {
      await _scanner.start();
      return;
    }

    setState(() => _submitting = true);
    final res = await _service.completeBulkReturn(
      slipNo: widget.slip.slipNo,
      items: summary,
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

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(behavior: SnackBarBehavior.floating, content: Text(res.message)),
    );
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
