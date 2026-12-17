import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:intl/intl.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../models/borrowing.dart';
import '../../services/admin_borrow_service.dart';

/// System Admin continuous QR-scan screen for releasing individual equipment
/// units into a borrow request. Partial release (fewer than requested) is allowed.
class BorrowReleaseScanScreen extends StatefulWidget {
  final AdminBorrowSlip slip;

  const BorrowReleaseScanScreen({super.key, required this.slip});

  @override
  State<BorrowReleaseScanScreen> createState() =>
      _BorrowReleaseScanScreenState();
}

class _BorrowReleaseScanScreenState extends State<BorrowReleaseScanScreen> {
  static const _ink = Color(0xFF0F172A);
  static const _muted = Color(0xFF64748B);
  static const _blue = Color(0xFF0025CC);
  static const _blueSoft = Color(0xFFF3F6FF);
  static const _border = Color(0xFFE5E7EB);

  final AdminBorrowService _service = AdminBorrowService();
  final MobileScannerController _scanner = MobileScannerController(
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  late final List<AdminBorrowLine> _lines;
  final Set<int> _scannedEquipmentIds = {};
  bool _handlingScan = false;
  bool _submitting = false;
  bool _torchOn = false;
  String? _bannerMessage;
  bool _bannerIsError = false;
  Timer? _bannerTimer;
  DateTime? _lastFilledWarningAt;

  @override
  void initState() {
    super.initState();
    _lines = widget.slip.lines
        .map(
          (l) => AdminBorrowLine(
            lineId: l.lineId,
            equipmentName: l.equipmentName,
            roomId: l.roomId,
            roomName: l.roomName,
            requestedQty: l.requestedQty,
            availableUnits: l.availableUnits,
            scannedUnits: List<AdminReleasedUnit>.from(l.scannedUnits),
          ),
        )
        .toList();
    for (final l in _lines) {
      for (final u in l.scannedUnits) {
        _scannedEquipmentIds.add(u.equipmentId);
      }
    }
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    _scanner.dispose();
    super.dispose();
  }

  int get _totalRequested =>
      _lines.fold<int>(0, (sum, l) => sum + l.requestedQty);

  int get _totalScanned => _scannedEquipmentIds.length;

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
    await _processScannedCode(code);
  }

  Future<void> _promptManualTagEntry() async {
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
            child: const Text("Verify & add"),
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
    await _processScannedCode(entered);
  }

  Future<void> _processScannedCode(String code) async {
    if (_handlingScan || _submitting) return;

    if (_totalScanned >= _totalRequested && _totalRequested > 0) {
      final now = DateTime.now();
      if (_lastFilledWarningAt == null ||
          now.difference(_lastFilledWarningAt!) >= const Duration(seconds: 3)) {
        _lastFilledWarningAt = now;
        _showBanner(
          "Requested quantity ($_totalRequested) is already filled.",
          isError: true,
        );
      }
      await _scanner.start();
      return;
    }

    _handlingScan = true;
    await _scanner.stop();

    final res = await _service.verifyReleaseQr(
      slipNo: widget.slip.slipNo,
      qr: code,
    );

    if (!mounted) return;

    if (!res.success || res.unit == null) {
      HapticFeedback.heavyImpact();
      _showBanner(
        res.message ?? "QR code does not match this borrow request.",
        isError: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 900));
      if (mounted) {
        await _scanner.start();
        _handlingScan = false;
      }
      return;
    }

    final unit = res.unit!;
    if (_scannedEquipmentIds.contains(unit.equipmentId)) {
      HapticFeedback.lightImpact();
      _showBanner(
        "${unit.assetTag.isNotEmpty ? unit.assetTag : unit.name} was already scanned.",
        isError: true,
      );
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (mounted) {
        await _scanner.start();
        _handlingScan = false;
      }
      return;
    }

    // Match to the specific line returned by server, or fallback by name/room.
    AdminBorrowLine? targetLine;
    if (res.lineId != null) {
      for (final l in _lines) {
        if (l.lineId == res.lineId && !l.isFilled) {
          targetLine = l;
          break;
        }
      }
    }
    targetLine ??= _lines.cast<AdminBorrowLine?>().firstWhere(
          (l) =>
              l != null &&
              !l.isFilled &&
              l.equipmentName.toLowerCase() == unit.name.toLowerCase(),
          orElse: () => _lines.cast<AdminBorrowLine?>().firstWhere(
                (l) => l != null && !l.isFilled,
                orElse: () => null,
              ),
        );

    if (targetLine == null) {
      _showBanner("All requested quantities are already filled.", isError: true);
      await Future<void>.delayed(const Duration(milliseconds: 800));
      if (mounted) {
        await _scanner.start();
        _handlingScan = false;
      }
      return;
    }

    HapticFeedback.mediumImpact();
    setState(() {
      targetLine!.scannedUnits.add(unit);
      _scannedEquipmentIds.add(unit.equipmentId);
    });
    _showBanner(
      "Added ${unit.assetTag.isNotEmpty ? unit.assetTag : '#${unit.equipmentId}'} · ${unit.name} (${targetLine.scannedUnits.length}/${targetLine.requestedQty})",
    );

    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (mounted) {
      await _scanner.start();
      _handlingScan = false;
    }
  }

  Future<void> _showUnitDetails(AdminReleasedUnit u) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          u.name,
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 16.5,
            color: _ink,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _unitKv("Asset Tag", u.assetTag.isNotEmpty ? u.assetTag : "—"),
            _unitKv("Serial No.", u.serial.isNotEmpty ? u.serial : "—"),
            _unitKv("QR Code", u.qrId.isNotEmpty ? u.qrId : "—"),
            _unitKv("Room", u.room.isNotEmpty ? u.room : "—"),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            style: FilledButton.styleFrom(backgroundColor: _blue),
            child: const Text("Close"),
          ),
        ],
      ),
    );
  }

  Widget _unitKv(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: const TextStyle(
                color: _muted,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(
                color: _ink,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showReleaseAcknowledgment({
    required int releasedCount,
    required int requestedCount,
    required String releasedAt,
    required String releasedBy,
    required List<AdminReleasedUnit> units,
  }) async {
    final isPartial = releasedCount < requestedCount;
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
                      Icons.verified_rounded,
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
                          isPartial
                              ? "Partial Release Recorded"
                              : "Equipment Release Recorded",
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                            color: _ink,
                          ),
                        ),
                        Text(
                          widget.slip.slipNo,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: _blue,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              const Divider(height: 1, color: _border),
              const SizedBox(height: 10),
              _unitKv("Borrower", widget.slip.borrowerName),
              _unitKv("Released by", releasedBy),
              _unitKv("Released at", releasedAt),
              _unitKv(
                "Quantity",
                "$releasedCount of $requestedCount unit${requestedCount == 1 ? '' : 's'}",
              ),
              if (units.isNotEmpty) ...[
                const SizedBox(height: 10),
                const Text(
                  "RELEASED ASSET TAGS",
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    color: _muted,
                  ),
                ),
                const SizedBox(height: 8),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 160),
                  child: SingleChildScrollView(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final u in units)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF8FAFC),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: _border),
                            ),
                            child: Text(
                              u.assetTag.isNotEmpty
                                  ? "${u.assetTag} · ${u.name}"
                                  : "${u.name} (#${u.equipmentId})",
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: _ink,
                              ),
                            ),
                          ),
                      ],
                    ),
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

  void _removeScannedUnit(AdminBorrowLine line, AdminReleasedUnit unit) {
    setState(() {
      line.scannedUnits.removeWhere((u) => u.equipmentId == unit.equipmentId);
      _scannedEquipmentIds.remove(unit.equipmentId);
      _lastFilledWarningAt = null;
    });
    _showBanner(
      "Removed ${unit.assetTag.isNotEmpty ? unit.assetTag : '#${unit.equipmentId}'}",
    );
  }

  Future<void> _confirmCompleteRelease() async {
    if (_submitting || _totalScanned == 0) return;
    final isPartial = _totalScanned < _totalRequested;

    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        title: Text(
          isPartial ? "Complete partial release?" : "Complete release?",
          style: const TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 17,
            color: _ink,
          ),
        ),
        content: Text(
          isPartial
              ? "Release $_totalScanned of $_totalRequested requested items for ${widget.slip.slipNo}? The remaining ${_totalRequested - _totalScanned} item(s) will not be released."
              : "Release all $_totalScanned scanned item(s) for ${widget.slip.slipNo}?",
          style: const TextStyle(fontSize: 13.5, color: _muted, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text("Keep scanning"),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FilledButton.styleFrom(backgroundColor: _blue),
            child: Text(isPartial ? "Release $_totalScanned" : "Confirm release"),
          ),
        ],
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _submitting = true);
    await _scanner.stop();
    final res = await _service.completeRelease(
      slipNo: widget.slip.slipNo,
      equipmentIds: _scannedEquipmentIds.toList(),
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

    final fallbackAdminName =
        await const FlutterSecureStorage().read(key: "name");
    final releasedAt = (res.releasedAt != null && res.releasedAt!.isNotEmpty)
        ? res.releasedAt!
        : DateFormat("MMM d, yyyy h:mm a").format(DateTime.now());
    final releasedBy =
        (res.releasedByName != null && res.releasedByName!.isNotEmpty)
            ? res.releasedByName!
            : (fallbackAdminName?.trim().isNotEmpty == true
                ? fallbackAdminName!.trim()
                : "System Administrator");
    final ackUnits = res.releasedUnits.isNotEmpty
        ? res.releasedUnits
        : [for (final l in _lines) ...l.scannedUnits];

    if (!mounted) return;
    await _showReleaseAcknowledgment(
      releasedCount: res.releasedCount,
      requestedCount:
          res.requestedCount > 0 ? res.requestedCount : _totalRequested,
      releasedAt: releasedAt,
      releasedBy: releasedBy,
      units: ackUnits,
    );
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final isPartial = _totalScanned > 0 && _totalScanned < _totalRequested;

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
              "Release · ${widget.slip.slipNo}",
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
            tooltip: "Enter asset tag / QR",
            onPressed: _promptManualTagEntry,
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
          // ── Continuous Camera Scanner ──
          SizedBox(
            height: 230,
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
                        "$_totalScanned / $_totalRequested scanned",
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

          // ── Requested Lines & Scanned IDs ──
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              itemCount: _lines.length,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (context, i) {
                final line = _lines[i];
                final filled = line.isFilled;
                return Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: filled ? const Color(0xFFA7F3D0) : _border,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  line.equipmentName,
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w800,
                                    color: _ink,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  [
                                    if (line.roomName.isNotEmpty) line.roomName,
                                    if (line.availableUnits > 0)
                                      "${line.availableUnits} available in room",
                                  ].join(" · "),
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: _muted,
                                    fontWeight: FontWeight.w500,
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
                              color: filled
                                  ? const Color(0xFFECFDF5)
                                  : _blueSoft,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              "${line.scannedUnits.length} / ${line.requestedQty}",
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: filled
                                    ? const Color(0xFF047857)
                                    : _blue,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (line.scannedUnits.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            for (final u in line.scannedUnits)
                              InputChip(
                                label: Text(
                                  u.assetTag.isNotEmpty
                                      ? u.assetTag
                                      : "ID #${u.equipmentId}",
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: _ink,
                                  ),
                                ),
                                backgroundColor: const Color(0xFFF8FAFC),
                                side: const BorderSide(color: _border),
                                onPressed: () => _showUnitDetails(u),
                                onDeleted: _submitting
                                    ? null
                                    : () => _removeScannedUnit(line, u),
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

          // ── Bottom Complete Release Bar ──
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
              child: SizedBox(
                width: double.infinity,
                height: 50,
                child: FilledButton.icon(
                  onPressed:
                      _submitting || _totalScanned == 0
                          ? null
                          : _confirmCompleteRelease,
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
                      : const Icon(Icons.check_circle_outline_rounded, size: 18),
                  label: Text(
                    _submitting
                        ? "Releasing…"
                        : isPartial
                            ? "Release $_totalScanned of $_totalRequested (Partial)"
                            : "Complete release ($_totalScanned)",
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
