import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../models/equipment.dart';
import '../schedule/schedule_alerts_screen.dart';
import '../qr/view_details_sheets.dart';

enum SummaryPeriod { today, week, month, year, custom }

extension SummaryPeriodLabel on SummaryPeriod {
  String get label {
    switch (this) {
      case SummaryPeriod.today:
        return "Today";
      case SummaryPeriod.week:
        return "This week";
      case SummaryPeriod.month:
        return "This month";
      case SummaryPeriod.year:
        return "This year";
      case SummaryPeriod.custom:
        return "Custom range";
    }
  }
}

/// Maintenance summary module — period filter, date range, completion stats.
class SummaryReportScreen extends StatefulWidget {
  final MaintenanceRecent? recent;
  final bool embedded;
  final Future<void> Function()? onRefresh;
  final Future<void> Function(Future<dynamic> nav)? pushAndKeepSearchClosed;

  const SummaryReportScreen({
    super.key,
    this.recent,
    this.embedded = false,
    this.onRefresh,
    this.pushAndKeepSearchClosed,
  });

  @override
  State<SummaryReportScreen> createState() => _SummaryReportScreenState();
}

class _SummaryReportScreenState extends State<SummaryReportScreen> {
  static const _ink = Color(0xFF0F172A);
  static const _muted = Color(0xFF64748B);
  static const _blue = Color(0xFF0025CC);
  static const _blueSoft = Color(0xFFEEF2FF);
  static const _border = Color(0xFFE5E7EB);
  static const _card = Color(0xFFF8FAFC);

  SummaryPeriod _period = SummaryPeriod.week;
  DateTimeRange? _customRange;

  (DateTime start, DateTime end) _rangeBounds() {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final end = today.add(const Duration(days: 1));
    switch (_period) {
      case SummaryPeriod.today:
        return (today, end);
      case SummaryPeriod.week:
        return (today.subtract(const Duration(days: 6)), end);
      case SummaryPeriod.month:
        return (DateTime(today.year, today.month, 1), end);
      case SummaryPeriod.year:
        return (DateTime(today.year, 1, 1), end);
      case SummaryPeriod.custom:
        final r = _customRange;
        if (r == null) return (today.subtract(const Duration(days: 6)), end);
        final start = DateTime(r.start.year, r.start.month, r.start.day);
        final stop = DateTime(r.end.year, r.end.month, r.end.day)
            .add(const Duration(days: 1));
        return (start, stop);
    }
  }

  bool _inRange(DateTime date, DateTime start, DateTime end) {
    final d = DateTime(date.year, date.month, date.day);
    return !d.isBefore(start) && d.isBefore(end);
  }

  Future<void> _pickPeriod() async {
    final chosen = await showModalBottomSheet<SummaryPeriod>(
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
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    "Maintenance schedule period",
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: _ink,
                    ),
                  ),
                ),
              ),
              for (final option in [
                SummaryPeriod.today,
                SummaryPeriod.week,
                SummaryPeriod.month,
                SummaryPeriod.year,
              ])
                ListTile(
                  title: Text(option.label),
                  trailing: _period == option && _customRange == null
                      ? const Icon(Icons.check_rounded, color: _blue)
                      : null,
                  onTap: () => Navigator.pop(context, option),
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
    );
    if (chosen == null || !mounted) return;
    setState(() {
      _period = chosen;
      _customRange = null;
    });
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final initial = _customRange ??
        DateTimeRange(
          start: now.subtract(const Duration(days: 6)),
          end: now,
        );
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 3),
      lastDate: DateTime(now.year + 1, 12, 31),
      initialDateRange: initial,
      helpText: "Select date range",
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: Theme.of(context).colorScheme.copyWith(
                  primary: _blue,
                  onPrimary: Colors.white,
                ),
          ),
          child: child!,
        );
      },
    );
    if (picked == null || !mounted) return;
    setState(() {
      _customRange = picked;
      _period = SummaryPeriod.custom;
    });
  }

  Future<void> _open(Future<dynamic> nav) async {
    final hook = widget.pushAndKeepSearchClosed;
    if (hook != null) {
      await hook(nav);
    } else {
      await nav;
    }
  }

  @override
  Widget build(BuildContext context) {
    final recent = widget.recent;
    final body = recent == null
        ? Center(
            child: Padding(
              padding: const EdgeInsets.all(40),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const CircularProgressIndicator(strokeWidth: 2.5),
                  if (widget.onRefresh != null) ...[
                    const SizedBox(height: 16),
                    TextButton(
                      onPressed: widget.onRefresh,
                      child: const Text("Tap to retry"),
                    ),
                  ],
                ],
              ),
            ),
          )
        : _buildContent(recent);

    if (widget.embedded) {
      return SafeArea(
        bottom: false,
        child: RefreshIndicator(
          onRefresh: widget.onRefresh ?? () async {},
          child: CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            slivers: [
              SliverToBoxAdapter(child: _buildPageHeader()),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 88),
                sliver: SliverToBoxAdapter(child: body),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text("Summary report"),
        backgroundColor: Colors.white,
        foregroundColor: _ink,
        elevation: 0,
      ),
      body: RefreshIndicator(
        onRefresh: widget.onRefresh ?? () async {},
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
          children: [body],
        ),
      ),
    );
  }

  Widget _buildPageHeader() {
    return const Padding(
      padding: EdgeInsets.fromLTRB(20, 16, 20, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "Summary report",
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.5,
              color: _ink,
            ),
          ),
          SizedBox(height: 4),
          Text(
            "Maintenance completed and schedule status by period.",
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              color: _muted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContent(MaintenanceRecent recent) {
    final (start, end) = _rangeBounds();
    final completed = recent.recentHistory
        .where((r) => _inRange(r.date, start, end))
        .toList();
    final completedCount = completed.length;

    final schedules = [
      ...recent.dueSoonSchedules,
      ...recent.upcomingSchedules,
    ];
    final scheduledInRange = schedules.where((s) {
      if (s.nextDate == null) return false;
      return _inRange(s.nextDate!, start, end);
    }).toList();
    final periodLabel = _period == SummaryPeriod.custom && _customRange != null
        ? "${DateFormat.MMMd().format(_customRange!.start)} – ${DateFormat.MMMd().format(_customRange!.end)}"
        : _period.label;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: _FilterChipButton(
                icon: Icons.filter_list_rounded,
                label: periodLabel,
                onTap: _pickPeriod,
              ),
            ),
            const SizedBox(width: 10),
            Material(
              color: _blueSoft,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _pickDateRange,
                child: const SizedBox(
                  width: 48,
                  height: 48,
                  child: Icon(
                    Icons.calendar_month_rounded,
                    color: _blue,
                    size: 22,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          "Overview · $periodLabel",
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _StatCard(
                title: "Completed",
                value: "$completedCount",
                accent: const Color(0xFF16A34A),
                onTap: () => _open(
                  Navigator.pushNamed(context, "/history"),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _StatCard(
                title: "Overdue",
                value: "${recent.overdueSchedules}",
                accent: const Color(0xFFEF4444),
                onTap: () => _open(
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const ScheduleAlertsScreen(
                        filter: ScheduleAlertFilter.overdue,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: _StatCard(
                title: "Due soon",
                value: "${recent.dueSoonSchedulesCount}",
                accent: const Color(0xFFF59E0B),
                onTap: () => _open(
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const ScheduleAlertsScreen(
                        filter: ScheduleAlertFilter.dueSoon,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _StatCard(
                title: "Scheduled",
                value: "${scheduledInRange.length}",
                accent: _blue,
                onTap: () => _open(
                  Navigator.pushNamed(context, "/schedule"),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 22),
        const Text(
          "Completed maintenance",
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w800,
            color: _ink,
          ),
        ),
        const SizedBox(height: 8),
        if (completed.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _border),
            ),
            child: Text(
              "No completed maintenance for $periodLabel yet.",
              style: const TextStyle(
                color: _muted,
                fontWeight: FontWeight.w600,
                fontSize: 13.5,
              ),
            ),
          )
        else
          ...completed.take(12).map((r) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Material(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => showMaintenanceRecordSheet(context, r),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: _border),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: const Color(0xFFDCFCE7),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(
                            Icons.check_rounded,
                            color: Color(0xFF16A34A),
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                r.equipmentName ?? "Equipment",
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13.5,
                                  color: _ink,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                [
                                  if (r.status.trim().isNotEmpty) r.status,
                                  if ((r.room ?? "").trim().isNotEmpty) r.room!,
                                ].join(" · "),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: _muted,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Text(
                          DateFormat("MMM d").format(r.date.toLocal()),
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: _muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }),
        if (recent.overdueSchedules > 0) ...[
          const SizedBox(height: 18),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFFEF2F2),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFFECACA)),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.warning_amber_rounded,
                  color: Color(0xFFEF4444),
                  size: 22,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    "${recent.overdueSchedules} overdue maintenance schedule${recent.overdueSchedules == 1 ? '' : 's'} need attention.",
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF991B1B),
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Compact home-card version of the summary module.
class SummaryReportHomeSection extends StatelessWidget {
  final MaintenanceRecent recent;
  final VoidCallback onOpenModule;
  final Future<void> Function(Future<dynamic> nav)? pushAndKeepSearchClosed;

  const SummaryReportHomeSection({
    super.key,
    required this.recent,
    required this.onOpenModule,
    this.pushAndKeepSearchClosed,
  });

  static const _ink = Color(0xFF0F172A);
  static const _muted = Color(0xFF64748B);
  static const _blue = Color(0xFF0025CC);
  static const _border = Color(0xFFE5E7EB);

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final weekStart = DateTime(now.year, now.month, now.day)
        .subtract(const Duration(days: 6));
    final weekEnd =
        DateTime(now.year, now.month, now.day).add(const Duration(days: 1));
    final completedThisWeek = recent.recentHistory.where((r) {
      final d = DateTime(r.date.year, r.date.month, r.date.day);
      return !d.isBefore(weekStart) && d.isBefore(weekEnd);
    }).length;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  "Summary report",
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: _ink,
                    letterSpacing: -0.3,
                  ),
                ),
              ),
              TextButton(
                onPressed: onOpenModule,
                style: TextButton.styleFrom(
                  foregroundColor: _blue,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text(
                  "View all",
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          const Text(
            "This week’s maintenance schedule",
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: _muted,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _MiniStat(
                  label: "Completed",
                  value: "$completedThisWeek",
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MiniStat(
                  label: "Overdue",
                  value: "${recent.overdueSchedules}",
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _MiniStat(
                  label: "Due soon",
                  value: "${recent.dueSoonSchedulesCount}",
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Material(
            color: const Color(0xFFF8FAFC),
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onOpenModule,
              child: Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: _border),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.insights_rounded, color: _blue, size: 20),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        "Open summary · Today, week, month, year & date range",
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: _ink,
                        ),
                      ),
                    ),
                    Icon(Icons.chevron_right_rounded, color: _muted),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FilterChipButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _FilterChipButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFE5E7EB)),
          ),
          child: Row(
            children: [
              Icon(icon, size: 18, color: const Color(0xFF0025CC)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: Color(0xFF0F172A),
                  ),
                ),
              ),
              const Icon(
                Icons.keyboard_arrow_down_rounded,
                color: Color(0xFF94A3B8),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatCard extends StatelessWidget {
  final String title;
  final String value;
  final Color accent;
  final VoidCallback onTap;

  const _StatCard({
    required this.title,
    required this.value,
    required this.accent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFE5E7EB)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: accent,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                value,
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0F172A),
                  letterSpacing: -0.6,
                  height: 1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniStat extends StatelessWidget {
  final String label;
  final String value;

  const _MiniStat({
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE5E7EB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: Color(0xFF0F172A),
              height: 1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: Color(0xFF64748B),
            ),
          ),
        ],
      ),
    );
  }
}
