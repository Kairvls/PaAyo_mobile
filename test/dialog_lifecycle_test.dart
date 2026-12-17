import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_mobile/widgets/text_prompt_dialog.dart';

void main() {
  testWidgets(
    'showTextPromptDialog cancels cleanly while TextField is focused',
    (tester) async {
      String? result = 'sentinel';

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await showTextPromptDialog(
                    context: context,
                    title: 'Enter asset tag or QR',
                    hintText: 'e.g. CHR-001',
                    confirmLabel: 'Verify',
                    initialValue: 'CHR-001',
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'CHR-009');
      await tester.pump();

      await tester.tap(find.text('Cancel'));
      // Pump mid-transition frames to catch premature controller dispose /
      // InheritedElement._dependents.isEmpty assertions.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();

      expect(result, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'showTextPromptDialog submits trimmed value cleanly without assertions',
    (tester) async {
      String? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await showTextPromptDialog(
                    context: context,
                    title: 'Enter asset tag or QR',
                    hintText: 'e.g. CHR-001',
                    confirmLabel: 'Verify & add',
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '  CHR-042  ');
      await tester.pump();

      await tester.tap(find.text('Verify & add'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();

      expect(result, 'CHR-042');
      expect(tester.takeException(), isNull);
    },
  );
}
