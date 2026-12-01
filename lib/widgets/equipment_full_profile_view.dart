import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/equipment_full_profile.dart';
import '../utils/equipment_status.dart';
import '../utils/equipment_status.dart';

const _ink = Color(0xFF111827);
const _muted = Color(0xFF9CA3AF);
const _label = Color(0xFF6B7280);
const _blue = Color(0xFF0025CC);
const _border = Color(0xFFE5E7EB);
const _divider = Color(0xFFF1F2F4);

final _dateFmt = DateFormat("MMM d, yyyy");
final _dateTimeFmt = DateFormat("MMM d, yyyy · h:mm a");
final _pesoFmt = NumberFormat.currency(locale: "en_PH", symbol: "₱");

String? _date(DateTime? d) => d == null ? null : _dateFmt.format(d);

/// Asset information, procurement and location blocks (web "Overview" tab).
class EquipmentOverviewSections extends StatelessWidget {
  final EquipmentFullProfile profile;

  const EquipmentOverviewSections({super.key, required this.profile});

  @override
  Widget build(BuildContext context) {
    final p = profile;
    final life = p.usefulLifeYears;
    final assetTag = normalizeEquipmentAssetTag(p.assetTag);
    final rfcDisplay = [
      if (p.rfcNumber != null && p.rfcNumber!.isNotEmpty) p.rfcNumber!,
      if (p.rfcDate != null) _date(p.rfcDate)!,
    ].join(" · ");

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (assetTag.isNotEmpty) ...[
          _CopyableAssetTagCard(assetTag: assetTag),
          const SizedBox(height: 16),
        ],
        _Section(
          title: "Asset information",
          maxVisible: 8,
          rows: [
            ("Brand", p.brand),
            ("Model", p.model),
            ("Serial", p.serialNumber),
            ("Asset tag", assetTag.isEmpty ? null : assetTag),
            ("Classification", p.category),
            ("Qty / Mode", "${p.quantity} · ${p.trackingMode ?? "Individual"}"),
            ("Condition", p.conditionStatus),
            (
              "Status",
              p.inventoryStatus == null
                  ? null
                  : EquipmentInventoryStatuses.label(p.inventoryStatus),
            ),
            ("Purchased", _date(p.boughtOn)),
            (
              "Purchase cost",
              p.purchaseCost == null ? null : _pesoFmt.format(p.purchaseCost),
            ),
            (
              "Useful life",
              life == null ? null : "$life ${life == 1 ? "year" : "years"}",
            ),
            ("Warranty", _date(p.warrantyExpiration)),
            ("Stocked / received", _date(p.stockedOn)),
            ("Stocked by", p.stockedByName),
            ("Stock lot", p.stockLotCode),
            if (p.repairCostTotal != null)
              ("Repair cost (total)", _pesoFmt.format(p.repairCostTotal)),
          ],
        ),
        const SizedBox(height: 18),
        _Section(
          title: "Procurement",
          rows: [
            if (p.acquiredVia != null) ("Acquired via", p.acquiredVia),
            ("Supplier", p.supplierName),
            ("Supplier type", p.supplierStoreType),
            if (p.paymentMethod != null) ("Payment method", p.paymentMethod),
            if (rfcDisplay.isNotEmpty) ("RFC", rfcDisplay),
            ("Receiving report", p.receivingReportNumber),
            ("Delivered", _date(p.receivingReportDate)),
            ("Received by", p.receivedBy),
            ("ATP / RIS", p.atpRis),
            if (p.replacementLink != null)
              ("Replacement link", p.replacementLink),
          ],
        ),
        const SizedBox(height: 18),
        _Section(
          title: "Location",
          rows: [
            ("Room", p.roomName),
            if (p.departmentName != null) ("Department", p.departmentName),
            if (p.accountablePersonName != null)
              ("Accountable person", p.accountablePersonName),
            ("Deployed", _date(p.deployedAt) ?? "Not yet deployed"),
            ("Zone", p.placementZone ?? p.location),
            ("QR code", p.qrCode),
            ("QR issued", _date(p.qrIssuedAt)),
          ],
        ),
      ],
    );
  }
}

/// Key lifecycle dates plus the full event timeline (web "Lifecycle" and
/// "Activity" tabs).
class EquipmentLifecycleSections extends StatefulWidget {
  final EquipmentFullProfile profile;

  const EquipmentLifecycleSections({super.key, required this.profile});

  @override
  State<EquipmentLifecycleSections> createState() =>
      _EquipmentLifecycleSectionsState();
}

class _EquipmentLifecycleSectionsState
    extends State<EquipmentLifecycleSections> {
  static const _timelinePreview = 5;
  bool _timelineExpanded = false;
  String? _stageFilter;

  String _stageLabel(EquipmentTimelineEvent e) {
    final l = e.typeLabel.trim();
    if (l.isNotEmpty) return l;
    final t = e.type.trim();
    return t.isEmpty ? "Event" : t;
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.profile;
    final allEvents = p.events;

    // Build stage chips in order of appearance (matching web's stage filter bar).
    final stageCounts = <String, int>{};
    for (final e in allEvents) {
      final key = _stageLabel(e);
      stageCounts[key] = (stageCounts[key] ?? 0) + 1;
    }
    final activeStage =
        (_stageFilter != null && stageCounts.containsKey(_stageFilter))
            ? _stageFilter
            : null;
    final events = activeStage == null
        ? allEvents
        : allEvents.where((e) => _stageLabel(e) == activeStage).toList();

    final canCollapse = events.length > _timelinePreview;
    final visibleCount = !canCollapse || _timelineExpanded
        ? events.length
        : _timelinePreview;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Section(
          title: "Lifecycle",
          rows: [
            ("Bought", _date(p.boughtOn)),
            ("Delivered", _date(p.receivingReportDate)),
            ("Stocked", _date(p.stockedOn)),
            ("Put in room", _date(p.deployedAt) ?? "Not yet deployed"),
            ("Last moved", _date(p.lastMovedAt)),
            ("Last maintenance", _date(p.lastMaintenanceAt)),
            if (p.disposedAt != null) ("Disposed", _date(p.disposedAt)),
          ],
        ),
        const SizedBox(height: 18),
        const Text(
          "Timeline",
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        if (stageCounts.length > 1) ...[
          const SizedBox(height: 10),
          SizedBox(
            height: 34,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                _StageChip(
                  label: "All · ${allEvents.length}",
                  selected: activeStage == null,
                  onTap: () => setState(() {
                    _stageFilter = null;
                    _timelineExpanded = false;
                  }),
                ),
                const SizedBox(width: 8),
                for (final entry in stageCounts.entries) ...[
                  _StageChip(
                    label: "${entry.key} · ${entry.value}",
                    selected: activeStage == entry.key,
                    onTap: () => setState(() {
                      _stageFilter = entry.key;
                      _timelineExpanded = false;
                    }),
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        if (events.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(vertical: 22),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _border),
            ),
            child: const Text(
              "No recorded activity yet.",
              textAlign: TextAlign.center,
              style: TextStyle(color: _muted, fontSize: 13),
            ),
          )
        else ...[
          for (int i = 0; i < visibleCount; i++)
            _TimelineTile(
              event: events[i],
              isLast: i == visibleCount - 1 &&
                  (!canCollapse || _timelineExpanded),
            ),
          if (canCollapse) ...[
            const SizedBox(height: 4),
            _ShowMoreButton(
              expanded: _timelineExpanded,
              hiddenCount: events.length - _timelinePreview,
              onTap: () =>
                  setState(() => _timelineExpanded = !_timelineExpanded),
            ),
          ],
        ],
      ],
    );
  }
}

class _CopyableAssetTagCard extends StatelessWidget {
  final String assetTag;

  const _CopyableAssetTagCard({required this.assetTag});

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: assetTag));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text("Asset tag copied"),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 1),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  "ASSET TAG",
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: _label,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  assetTag,
                  style: const TextStyle(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                    letterSpacing: 0.3,
                  ),
                ),
              ],
            ),
          ),
          OutlinedButton.icon(
            onPressed: () => _copy(context),
            icon: const Icon(Icons.copy_rounded, size: 15),
            label: const Text("Copy"),
            style: OutlinedButton.styleFrom(
              foregroundColor: _ink,
              backgroundColor: Colors.white,
              side: const BorderSide(color: _border),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              minimumSize: const Size(0, 34),
              textStyle: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StageChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _StageChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? _blue : const Color(0xFFF3F4F6),
          borderRadius: BorderRadius.circular(999),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: selected ? Colors.white : const Color(0xFF475569),
          ),
        ),
      ),
    );
  }
}

class _Section extends StatefulWidget {
  final String title;
  final List<(String, String?)> rows;

  /// When set and [rows] is longer, only this many rows show until expanded.
  final int? maxVisible;

  const _Section({
    required this.title,
    required this.rows,
    this.maxVisible,
  });

  @override
  State<_Section> createState() => _SectionState();
}

class _SectionState extends State<_Section> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final rows = widget.rows;
    final max = widget.maxVisible;
    final canCollapse = max != null && rows.length > max;
    final visibleCount =
        !canCollapse || _expanded ? rows.length : max;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.title,
          style: const TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        const SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _border),
          ),
          child: Column(
            children: [
              for (int i = 0; i < visibleCount; i++)
                _Row(
                  label: rows[i].$1,
                  value: rows[i].$2,
                  showDivider: i < visibleCount - 1 || canCollapse,
                ),
              if (canCollapse)
                _ShowMoreButton(
                  expanded: _expanded,
                  hiddenCount: rows.length - max,
                  onTap: () => setState(() => _expanded = !_expanded),
                  inset: true,
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ShowMoreButton extends StatelessWidget {
  final bool expanded;
  final int hiddenCount;
  final VoidCallback onTap;
  final bool inset;

  const _ShowMoreButton({
    required this.expanded,
    required this.hiddenCount,
    required this.onTap,
    this.inset = false,
  });

  @override
  Widget build(BuildContext context) {
    final label = expanded
        ? "Show less"
        : "Show $hiddenCount more";

    return Material(
      color: inset ? Colors.white : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: inset
            ? const BorderRadius.vertical(bottom: Radius.circular(14))
            : BorderRadius.circular(12),
        child: Padding(
          padding: EdgeInsets.fromLTRB(14, inset ? 10 : 8, 14, inset ? 12 : 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: _blue,
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                expanded
                    ? Icons.keyboard_arrow_up_rounded
                    : Icons.keyboard_arrow_down_rounded,
                size: 18,
                color: _blue,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final String label;
  final String? value;
  final bool showDivider;

  const _Row({
    required this.label,
    required this.value,
    required this.showDivider,
  });

  @override
  Widget build(BuildContext context) {
    final text = (value ?? "").trim();
    final empty = text.isEmpty;
    final stacked = !empty && text.length > 18;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        border: showDivider
            ? const Border(bottom: BorderSide(color: _divider))
            : null,
      ),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: _label,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  text,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: _ink,
                    height: 1.35,
                  ),
                ),
              ],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 128,
                  child: Text(
                    label,
                    style: const TextStyle(
                      fontSize: 13.5,
                      color: _label,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    empty ? "—" : text,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: empty ? const Color(0xFFBBBBBB) : _ink,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _TimelineTile extends StatelessWidget {
  final EquipmentTimelineEvent event;
  final bool isLast;

  const _TimelineTile({required this.event, required this.isLast});

  IconData get _icon {
    switch (event.type) {
      case "acquisition":
        return Icons.shopping_bag_outlined;
      case "transfer":
        return Icons.swap_horiz_rounded;
      case "maintenance":
        return Icons.build_outlined;
      case "report":
        return Icons.report_outlined;
      case "disposal":
        return Icons.delete_outline_rounded;
      case "qr":
        return Icons.qr_code_2_rounded;
      case "borrow":
        return Icons.handshake_outlined;
      case "condition":
        return Icons.health_and_safety_outlined;
      case "assignment":
        return Icons.badge_outlined;
      default:
        return Icons.add_box_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    final when = event.occurredAt;

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 34,
            child: Column(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: _blue.withValues(alpha: 0.08),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(_icon, size: 16, color: _blue),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      color: _border,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: isLast ? 0 : 16, top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    event.title,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: _ink,
                    ),
                  ),
                  if (event.description.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      event.description,
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: _label,
                        height: 1.35,
                      ),
                    ),
                  ],
                  const SizedBox(height: 4),
                  Text(
                    [
                      if (when != null) _dateTimeFmt.format(when),
                      if (event.typeLabel.isNotEmpty) event.typeLabel,
                    ].join(" · "),
                    style: const TextStyle(fontSize: 11.5, color: _muted),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
