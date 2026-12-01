import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/equipment.dart';
import '../../services/maintenance_service.dart';
import '../../utils/equipment_icon.dart';
import '../../utils/equipment_status.dart';
import '../../widgets/anchored_dropdown.dart';
import '../qr/qr_scanner_screen.dart';
import 'equipment_details_screen.dart';

class EquipmentScreen extends StatefulWidget {
  final String? initialSearch;
  final bool attentionOnly;

  /// When embedded as a bottom-nav tab there is nothing to pop back to, so the
  /// AppBar should not render a back arrow.
  final bool embedded;

  const EquipmentScreen({
    super.key,
    this.initialSearch,
    this.attentionOnly = false,
    this.embedded = false,
  });

  @override
  State<EquipmentScreen> createState() => _EquipmentScreenState();
}

class _EquipmentScreenState extends State<EquipmentScreen> {
  static const _ink = Color(0xFF111827);
  static const _muted = Color(0xFF9CA3AF);
  static const _pageBg = Colors.white;

  final MaintenanceService _service = MaintenanceService();
  late final TextEditingController _search;

  late Future<List<Equipment>> _future;
  String? _selectedRoom;
  String? _selectedEquipment;

  bool get _attentionOnly => widget.attentionOnly;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialSearch?.trim() ?? "";
    _search = TextEditingController(text: initial);
    _reload(initial.isEmpty ? null : initial);
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _needsAttention(Equipment e) {
    final s = e.status.toLowerCase();
    return s.contains("maintenance") || s.contains("replace");
  }

  /// Mobile only manages QR-tagged equipment; drop anything without a QR code.
  bool _hasQr(Equipment e) {
    final q = e.qrId.trim();
    return q.isNotEmpty && q != "—";
  }

  void _reload([String? search]) {
    setState(() {
      _future = _service.listEquipment(search: search).then((items) {
        final qrOnly = items.where(_hasQr).toList();
        if (!_attentionOnly) return qrOnly;
        return qrOnly.where(_needsAttention).toList();
      });
    });
  }

  Future<void> _open(Equipment equipment) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => EquipmentDetailsScreen(equipment: equipment),
      ),
    );
  }

  Future<void> _openScanner() {
    return Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            const QRScannerScreen(destination: ScanDestination.profile),
      ),
    ).then((_) {
      if (mounted) _reload(_search.text);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: _pageBg,
        body: SafeArea(
          bottom: false,
          child: FutureBuilder<List<Equipment>>(
            future: _future,
            builder: (context, snap) {
              if (snap.connectionState == ConnectionState.waiting) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snap.hasError) {
                return _EmptyState(
                  icon: Icons.wifi_off_rounded,
                  title: "Couldn't load equipment",
                  subtitle: "Check your connection and try again.",
                  actionLabel: "Retry",
                  onAction: () => _reload(_search.text),
                );
              }

              final allItems = snap.data ?? [];
              final rooms = allItems
                  .map((e) => e.room.trim())
                  .where((r) => r.isNotEmpty && r != "—")
                  .toSet()
                  .toList()
                ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
              final activeRoom =
                  (_selectedRoom != null && rooms.contains(_selectedRoom))
                      ? _selectedRoom
                      : null;
              final byRoom = activeRoom == null
                  ? allItems
                  : allItems
                      .where((e) => e.room.trim() == activeRoom)
                      .toList();
              final equipmentNames = byRoom
                  .map((e) => e.name.trim())
                  .where((n) => n.isNotEmpty && n != "—")
                  .toSet()
                  .toList()
                ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
              final activeEquipment = (_selectedEquipment != null &&
                      equipmentNames.contains(_selectedEquipment))
                  ? _selectedEquipment
                  : null;
              final items = activeEquipment == null
                  ? byRoom
                  : byRoom
                      .where((e) => e.name.trim() == activeEquipment)
                      .toList();

              return RefreshIndicator(
                onRefresh: () async => _reload(_search.text),
                child: CustomScrollView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 12, 0),
                        child: Row(
                          children: [
                            if (!widget.embedded)
                              IconButton(
                                onPressed: () => Navigator.maybePop(context),
                                icon: const Icon(
                                  Icons.arrow_back_rounded,
                                  color: _ink,
                                ),
                              ),
                            Expanded(
                              child: Text(
                                _attentionOnly
                                    ? "Needs Attention"
                                    : "Equipment",
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w800,
                                  color: _ink,
                                  letterSpacing: -0.3,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: "Scan for equipment",
                              onPressed: _openScanner,
                              icon: const Icon(
                                Icons.qr_code_scanner_rounded,
                                color: _ink,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                        child: _buildPillSearch(),
                      ),
                    ),
                    if (allItems.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(20, 8, 20, 2),
                          child: Row(
                            children: [
                              Expanded(
                                child: _FilterDropdown(
                                  icon: Icons.meeting_room_outlined,
                                  value: activeRoom,
                                  allLabel: "All Rooms",
                                  options: rooms,
                                  onChanged: (room) {
                                    setState(() {
                                      _selectedRoom = room;
                                      if (room != null &&
                                          _selectedEquipment != null) {
                                        final stillValid = allItems.any(
                                          (e) =>
                                              e.room.trim() == room &&
                                              e.name.trim() ==
                                                  _selectedEquipment,
                                        );
                                        if (!stillValid) {
                                          _selectedEquipment = null;
                                        }
                                      }
                                    });
                                  },
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: _FilterDropdown(
                                  icon: Icons.devices_other_rounded,
                                  value: activeEquipment,
                                  allLabel: "All Equipment",
                                  options: equipmentNames,
                                  onChanged: (eq) => setState(
                                    () => _selectedEquipment = eq,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (items.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _buildEmpty(),
                      )
                    else
                      SliverPadding(
                        padding: EdgeInsets.fromLTRB(
                          16,
                          12,
                          16,
                          widget.embedded ? 100 : 28,
                        ),
                        sliver: SliverList(
                          delegate: SliverChildBuilderDelegate(
                            (context, i) {
                              final e = items[i];
                              return Padding(
                                padding: EdgeInsets.only(
                                  bottom: i < items.length - 1 ? 12 : 0,
                                ),
                                child: _EquipmentCard(
                                  equipment: e,
                                  onTap: () => _open(e),
                                ),
                              );
                            },
                            childCount: items.length,
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildPillSearch() {
    return Container(
      height: 52,
      padding: const EdgeInsets.only(left: 16, right: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Row(
        children: [
          const Icon(Icons.search_rounded, color: _ink, size: 22),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: _search,
              textInputAction: TextInputAction.search,
              onSubmitted: _reload,
              style: const TextStyle(
                color: _ink,
                fontSize: 14.5,
                fontWeight: FontWeight.w500,
              ),
              decoration: const InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: "Search equipment...",
                hintStyle: TextStyle(
                  color: _muted,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          Container(
            width: 1,
            height: 22,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            color: const Color(0xFFEEF0F4),
          ),
          IconButton(
            tooltip: "Search",
            onPressed: () => _reload(_search.text),
            icon: const Icon(Icons.tune_rounded, color: _ink, size: 22),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  Widget _buildEmpty() {
    final searching = _search.text.trim().isNotEmpty;
    if (_attentionOnly) {
      return _EmptyState(
        icon: Icons.check_circle_outline_rounded,
        title: "No equipment needs attention",
        subtitle:
            "Nothing is under maintenance or for replacement right now.",
        actionLabel: "Scan QR",
        onAction: () => Navigator.pushNamed(context, "/scanner"),
      );
    }
    if (searching) {
      return _EmptyState(
        icon: Icons.search_off_rounded,
        title: "No matches found",
        subtitle:
            "No QR-tagged equipment matches your search. Try another keyword or scan a QR code.",
        actionLabel: "Scan QR",
        onAction: () => Navigator.pushNamed(context, "/scanner"),
      );
    }
    return _EmptyState(
      icon: Icons.qr_code_2_rounded,
      title: "No QR-tagged equipment yet",
      subtitle:
          "Generate QR codes on the web to enroll equipment for maintenance monitoring. Only QR-tagged items appear here.",
      actionLabel: "Scan QR",
      onAction: () => Navigator.pushNamed(context, "/scanner"),
    );
  }
}

class _FilterDropdown extends StatelessWidget {
  final IconData icon;
  final String? value;
  final String allLabel;
  final List<String> options;
  final ValueChanged<String?> onChanged;

  const _FilterDropdown({
    required this.icon,
    required this.value,
    required this.allLabel,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return AnchoredDropdown<String?>(
      icon: icon,
      value: value,
      active: value != null,
      maxVisibleItems: 5,
      options: [
        AnchoredDropdownOption<String?>(value: null, label: allLabel),
        for (final opt in options)
          AnchoredDropdownOption<String?>(value: opt, label: opt),
      ],
      onChanged: onChanged,
    );
  }
}

class _EquipmentCard extends StatelessWidget {
  final Equipment equipment;
  final VoidCallback onTap;

  const _EquipmentCard({
    required this.equipment,
    required this.onTap,
  });

  String get _subtitle {
    final parts = <String>[];
    if (equipment.category.trim().isNotEmpty &&
        equipment.category != "—") {
      parts.add(equipment.category);
    } else if (equipment.brand.trim().isNotEmpty &&
        equipment.brand != "—") {
      parts.add(equipment.brand);
    }
    if (equipment.model.trim().isNotEmpty && equipment.model != "—") {
      parts.add(equipment.model);
    }
    return parts.isEmpty ? "Equipment" : parts.join(" · ");
  }

  String get _roomLabel {
    final r = equipment.room.trim();
    return (r.isEmpty || r == "—") ? "" : r;
  }

  String get _conditionLabel {
    final c = EquipmentConditions.normalize(equipment.condition);
    if (c.isEmpty || c == "—") return "Unknown";
    return c;
  }

  String get _tagLabel {
    final tag = formatEquipmentAssetTag(equipment.assetTag);
    if (tag.isNotEmpty) return tag;
    if (equipment.qrId.trim().isNotEmpty && equipment.qrId != "—") {
      return equipment.qrId;
    }
    return "";
  }

  @override
  Widget build(BuildContext context) {
    final conditionTone = EquipmentBadgeTone.forCondition(_conditionLabel);
    final statusTone = EquipmentBadgeTone.forInventoryStatus(equipment.status);

    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFFE5E7EB)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF3F4F6),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: EquipmentGraphic(
                      name: equipment.name,
                      category: equipment.category,
                      size: 28,
                      fallbackColor: const Color(0xFF0025CC),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Text(
                                equipment.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF111827),
                                  height: 1.2,
                                  letterSpacing: -0.2,
                                ),
                              ),
                            ),
                            if (_roomLabel.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              ConstrainedBox(
                                constraints: const BoxConstraints(maxWidth: 110),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.location_on_outlined,
                                      size: 13,
                                      color: Color(0xFF64748B),
                                    ),
                                    const SizedBox(width: 2),
                                    Flexible(
                                      child: Text(
                                        _roomLabel,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFF475569),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          _subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: Color(0xFF6B7280),
                            height: 1.2,
                          ),
                        ),
                        if (_tagLabel.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            _tagLabel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Color(0xFF94A3B8),
                              letterSpacing: 0.2,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 11),
                child: Divider(
                  height: 1,
                  thickness: 1,
                  color: Color(0xFFF1F5F9),
                ),
              ),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: conditionTone.background,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: conditionTone.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: conditionTone.foreground,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          _conditionLabel,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: conditionTone.foreground,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: statusTone.background,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: statusTone.border),
                    ),
                    child: Text(
                      EquipmentInventoryStatuses.label(equipment.status),
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: statusTone.foreground,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;
  final String actionLabel;
  final VoidCallback onAction;

  const _EmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.actionLabel,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 48, color: const Color(0xFF94A3B8)),
            const SizedBox(height: 14),
            Text(
              title,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: Color(0xFF0F172A),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF64748B)),
            ),
            const SizedBox(height: 18),
            FilledButton(onPressed: onAction, child: Text(actionLabel)),
          ],
        ),
      ),
    );
  }
}
