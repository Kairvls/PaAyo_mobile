import 'dart:math' as math;

import 'package:flutter/material.dart';

class AnchoredDropdownOption<T> {
  final T value;
  final String label;

  const AnchoredDropdownOption({
    required this.value,
    required this.label,
  });
}

/// Reusable dropdown that always opens *below* (never covering) its trigger
/// field and caps visible items to [maxVisibleItems] (default 5) with smooth
/// internal scrolling for longer lists.
class AnchoredDropdown<T> extends StatefulWidget {
  final T value;
  final List<AnchoredDropdownOption<T>> options;
  final ValueChanged<T> onChanged;
  final IconData? icon;
  final String? placeholder;
  final String? labelText;
  final bool active;
  final bool enabled;
  final bool hasError;
  final double height;
  final double? minMenuWidth;
  final int maxVisibleItems;
  final Color accentColor;

  const AnchoredDropdown({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.icon,
    this.placeholder,
    this.labelText,
    this.active = false,
    this.enabled = true,
    this.hasError = false,
    this.height = 44,
    this.minMenuWidth,
    this.maxVisibleItems = 5,
    this.accentColor = const Color(0xFF0025CC),
  });

  @override
  State<AnchoredDropdown<T>> createState() => _AnchoredDropdownState<T>();
}

class _AnchoredDropdownState<T> extends State<AnchoredDropdown<T>> {
  static const _itemHeight = 44.0;
  static const _menuVerticalPad = 6.0;

  final GlobalKey _triggerKey = GlobalKey();
  bool _isOpen = false;

  String get _selectedLabel {
    for (final opt in widget.options) {
      if (opt.value == widget.value) return opt.label;
    }
    return widget.placeholder ?? "";
  }

  bool get _hasSelection => widget.options.any((opt) => opt.value == widget.value);

  Future<void> _openMenu() async {
    if (!widget.enabled || widget.options.isEmpty) return;

    final renderBox =
        _triggerKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox == null || !renderBox.hasSize) return;

    final offset = renderBox.localToGlobal(Offset.zero);
    final size = renderBox.size;
    final media = MediaQuery.of(context);
    final screen = media.size;
    final topPad = media.padding.top + 8;
    final bottomPad = media.padding.bottom + 12;

    final visibleCount = math.min(widget.options.length, widget.maxVisibleItems);
    final menuHeight = visibleCount * _itemHeight + _menuVerticalPad * 2;

    final spaceBelow = screen.height - (offset.dy + size.height) - bottomPad - 6;
    final spaceAbove = offset.dy - topPad - 6;
    final openBelow = spaceBelow >= menuHeight || spaceBelow >= spaceAbove;
    final clampedHeight = math.min(
      menuHeight,
      math.max(_itemHeight + _menuVerticalPad * 2, openBelow ? spaceBelow : spaceAbove),
    );

    final top = openBelow
        ? offset.dy + size.height + 6
        : math.max(topPad, offset.dy - clampedHeight - 6);

    final desiredWidth = math.max(size.width, widget.minMenuWidth ?? 0);
    final maxAllowedWidth = screen.width - 24;
    final menuWidth = math.min(desiredWidth, maxAllowedWidth);
    final left = offset.dx.clamp(12.0, screen.width - menuWidth - 12.0);

    setState(() => _isOpen = true);

    final picked = await showGeneralDialog<_PickedResult<T>>(
      context: context,
      barrierDismissible: true,
      barrierLabel: "Close dropdown",
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 120),
      pageBuilder: (dialogContext, _, __) {
        final scrollable = widget.options.length > widget.maxVisibleItems;
        return Stack(
          children: [
            Positioned(
              left: left,
              top: top,
              width: menuWidth,
              child: Material(
                color: Colors.white,
                elevation: 0,
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  height: clampedHeight,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFE5E7EB)),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.10),
                        blurRadius: 20,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(13),
                    child: Scrollbar(
                      thumbVisibility: scrollable,
                      child: ListView.builder(
                        padding: const EdgeInsets.symmetric(
                          vertical: _menuVerticalPad,
                        ),
                        shrinkWrap: true,
                        physics: scrollable
                            ? const ClampingScrollPhysics()
                            : const NeverScrollableScrollPhysics(),
                        itemCount: widget.options.length,
                        itemExtent: _itemHeight,
                        itemBuilder: (ctx, i) {
                          final opt = widget.options[i];
                          final selected = opt.value == widget.value;
                          return InkWell(
                            onTap: () => Navigator.of(dialogContext).pop(
                              _PickedResult<T>(opt.value),
                            ),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                              ),
                              color: selected
                                  ? const Color(0xFFF0F4FF)
                                  : Colors.transparent,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      opt.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: selected
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                        color: selected
                                            ? widget.accentColor
                                            : const Color(0xFF111827),
                                      ),
                                    ),
                                  ),
                                  if (selected) ...[
                                    const SizedBox(width: 8),
                                    Icon(
                                      Icons.check_rounded,
                                      size: 16,
                                      color: widget.accentColor,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
      transitionBuilder: (context, anim, _, child) {
        return FadeTransition(
          opacity: CurvedAnimation(parent: anim, curve: Curves.easeOut),
          child: child,
        );
      },
    );

    if (mounted) {
      setState(() => _isOpen = false);
      if (picked != null) {
        widget.onChanged(picked.value);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isFormField = widget.labelText != null;
    final active = widget.active;
    final borderColor = widget.hasError
        ? const Color(0xFFDC2626)
        : _isOpen
            ? widget.accentColor
            : active
                ? const Color(0xFFBFDBFE)
                : const Color(0xFFE5E7EB);

    final bgColor = !widget.enabled
        ? const Color(0xFFF8FAFC)
        : isFormField
            ? Colors.white
            : active
                ? const Color(0xFFF0F4FF)
                : Colors.white;

    final fgColor = !widget.enabled
        ? const Color(0xFF94A3B8)
        : !_hasSelection
            ? const Color(0xFF9CA3AF)
            : active && !isFormField
                ? widget.accentColor
                : const Color(0xFF111827);

    final iconColor = !widget.enabled
        ? const Color(0xFF94A3B8)
        : active && !isFormField
            ? widget.accentColor
            : const Color(0xFF6B7280);

    final trigger = InkWell(
      key: _triggerKey,
      onTap: widget.enabled ? _openMenu : null,
      borderRadius: BorderRadius.circular(isFormField ? 12 : 14),
      child: Container(
        height: widget.height,
        padding: EdgeInsets.symmetric(horizontal: isFormField ? 14 : 10),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(isFormField ? 12 : 14),
          border: Border.all(
            color: borderColor,
            width: _isOpen ? 1.4 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.max,
          children: [
            if (widget.icon != null) ...[
              Icon(widget.icon, size: 16, color: iconColor),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Text(
                _selectedLabel,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: isFormField ? 14.5 : 12.5,
                  fontWeight:
                      _hasSelection ? FontWeight.w600 : FontWeight.w500,
                  color: fgColor,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              _isOpen
                  ? Icons.keyboard_arrow_up_rounded
                  : Icons.keyboard_arrow_down_rounded,
              size: 18,
              color: iconColor,
            ),
          ],
        ),
      ),
    );

    if (!isFormField) return trigger;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.labelText!,
          style: const TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: Color(0xFF64748B),
          ),
        ),
        const SizedBox(height: 6),
        trigger,
      ],
    );
  }
}

class _PickedResult<T> {
  final T value;
  const _PickedResult(this.value);
}
