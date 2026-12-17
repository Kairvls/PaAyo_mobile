import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/borrowing.dart';
import '../../services/admin_borrow_service.dart';
import '../../utils/date_formatters.dart';
import 'borrow_release_scan_screen.dart';
import 'borrow_return_scan_screen.dart';

/// System Administrator (`role_id == 1`) queue for QR releasing and bulk returning.
class AdminBorrowQueueScreen extends StatefulWidget {
  const AdminBorrowQueueScreen({super.key});

  @override
  State<AdminBorrowQueueScreen> createState() => _AdminBorrowQueueScreenState();
}

enum _QueueSort { soonest, newest }

class _AdminBorrowQueueScreenState extends State<AdminBorrowQueueScreen>
    with SingleTickerProviderStateMixin {
  static const _ink = Color(0xFF0F172A);
  static const _muted = Color(0xFF64748B);
  static const _blue = Color(0xFF0025CC);
  static const _border = Color(0xFFE5E7EB);

  final AdminBorrowService _service = AdminBorrowService();
  final TextEditingController _searchCtrl = TextEditingController();
  late final TabController _tabs = TabController(length: 2, vsync: this);

  bool _loading = true;
  String? _error;
  _QueueSort _sort = _QueueSort.soonest;
  List<AdminBorrowSlip> _toRelease = const [];
  List<AdminBorrowSlip> _toReturn = const [];

  @override
  void initState() {
    super.initState();
    _tabs.addListener(() {
      if (mounted) setState(() {});
    });
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _tabs.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final res = await _service.getQueue();
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res.success) {
        _toRelease = res.toRelease;
        _toReturn = res.toReturn;
      } else {
        _error = res.message;
      }
    });
  }

  List<AdminBorrowSlip> _filteredAndSorted(
    List<AdminBorrowSlip> source, {
    required bool isReturnTab,
  }) {
    final q = _searchCtrl.text.trim().toLowerCase();
    final list = source.where((s) {
      if (q.isEmpty) return true;
      if (s.slipNo.toLowerCase().contains(q)) return true;
      if (s.borrowerName.toLowerCase().contains(q)) return true;
      if (s.borrowerEmployeeId.toLowerCase().contains(q)) return true;
      return s.lines.any((l) => l.equipmentName.toLowerCase().contains(q));
    }).toList();

    DateTime? parseIso(String? iso) =>
        iso == null || iso.isEmpty ? null : DateTime.tryParse(iso);

    list.sort((a, b) {
      if (_sort == _QueueSort.newest) {
        // Stack (LIFO): newest slip number / latest claim first.
        final bySlip = b.slipNo.compareTo(a.slipNo);
        if (bySlip != 0) return bySlip;
        final da = parseIso(a.borrowFromIso) ?? DateTime(1970);
        final db = parseIso(b.borrowFromIso) ?? DateTime(1970);
        return db.compareTo(da);
      }

      // Queue (FIFO / urgency-first):
      if (isReturnTab) {
        final oa = a.status == "Overdue" ? 0 : 1;
        final ob = b.status == "Overdue" ? 0 : 1;
        if (oa != ob) return oa.compareTo(ob);
        final da = parseIso(a.expectedReturnIso) ?? DateTime(2100);
        final db = parseIso(b.expectedReturnIso) ?? DateTime(2100);
        final cmp = da.compareTo(db);
        return cmp != 0 ? cmp : a.slipNo.compareTo(b.slipNo);
      } else {
        final da = parseIso(a.borrowFromIso) ?? DateTime(2100);
        final db = parseIso(b.borrowFromIso) ?? DateTime(2100);
        final cmp = da.compareTo(db);
        return cmp != 0 ? cmp : a.slipNo.compareTo(b.slipNo);
      }
    });

    return list;
  }

  Future<void> _openRelease(AdminBorrowSlip slip) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => BorrowReleaseScanScreen(slip: slip)),
    );
    if (changed == true && mounted) {
      await _load();
    }
  }

  Future<void> _openReturn(AdminBorrowSlip slip) async {
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => BorrowReturnScanScreen(slip: slip)),
    );
    if (changed == true && mounted) {
      await _load();
    }
  }

  String _formatPeso(double amount) =>
      NumberFormat.currency(locale: "en_PH", symbol: "₱").format(amount);

  (String label, Color color) _compactStatus(AdminBorrowSlip s) {
    switch (s.status) {
      case "Ready for Pickup":
        return ("Ready for pickup", _blue);
      case "Overdue":
        return ("Overdue", const Color(0xFFDC2626));
      case "Borrowed":
        return ("Borrowed", const Color(0xFF0F766E));
      default:
        return (s.statusLabel, _muted);
    }
  }

  String get _activeOrderCaption {
    if (_sort == _QueueSort.newest) {
      return "Order: Newest slips first";
    }
    return _tabs.index == 1
        ? "Order: Overdue & due soonest"
        : "Order: Earliest claim first";
  }

  Widget _sortSegment(String label, _QueueSort value) {
    final active = _sort == value;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (_sort != value) setState(() => _sort = value);
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: active ? _blue : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w800,
            color: active ? Colors.white : _muted,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final releaseList = _filteredAndSorted(_toRelease, isReturnTab: false);
    final returnList = _filteredAndSorted(_toReturn, isReturnTab: true);

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        foregroundColor: _ink,
        elevation: 0,
        title: const Text(
          "Borrowing Release & Return",
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
        ),
        bottom: TabBar(
          controller: _tabs,
          labelColor: _blue,
          unselectedLabelColor: _muted,
          indicatorColor: _blue,
          labelStyle:
              const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
          tabs: [
            Tab(text: "To Release (${_toRelease.length})"),
            Tab(text: "To Return (${_toReturn.length})"),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: _blue))
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _error!,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: _muted, fontSize: 14),
                        ),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _load,
                          style: FilledButton.styleFrom(backgroundColor: _blue),
                          child: const Text("Retry"),
                        ),
                      ],
                    ),
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                      child: TextField(
                        controller: _searchCtrl,
                        onChanged: (_) => setState(() {}),
                        style: const TextStyle(
                          fontSize: 13.5,
                          color: _ink,
                          fontWeight: FontWeight.w500,
                        ),
                        decoration: InputDecoration(
                          hintText: "Search slip, borrower, item…",
                          hintStyle: const TextStyle(
                            color: Color(0xFF94A3B8),
                            fontSize: 13,
                          ),
                          prefixIcon: const Icon(
                            Icons.search_rounded,
                            size: 18,
                            color: _muted,
                          ),
                          suffixIcon: _searchCtrl.text.isNotEmpty
                              ? IconButton(
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 16,
                                    color: _muted,
                                  ),
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    setState(() {});
                                  },
                                )
                              : null,
                          isDense: true,
                          filled: true,
                          fillColor: const Color(0xFFF8FAFC),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(color: _border),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                            borderSide: const BorderSide(
                              color: _blue,
                              width: 1.3,
                            ),
                          ),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              _activeOrderCaption,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: _muted,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.all(3),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(11),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _sortSegment("Soonest", _QueueSort.soonest),
                                _sortSegment("Newest", _QueueSort.newest),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: TabBarView(
                        controller: _tabs,
                        children: [
                          _buildList(
                            slips: releaseList,
                            emptyText: _searchCtrl.text.trim().isNotEmpty
                                ? "No matching slips to release."
                                : "No approved requests waiting for release.",
                            actionLabel: "Scan QR to release",
                            actionIcon: Icons.qr_code_scanner_rounded,
                            onTap: _openRelease,
                          ),
                          _buildList(
                            slips: returnList,
                            emptyText: _searchCtrl.text.trim().isNotEmpty
                                ? "No matching slips to return."
                                : "No borrowed equipment waiting for return.",
                            actionLabel: "Scan QR to return",
                            actionIcon: Icons.assignment_return_outlined,
                            onTap: _openReturn,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _buildList({
    required List<AdminBorrowSlip> slips,
    required String emptyText,
    required String actionLabel,
    required IconData actionIcon,
    required ValueChanged<AdminBorrowSlip> onTap,
  }) {
    if (slips.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: [
            const SizedBox(height: 120),
            Center(
              child: Text(
                emptyText,
                style: const TextStyle(color: _muted, fontSize: 14),
              ),
            ),
          ],
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        itemCount: slips.length,
        separatorBuilder: (_, _) => const SizedBox(height: 12),
        itemBuilder: (context, i) {
          final s = slips[i];
          final (badgeLabel, badgeColor) = _compactStatus(s);
          return Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: s.status == "Overdue"
                    ? const Color(0xFFFECACA)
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
                        s.slipNo,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: _ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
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
                        badgeLabel,
                        style: TextStyle(
                          color: badgeColor,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  s.borrowerEmployeeId.isNotEmpty
                      ? "${s.borrowerName} · ${s.borrowerEmployeeId}"
                      : s.borrowerName,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    color: _ink,
                  ),
                ),
                if (s.borrowFrom != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    "Claim: ${AppDateFormat.formatRaw(s.borrowFrom, includeTimeIfPresent: true)}",
                    style: const TextStyle(fontSize: 12.5, color: _muted),
                  ),
                ],
                if (s.expectedReturn != null)
                  Text(
                    "Return: ${AppDateFormat.formatRaw(s.expectedReturn, includeTimeIfPresent: true)}",
                    style: const TextStyle(fontSize: 12.5, color: _muted),
                  ),
                if ((s.releasedAt ?? "").isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    [
                      "Released: ${s.releasedAt!}",
                      if ((s.releasedByName ?? "").isNotEmpty)
                        "by ${s.releasedByName!}",
                    ].join(" · "),
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFF0F766E),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (s.status == "Overdue" &&
                    (s.daysOverdue > 0 || s.estimatedLateFee > 0)) ...[
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFEF2F2),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFFECACA)),
                    ),
                    child: Text(
                      [
                        if (s.daysOverdue > 0)
                          "${s.daysOverdue} day${s.daysOverdue == 1 ? '' : 's'} overdue",
                        if (s.estimatedLateFee > 0)
                          "Est. late fee ${_formatPeso(s.estimatedLateFee)} (read-only)",
                      ].join(" · "),
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFFDC2626),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 10),
                for (final l in s.lines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      "• ${l.equipmentName} ×${l.requestedQty}"
                      "${l.roomName.isNotEmpty ? ' (${l.roomName})' : ''}"
                      "${l.availableUnits > 0 ? ' · ${l.availableUnits} avail' : ''}",
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: _ink,
                      ),
                    ),
                  ),
                if (s.releasedUnits.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final u in s.releasedUnits.take(6))
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: _border),
                          ),
                          child: Text(
                            u.assetTag.isNotEmpty
                                ? u.assetTag
                                : "#${u.equipmentId}",
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              fontFamily: "monospace",
                              color: _ink,
                            ),
                          ),
                        ),
                      if (s.releasedUnits.length > 6)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF1F5F9),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            "+${s.releasedUnits.length - 6} more",
                            style: const TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: _muted,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: FilledButton.icon(
                    onPressed: () => onTap(s),
                    style: FilledButton.styleFrom(
                      backgroundColor: _blue,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: Icon(actionIcon, size: 18),
                    label: Text(
                      actionLabel,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
