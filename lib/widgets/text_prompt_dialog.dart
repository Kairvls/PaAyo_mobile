import 'package:flutter/material.dart';

/// Shows a single-field text input dialog whose [TextEditingController] is
/// owned by an internal [StatefulWidget], unfocused before [Navigator.pop],
/// and disposed only after the dialog exit animation completes.
Future<String?> showTextPromptDialog({
  required BuildContext context,
  required String title,
  required String hintText,
  required String confirmLabel,
  String cancelLabel = "Cancel",
  String initialValue = "",
  TextCapitalization textCapitalization = TextCapitalization.characters,
  Color confirmColor = const Color(0xFF0025CC),
  Color titleColor = const Color(0xFF0F172A),
}) {
  return showDialog<String>(
    context: context,
    builder: (_) => _TextPromptDialog(
      title: title,
      hintText: hintText,
      confirmLabel: confirmLabel,
      cancelLabel: cancelLabel,
      initialValue: initialValue,
      textCapitalization: textCapitalization,
      confirmColor: confirmColor,
      titleColor: titleColor,
    ),
  );
}

class _TextPromptDialog extends StatefulWidget {
  final String title;
  final String hintText;
  final String confirmLabel;
  final String cancelLabel;
  final String initialValue;
  final TextCapitalization textCapitalization;
  final Color confirmColor;
  final Color titleColor;

  const _TextPromptDialog({
    required this.title,
    required this.hintText,
    required this.confirmLabel,
    required this.cancelLabel,
    required this.initialValue,
    required this.textCapitalization,
    required this.confirmColor,
    required this.titleColor,
  });

  @override
  State<_TextPromptDialog> createState() => _TextPromptDialogState();
}

class _TextPromptDialogState extends State<_TextPromptDialog> {
  late final TextEditingController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.initialValue);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _close([String? result]) {
    FocusManager.instance.primaryFocus?.unfocus();
    Navigator.of(context).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      title: Text(
        widget.title,
        style: TextStyle(
          fontSize: 16.5,
          fontWeight: FontWeight.w800,
          color: widget.titleColor,
        ),
      ),
      content: TextField(
        controller: _ctrl,
        autofocus: true,
        textCapitalization: widget.textCapitalization,
        textInputAction: TextInputAction.done,
        onSubmitted: (v) => _close(v.trim()),
        decoration: InputDecoration(
          hintText: widget.hintText,
          filled: true,
          fillColor: const Color(0xFFF8FAFC),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _close(),
          child: Text(widget.cancelLabel),
        ),
        FilledButton(
          onPressed: () => _close(_ctrl.text.trim()),
          style: FilledButton.styleFrom(backgroundColor: widget.confirmColor),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}
