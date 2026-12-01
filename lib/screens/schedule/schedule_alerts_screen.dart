import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../models/equipment.dart';
import '../../services/maintenance_service.dart';
import '../../widgets/anchored_dropdown.dart';
import '../qr/view_details_sheets.dart';

enum ScheduleAlertFilter { all, dueSoon, overdue }

enum _AlertRange { today, weekly, monthly, yearly }

/// Notification inbox for schedules that need action soon or are overdue.
class ScheduleAlertsScreen extends StatefulWidget {
  final ScheduleAlertFilter filter;

  const ScheduleAlertsScreen({
    super.key,
    this.filter = ScheduleAlertFilter.all,
  });

  @override
  State<ScheduleAlertsScreen> createState() => _ScheduleAlertsScreenState();
}

class _ScheduleAlertsScreenState extends State<ScheduleAlertsScreen> {
  static const _ink = Color(0xFF111827);
  static const _blue = Color(0xFF0025CC);
  static const _bg = Colors.white;

  final MaintenanceService _service = MaintenanceService();
  final TextEditingController _search = TextEditingController();
  late Future<List<MaintenanceSchedule>> _future;
  late _AlertRange _listRange;
  DateTimeRange? _customRange;

  @override
  void initState() {
    super.initState();
    final overdueFocused = widget.filter == ScheduleAlertFilter.overdue;
    // Overdue lists default to Monthly so older past-due items stay visible.
    _listRange = overdueFocused ? _AlertRange.monthly : _AlertRange.weekly;
    _reload();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _reload() {
    setState(() {
      _future = _service.listSchedules(limit: 100).then(
            (items) => items.where((s) {
              final q = (s.equipmentQr ?? "").trim();
              return q.isNotEmpty && q != "—";
            }).toList(),
          );
    });
  }

  String get _pageTitle {
    switch (widget.filter) {
      case ScheduleAlertFilter.dueSoon:
        return "Due Soon";
      case ScheduleAlertFilter.overdue:
        return "Overdue";
      case ScheduleAlertFilter.all:
        return "Schedule Alerts";
    }
  }

  String get _listTitle {
    switch (widget.filter) {
      case ScheduleAlertFilter.dueSoon:
        return "Due Soon List";
      case ScheduleAlertFilter.overdue:
        return "Overdue List";
      case ScheduleAlertFilter.all:
        return "Alert List";
    }
  }

  DateTime get _today {
    final n = DateTime.now();
    return DateTime(n.year, n.month, n.day);
  }

  /// Inclusive start of the selected range window for list filtering.
  DateTime _rangeStart(_AlertRange range) {
    switch (range) {
      case _AlertRange.today:
        return _today;
      case _AlertRange.weekly:
        return _today.subtract(const Duration(days: 6));
      case _AlertRange.monthly:
        return DateTime(_today.year, _today.month - 1, _today.day);
      case _AlertRange.yearly:
        return DateTime(_today.year, 1, 1);
    }
  }

  Future<void> _pickDateRange() async {
    final now = _today;
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 5),
      lastDate: DateTime(now.year + 5),
      initialDateRange: _customRange ??
          DateTimeRange(
            start: now.subtract(const Duration(days: 7)),
            end: now.add(const Duration(days: 7)),
          ),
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
      setState(() => _customRange = picked);
    }
  }

  bool _inListRange(MaintenanceSchedule s, _AlertRange range) {
    if (s.nextDate == null) {
      return _customRange == null &&
          (range == _AlertRange.monthly || range == _AlertRange.yearly);
    }

    final due = DateTime(s.nextDate!.year, s.nextDate!.month, s.nextDate!.day);

    if (_customRange != null) {
      final start = DateTime(
        _customRange!.start.year,
        _customRange!.start.month,
        _customRange!.start.day,
      );
      final end = DateTime(
        _customRange!.end.year,
        _customRange!.end.month,
        _customRange!.end.day,
      );
      return !due.isBefore(start) && !due.isAfter(end);
    }

    // Overdue page: filter by how long past due.
    if (widget.filter == ScheduleAlertFilter.overdue) {
      if (!s.isOverdue) return false;
      final daysPast = _today.difference(due).inDays;
      switch (range) {
        case _AlertRange.today:
          return daysPast <= 1;
        case _AlertRange.weekly:
          return daysPast <= 7;
        case _AlertRange.monthly:
          return daysPast <= 31;
        case _AlertRange.yearly:
          return true;
      }
    }

    final start = _rangeStart(range);
    final end = range == _AlertRange.yearly
        ? DateTime(_today.year, 12, 31)
        : _today.add(const Duration(days: MaintenanceSchedule.dueSoonDays));
    return !due.isBefore(start) && !due.isAfter(end);
  }

  Future<void> _open(MaintenanceSchedule schedule) {
    return showScheduleDetailsSheet(context, schedule);
  }

  String _daysPastValue(MaintenanceSchedule s) {
    if (s.nextDate == null) return "+ —";
    final due = DateTime(s.nextDate!.year, s.nextDate!.month, s.nextDate!.day);
    final days = _today.difference(due).inDays;
    if (days <= 0) {
      final left = due.difference(_today).inDays;
      return left == 0 ? "Today" : "+ $left d";
    }
    return "+ $days d";
  }

  String _initials(String? name) {
    final parts = (name ?? "EQ")
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return "EQ";
    if (parts.length == 1) {
      final w = parts.first;
      return (w.length >= 2 ? w.substring(0, 2) : w).toUpperCase();
    }
    return (parts[0][0] + parts[1][0]).toUpperCase();
  }

  List<MaintenanceSchedule> _filterSearch(List<MaintenanceSchedule> items) {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return items;
    return items.where((s) {
      final hay = [
        s.title,
        s.equipmentName ?? "",
        s.room ?? "",
        s.frequency,
        s.status,
        s.urgencyLabel,
      ].join(" ").toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  Widget _buildSearchField() {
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
              onChanged: (_) => setState(() {}),
              onSubmitted: (_) => setState(() {}),
              style: const TextStyle(
                color: _ink,
                fontSize: 14.5,
                fontWeight: FontWeight.w500,
              ),
              decoration: const InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: "Search alerts...",
                hintStyle: TextStyle(
                  color: Color(0xFF9CA3AF),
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
            onPressed: () => setState(() {}),
            icon: const Icon(Icons.tune_rounded, color: _ink, size: 22),
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dateFmt = DateFormat("MMM d, yyyy");
    final filter = widget.filter;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.dark,
        statusBarBrightness: Brightness.light,
      ),
      child: Scaffold(
        backgroundColor: _bg,
        appBar: AppBar(
          backgroundColor: _bg,
          elevation: 0,
          foregroundColor: _ink,
          title: Text(
            _pageTitle,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: _ink,
              fontSize: 20,
            ),
          ),
        ),
        body: FutureBuilder<List<MaintenanceSchedule>>(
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
                    const Text("Couldn't load alerts."),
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
            final overdue = all.where((s) => s.isOverdue).toList();
            final dueSoon =
                all.where((s) => s.isDueSoon && !s.isOverdue).toList();

            List<MaintenanceSchedule> listItems;
            switch (filter) {
              case ScheduleAlertFilter.overdue:
                listItems = overdue;
              case ScheduleAlertFilter.dueSoon:
                listItems = dueSoon;
              case ScheduleAlertFilter.all:
                listItems = [...overdue, ...dueSoon];
            }

            listItems = listItems
                .where((s) => _inListRange(s, _listRange))
                .toList();
            listItems = _filterSearch(listItems);

            // Keep overdue sorted most overdue first.
            listItems.sort((a, b) {
              final ad = a.nextDate ?? DateTime(2100);
              final bd = b.nextDate ?? DateTime(2100);
              return ad.compareTo(bd);
            });

            return RefreshIndicator(
              onRefresh: () async => _reload(),
              child: CustomScrollView(
                physics: const AlwaysScrollableScrollPhysics(),
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                      child: _buildSearchField(),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  _listTitle,
                                  style: const TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w800,
                                    color: _ink,
                                    letterSpacing: -0.3,
                                  ),
                                ),
                              ),
                              _AlertRangeDropdown(
                                value: _listRange,
                                active: _customRange == null,
                                onChanged: (v) {
                                  if (v == null) return;
                                  setState(() {
                                    _listRange = v;
                                    _customRange = null;
                                  });
                                },
                              ),
                              const SizedBox(width: 8),
                              Tooltip(
                                message: "Filter by date range",
                                child: InkWell(
                                  onTap: _pickDateRange,
                                  borderRadius: BorderRadius.circular(14),
                                  child: Container(
                                    width: 42,
                                    height: 42,
                                    decoration: BoxDecoration(
                                      color: _customRange != null
                                          ? _blue
                                          : Colors.white,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: _customRange != null
                                            ? _blue
                                            : const Color(0xFFE5E7EB),
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.date_range_rounded,
                                      size: 20,
                                      color: _customRange != null
                                          ? Colors.white
                                          : _ink,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (_customRange != null) ...[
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
                                    "${dateFmt.format(_customRange!.start)} – ${dateFmt.format(_customRange!.end)}",
                                    style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: _blue,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  GestureDetector(
                                    onTap: () =>
                                        setState(() => _customRange = null),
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
                        ],
                      ),
                    ),
                  ),
                  if (listItems.isEmpty)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: _search.text.trim().isNotEmpty
                          ? const Center(
                              child: Padding(
                                padding: EdgeInsets.all(32),
                                child: Text(
                                  "No alerts match your search.",
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: Color(0xFF9CA3AF),
                                    height: 1.4,
                                  ),
                                ),
                              ),
                            )
                          : _EmptyAlerts(filter: filter),
                    )
                  else
                    SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, i) {
                          final s = listItems[i];
                          return _AlertOrderRow(
                            initials: _initials(s.equipmentName),
                            name: s.equipmentName ?? "Equipment",
                            dateText: s.nextDate != null
                                ? dateFmt.format(s.nextDate!)
                                : "No date",
                            valueText: _daysPastValue(s),
                            statusText: s.urgencyLabel,
                            isOverdue: s.isOverdue,
                            showDivider: i < listItems.length - 1,
                            onTap: () => _open(s),
                          );
                        },
                        childCount: listItems.length,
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

class _AlertRangeDropdown extends StatelessWidget {
  final _AlertRange value;
  final bool active;
  final ValueChanged<_AlertRange?> onChanged;

  const _AlertRangeDropdown({
    required this.value,
    required this.active,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 132,
      child: AnchoredDropdown<_AlertRange>(
        icon: Icons.schedule_rounded,
        value: value,
        active: active,
        height: 42,
        maxVisibleItems: 5,
        options: const [
          AnchoredDropdownOption(value: _AlertRange.today, label: "Today"),
          AnchoredDropdownOption(
            value: _AlertRange.weekly,
            label: "This Week",
          ),
          AnchoredDropdownOption(
            value: _AlertRange.monthly,
            label: "This Month",
          ),
          AnchoredDropdownOption(
            value: _AlertRange.yearly,
            label: "This Year",
          ),
        ],
        onChanged: onChanged,
      ),
    );
  }
}

class _AlertOrderRow extends StatelessWidget {
  final String initials;
  final String name;
  final String dateText;
  final String valueText;
  final String statusText;
  final bool isOverdue;
  final bool showDivider;
  final VoidCallback onTap;

  const _AlertOrderRow({
    required this.initials,
    required this.name,
    required this.dateText,
    required this.valueText,
    required this.statusText,
    required this.isOverdue,
    required this.showDivider,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final accentFg =
        isOverdue ? const Color(0xFFBE123C) : const Color(0xFFB45309);
    final accentBg =
        isOverdue ? const Color(0xFFFFF1F2) : const Color(0xFFFFFBEB);
    final accentBorder =
        isOverdue ? const Color(0xFFFECDD3) : const Color(0xFFFDE68A);

    return Column(
      children: [
        Material(
          color: Colors.white,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: accentBg,
                      shape: BoxShape.circle,
                      border: Border.all(color: accentBorder),
                    ),
                    child: Text(
                      initials,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w800,
                        color: accentFg,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF111827),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          dateText,
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w400,
                            color: Color(0xFF9CA3AF),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    valueText,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: accentFg,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: accentBg,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: accentBorder),
                    ),
                    child: Text(
                      statusText,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: accentFg,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (showDivider)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20),
            child: Divider(height: 1, thickness: 1, color: Color(0xFFF0F1F3)),
          ),
      ],
    );
  }
}

class _EmptyAlerts extends StatelessWidget {
  final ScheduleAlertFilter filter;

  const _EmptyAlerts({required this.filter});

  @override
  Widget build(BuildContext context) {
    final title = switch (filter) {
      ScheduleAlertFilter.dueSoon => "No due-soon schedules",
      ScheduleAlertFilter.overdue => "No overdue schedules",
      ScheduleAlertFilter.all => "No schedule alerts",
    };
    final subtitle = switch (filter) {
      ScheduleAlertFilter.dueSoon =>
        "Nothing is due within ${MaintenanceSchedule.dueSoonDays} days.",
      ScheduleAlertFilter.overdue =>
        "No equipment schedules are past due.",
      ScheduleAlertFilter.all =>
        "Overdue and due-soon equipment will show up here.",
    };

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.notifications_none_rounded,
              size: 48,
              color: Color(0xFF94A3B8),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 17,
                color: Color(0xFF111827),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Color(0xFF9CA3AF)),
            ),
          ],
        ),
      ),
    );
  }
}
