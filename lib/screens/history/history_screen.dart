import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../models/equipment.dart';
import '../../services/maintenance_service.dart';
import '../../utils/equipment_icon.dart';
import '../../utils/report_status.dart';
import '../../widgets/product_list_row.dart';
import '../qr/qr_scanner_screen.dart';
import '../qr/view_details_sheets.dart';

enum _HistoryStatusFilter { completed, all }

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  static const _ink = Color(0xFF111827);
  static const _muted = Color(0xFF9CA3AF);
  static const _blue = Color(0xFF0025CC);
  static const _page = Colors.white;

  final MaintenanceService _service = MaintenanceService();
  late final TextEditingController _search;
  late Future<List<MaintenanceRecord>> _future;
  _HistoryStatusFilter _statusFilter = _HistoryStatusFilter.completed;
  DateTimeRange? _dateRangeFilter;

  @override
  void initState() {
    super.initState();
    _search = TextEditingController();
    _reload();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _reload() {
    setState(() {
      _future = _service.listHistory();
    });
  }

  List<MaintenanceRecord> _filter(List<MaintenanceRecord> items) {
    var list = items;

    if (_statusFilter == _HistoryStatusFilter.completed) {
      list = list.where(_isResolved).toList();
    }

    if (_dateRangeFilter != null) {
      final start = DateTime(
        _dateRangeFilter!.start.year,
        _dateRangeFilter!.start.month,
        _dateRangeFilter!.start.day,
      );
      final end = DateTime(
        _dateRangeFilter!.end.year,
        _dateRangeFilter!.end.month,
        _dateRangeFilter!.end.day,
      );
      list = list.where((r) {
        final local = r.date.toLocal();
        final d = DateTime(local.year, local.month, local.day);
        return !d.isBefore(start) && !d.isAfter(end);
      }).toList();
    }

    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return list;
    return list.where((r) {
      final hay = [
        r.equipmentName ?? "",
        r.room ?? "",
        r.status,
        r.personnel,
        r.findings ?? "",
        r.repairAction ?? "",
        r.replacementRemarks ?? "",
      ].join(" ").toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: today.add(const Duration(days: 1)),
      initialDateRange: _dateRangeFilter ??
          DateTimeRange(
            start: today.subtract(const Duration(days: 30)),
            end: today,
          ),
      helpText: "Filter by date range",
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme: const ColorScheme.light(
            primary: _blue,
            onPrimary: Colors.white,
            surface: Colors.white,
            onSurface: _ink,
          ),
        ),
        child: child!,
      ),
    );
    if (picked != null && mounted) {
      setState(() => _dateRangeFilter = picked);
    }
  }

  Future<void> _pickStatusFilter() async {
    final chosen = await showModalBottomSheet<_HistoryStatusFilter>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (context) {
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFE2E8F0),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.check_circle_outline_rounded),
                title: const Text("Completed maintenance"),
                subtitle: const Text("Schedule completes & finished fixes"),
                trailing: _statusFilter == _HistoryStatusFilter.completed
                    ? const Icon(Icons.check_rounded, color: _blue)
                    : null,
                onTap: () =>
                    Navigator.pop(context, _HistoryStatusFilter.completed),
              ),
              ListTile(
                leading: const Icon(Icons.history_rounded),
                title: const Text("All history"),
                trailing: _statusFilter == _HistoryStatusFilter.all
                    ? const Icon(Icons.check_rounded, color: _blue)
                    : null,
                onTap: () => Navigator.pop(context, _HistoryStatusFilter.all),
              ),
              if (_dateRangeFilter != null)
                ListTile(
                  leading: const Icon(Icons.event_busy_rounded),
                  title: const Text("Clear date range"),
                  onTap: () {
                    Navigator.pop(context);
                    setState(() => _dateRangeFilter = null);
                  },
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (chosen != null && mounted) {
      setState(() => _statusFilter = chosen);
    }
  }

  bool _isResolved(MaintenanceRecord r) {
    final t = r.status.toLowerCase();
    return t.contains("resolve") ||
        t.contains("complete") ||
        t.contains("done") ||
        t.contains("fixed");
  }

  Future<void> _openRecord(MaintenanceRecord record) {
    return showMaintenanceRecordSheet(context, record);
  }

  Future<void> _openScanner() {
    return Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            const QRScannerScreen(destination: ScanDestination.history),
      ),
    ).then((_) {
      if (mounted) _reload();
    });
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.of(context).padding.top;
    final dateFmt = DateFormat("MMM d, yyyy");

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
      ),
      child: Scaffold(
        backgroundColor: _page,
        body: FutureBuilder<List<MaintenanceRecord>>(
          future: _future,
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            if (snap.hasError) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text("Couldn't load history."),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: _reload,
                      child: const Text("Retry"),
                    ),
                  ],
                ),
              );
            }

            final all = snap.data ?? [];
            final items = _filter(all);
            final searching = _search.text.trim().isNotEmpty;

            return RefreshIndicator(
              onRefresh: () async => _reload(),
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(
                    child: _HeroHeader(
                      topInset: topInset,
                      onBack: () => Navigator.maybePop(context),
                      onScan: _openScanner,
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 18, 20, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  "Timeline log",
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w800,
                                    color: _ink,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: "Filter",
                                onPressed: _pickStatusFilter,
                                icon: Icon(
                                  Icons.filter_list_rounded,
                                  color: _statusFilter ==
                                          _HistoryStatusFilter.completed
                                      ? _blue
                                      : _ink,
                                ),
                              ),
                              Tooltip(
                                message: _dateRangeFilter == null
                                    ? "Filter by date range"
                                    : "Change date range",
                                child: InkWell(
                                  onTap: _pickDateRange,
                                  borderRadius: BorderRadius.circular(12),
                                  child: Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: _dateRangeFilter != null
                                          ? _blue
                                          : const Color(0xFFF3F4F6),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Icon(
                                      Icons.date_range_rounded,
                                      size: 20,
                                      color: _dateRangeFilter != null
                                          ? Colors.white
                                          : _ink,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (_dateRangeFilter != null) ...[
                            const SizedBox(height: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF0F4FF),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: const Color(0xFFBFDBFE),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.calendar_today_rounded,
                                    size: 13,
                                    color: _blue,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    "${dateFmt.format(_dateRangeFilter!.start)} – ${dateFmt.format(_dateRangeFilter!.end)}",
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: _blue,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  GestureDetector(
                                    onTap: () => setState(
                                      () => _dateRangeFilter = null,
                                    ),
                                    child: const Icon(
                                      Icons.close_rounded,
                                      size: 15,
                                      color: _blue,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          _SearchField(
                            controller: _search,
                            onChanged: () => setState(() {}),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (all.isEmpty)
                    const SliverFillRemaining(
                      hasScrollBody: false,
                      child: _EmptyHistory(),
                    )
                  else if (items.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                            searching
                                ? "No history matches your search."
                                : _dateRangeFilter != null
                                    ? "No maintenance records in the selected date range."
                                    : "No completed maintenance in this filter.",
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: _muted, height: 1.4),
                          ),
                        ),
                      ),
                    )
                  else
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, i) {
                          final r = items[i];
                          return ProductListRow(
                            leading: ProductListRow.thumbnail(
                              child: EquipmentGraphic(
                                name: r.equipmentName ?? "Equipment",
                                size: 32,
                                fallbackColor: _blue,
                              ),
                            ),
                            title: r.equipmentName ?? "Equipment",
                            subtitle: ProductListRow.joinMeta([
                              ReportStatuses.label(r.status),
                              if (r.room != null && r.room!.isNotEmpty) r.room,
                              dateFmt.format(r.date.toLocal()),
                            ]),
                            actionLabel: "View",
                            showDivider: i < items.length - 1,
                            onTap: () => _openRecord(r),
                          );
                        },
                        childCount: items.length,
                      ),
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 28)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _HeroHeader extends StatelessWidget {
  final double topInset;
  final VoidCallback onBack;
  final VoidCallback onScan;

  const _HeroHeader({
    required this.topInset,
    required this.onBack,
    required this.onScan,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(16, topInset + 8, 16, 28),
      decoration: const BoxDecoration(
        color: Color(0xFF0025CC),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(28)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              IconButton(
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
              ),
              const Spacer(),
              IconButton(
                tooltip: "Scan for history",
                onPressed: onScan,
                icon: const Icon(
                  Icons.qr_code_scanner_rounded,
                  color: Colors.white,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              "Completed maintenance log",
              style: TextStyle(
                color: Colors.white,
                fontSize: 26,
                fontWeight: FontWeight.w800,
                height: 1.2,
                letterSpacing: -0.4,
              ),
            ),
          ),
          const SizedBox(height: 10),
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              "Timeline of equipment you finished — schedule completes and on-site fixes.",
              style: TextStyle(
                color: Color(0xFFE0EAFF),
                fontSize: 13.5,
                height: 1.45,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  final TextEditingController controller;
  final VoidCallback onChanged;

  const _SearchField({
    required this.controller,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: const Color(0xFFF3F4F6),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          const Icon(Icons.search_rounded, color: Color(0xFF9CA3AF), size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: controller,
              onChanged: (_) => onChanged(),
              style: const TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w500,
                color: Color(0xFF111827),
              ),
              decoration: const InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: "Search history...",
                hintStyle: TextStyle(
                  color: Color(0xFF9CA3AF),
                  fontSize: 14.5,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyHistory extends StatelessWidget {
  const _EmptyHistory();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.history_rounded,
                size: 48, color: Color(0xFF94A3B8)),
            const SizedBox(height: 12),
            const Text(
              "No completed maintenance yet",
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 17,
                color: Color(0xFF111827),
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              "Finish a schedule from Equipment or scan QR to complete maintenance — it shows up here.",
              textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF9CA3AF)),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: () => Navigator.pushNamed(context, "/schedule"),
              icon: const Icon(Icons.event_available_rounded),
              label: const Text("Open schedules"),
            ),
          ],
        ),
      ),
    );
  }
}
