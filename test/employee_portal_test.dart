import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:prism_mobile/models/borrowing.dart';
import 'package:prism_mobile/screens/home/home_screen.dart';
import 'package:prism_mobile/screens/portal/employee_portal_screen.dart';

void main() {
  testWidgets('HomeScreen shows merged Report & Borrow slide and Maintenance slide',
      (tester) async {
    tester.view.physicalSize = const Size(500, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(const MaterialApp(home: HomeScreen()));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('REPORT & BORROW'), findsOneWidget);
    expect(find.text('Continue with PIN'), findsOneWidget);

    await tester.pumpWidget(
      const MaterialApp(
        home: HomeScreen(
          key: ValueKey('maintenance'),
          initialPage: HomeScreen.maintenancePage,
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('MAINTENANCE'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
  });

  testWidgets('EmployeePortalScreen auto-fills remembered Employee ID',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'portal_remember_employee_id': true,
      'portal_saved_employee_id': 'EMP-2026',
    });

    await tester.pumpWidget(const MaterialApp(home: EmployeePortalScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Report or borrow'), findsOneWidget);
    expect(find.text('Remember Employee ID'), findsOneWidget);
    expect(find.text('EMP-2026'), findsOneWidget);

    final checkbox = tester.widget<Checkbox>(find.byType(Checkbox));
    expect(checkbox.value, isTrue);
  });

  testWidgets('Unchecking Remember Employee ID clears saved ID',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'portal_remember_employee_id': true,
      'portal_saved_employee_id': 'EMP-2026',
    });

    await tester.pumpWidget(const MaterialApp(home: EmployeePortalScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Remember Employee ID'));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('portal_remember_employee_id'), isFalse);
    expect(prefs.getString('portal_saved_employee_id'), isNull);
  });

  test('BorrowSlip.fromJson parses editable Pending fields and item IDs', () {
    final slip = BorrowSlip.fromJson({
      'slip_no': 'BRW-2026-0012',
      'status': 'Pending',
      'status_label': 'Pending',
      'borrow_from': 'Dec 11, 2026 9:00 AM',
      'borrow_from_iso': '2026-12-11T09:00:00',
      'expected_return': 'Dec 12, 2026 5:00 PM',
      'expected_return_iso': '2026-12-12T17:00:00',
      'location': 'Room 304',
      'purpose': 'Capstone presentation',
      'items': [
        {
          'equipment_id': 42,
          'name': 'Epson Projector',
          'qty': 2,
          'asset_tag': 'STI-PRJ-04',
          'room': 'MIS Storage',
        },
      ],
    });

    expect(slip.isPending, isTrue);
    expect(slip.canEdit, isTrue);
    expect(slip.canCancel, isTrue);
    expect(slip.borrowFromIso, '2026-12-11T09:00:00');
    expect(slip.expectedReturnIso, '2026-12-12T17:00:00');
    expect(slip.location, 'Room 304');
    expect(slip.purpose, 'Capstone presentation');
    expect(slip.items.single.equipmentId, 42);
    expect(slip.items.single.qty, 2);

    final approved = BorrowSlip.fromJson({
      'slip_no': 'BRW-2026-0013',
      'status': 'Ready for Pickup',
      'items': const [],
    });
    expect(approved.isPending, isFalse);
    expect(approved.canEdit, isFalse);
    expect(approved.canCancel, isFalse);
  });

  test('BorrowSetSelection groups room units and computes maxSelectable', () {
    final set = BorrowSetSelection(
      groupKey: BorrowSetSelection.keyFor(10, 'Monoblock Chair'),
      name: 'Monoblock Chair',
      roomId: 10,
      room: 'Room 304',
      units: const [
        BorrowCatalogItem(
          id: 1,
          name: 'Monoblock Chair',
          room: 'Room 304',
          roomId: 10,
          assetTag: 'CHR-01',
          tracking: 'Individual',
          stock: 1,
          available: 1,
          pending: 0,
        ),
        BorrowCatalogItem(
          id: 2,
          name: 'Monoblock Chair',
          room: 'Room 304',
          roomId: 10,
          assetTag: 'CHR-02',
          tracking: 'Individual',
          stock: 1,
          available: 1,
          pending: 0,
        ),
        BorrowCatalogItem(
          id: 3,
          name: 'Monoblock Chair',
          room: 'Room 304',
          roomId: 10,
          assetTag: 'CHR-03',
          tracking: 'Individual',
          stock: 1,
          available: 1,
          pending: 0,
        ),
      ],
    );

    expect(set.groupKey, '10_monoblock chair');
    expect(set.maxSelectable, 3);
  });

  test('buildFinalReturnSummary reveals unscanned released units as missing', () {
    final released = [
      AdminReleasedUnit(equipmentId: 101, assetTag: 'EQ-01', name: 'Chair'),
      AdminReleasedUnit(equipmentId: 102, assetTag: 'EQ-02', name: 'Chair'),
      AdminReleasedUnit(equipmentId: 103, assetTag: 'EQ-03', name: 'Chair'),
    ];

    final summary = buildFinalReturnSummary(
      releasedUnits: released,
      scannedResults: {
        101: (status: 'good', remarks: null),
        102: (status: 'damaged', remarks: 'Cracked leg'),
      },
    );

    expect(summary[0].returnStatus, 'good');
    expect(summary[1].returnStatus, 'damaged');
    expect(summary[1].returnRemarks, 'Cracked leg');
    expect(summary[2].returnStatus, 'missing');
  });
}
