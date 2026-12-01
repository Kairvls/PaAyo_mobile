import 'package:flutter/material.dart';

/// Report / Borrow PIN-gate flow selection (in-place — no route rebuild on swipe).
enum TeacherPinFlow { report, borrow }

class TeacherFlowGateShell extends StatefulWidget {
  final TeacherPinFlow current;
  /// When false, only blocks during PIN verify / send — never while typing.
  final bool enabled;
  final Color blue;
  final Color ink;
  final Color muted;
  final Color border;
  final ValueChanged<TeacherPinFlow> onFlowChanged;
  final Widget child;

  const TeacherFlowGateShell({
    super.key,
    required this.current,
    required this.onFlowChanged,
    required this.child,
    this.enabled = true,
    this.blue = const Color(0xFF0025CC),
    this.ink = const Color(0xFF0F172A),
    this.muted = const Color(0xFF64748B),
    this.border = const Color(0xFFE5E7EB),
  });

  static String titleFor(TeacherPinFlow flow) {
    return flow == TeacherPinFlow.report
        ? "Report equipment"
        : "Borrow equipment";
  }

  @override
  State<TeacherFlowGateShell> createState() => _TeacherFlowGateShellState();
}

class _TeacherFlowGateShellState extends State<TeacherFlowGateShell> {
  late TeacherPinFlow _flow;
  late final FocusScopeNode _focusScope;
  double _dragDx = 0;
  bool _typing = false;

  @override
  void initState() {
    super.initState();
    _flow = widget.current;
    _focusScope = FocusScopeNode(debugLabel: 'TeacherFlowGateShell');
    _focusScope.addListener(_onFocusChanged);
  }

  @override
  void dispose() {
    _focusScope.removeListener(_onFocusChanged);
    _focusScope.dispose();
    super.dispose();
  }

  void _onFocusChanged() {
    final next = _focusScope.hasFocus;
    if (next == _typing || !mounted) return;
    setState(() => _typing = next);
  }

  @override
  void didUpdateWidget(covariant TeacherFlowGateShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.current != widget.current) {
      _flow = widget.current;
    }
  }

  void _setFlow(TeacherPinFlow next) {
    if (!widget.enabled || next == _flow) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => _flow = next);
    widget.onFlowChanged(next);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!widget.enabled || _typing) return;
    _dragDx += details.delta.dx;
  }

  void _onDragEnd(DragEndDetails details) {
    if (!widget.enabled || _typing) {
      _dragDx = 0;
      return;
    }
    final v = details.primaryVelocity ?? 0;
    // Swipe left → Borrow, swipe right → Report.
    if (v < -280 || _dragDx < -64) {
      _setFlow(TeacherPinFlow.borrow);
    } else if (v > 280 || _dragDx > 64) {
      _setFlow(TeacherPinFlow.report);
    }
    _dragDx = 0;
  }

  @override
  Widget build(BuildContext context) {
    final bottomPad = MediaQuery.paddingOf(context).bottom;
    final page = _flow == TeacherPinFlow.report ? 0 : 1;

    return FocusScope(
      node: _focusScope,
      child: Column(
        children: [
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragUpdate: _typing ? null : _onDragUpdate,
              onHorizontalDragEnd: _typing ? null : _onDragEnd,
              child: widget.child,
            ),
          ),
          // Hide dots / swipe hint while Employee ID or PIN is focused.
          if (!_typing)
            Material(
              color: Colors.white,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: _onDragUpdate,
                onHorizontalDragEnd: _onDragEnd,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(20, 10, 20, 12 + bottomPad),
                  child: Column(
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _dot(index: 0, active: page == 0),
                          const SizedBox(width: 6),
                          _dot(index: 1, active: page == 1),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        "Swipe to switch Report / Borrow",
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: widget.muted.withValues(alpha: 0.9),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _dot({required int index, required bool active}) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _setFlow(
        index == 0 ? TeacherPinFlow.report : TeacherPinFlow.borrow,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          width: active ? 18 : 7,
          height: 7,
          decoration: BoxDecoration(
            color: active ? widget.blue : widget.border,
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
    );
  }
}

/// Instant route swap used only after PIN verify when crossing modules.
Route<T> teacherFlowSwitchRoute<T extends Object?>({
  required Widget page,
  required bool forward,
  String? name,
}) {
  return PageRouteBuilder<T>(
    settings: name != null ? RouteSettings(name: name) : null,
    pageBuilder: (context, animation, secondaryAnimation) => page,
    transitionDuration: Duration.zero,
    reverseTransitionDuration: Duration.zero,
    transitionsBuilder: (context, animation, secondaryAnimation, child) =>
        child,
  );
}
