import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:prism_mobile/models/borrowing.dart';
import 'package:prism_mobile/services/role_session.dart';
import 'package:prism_mobile/widgets/auth_gate.dart';

void main() {
  test('BorrowUpcomingReservation.fromJson parses schedule windows', () {
    final res = BorrowUpcomingReservation.fromJson({
      'equipment': 'Monoblock Chair',
      'qty': 20,
      'status': 'Ready for Pickup',
      'window': 'Dec 18, 9:00 AM → Dec 18, 5:00 PM',
    });

    expect(res.equipment, 'Monoblock Chair');
    expect(res.qty, 20);
    expect(res.status, 'Ready for Pickup');
    expect(res.window, 'Dec 18, 9:00 AM → Dec 18, 5:00 PM');
  });

  test('BorrowSlip.fromJson parses release accountability and read-only penalties',
      () {
    final slip = BorrowSlip.fromJson({
      'slip_no': 'BRW-2026-0099',
      'status': 'Overdue',
      'status_label': 'Overdue — return ASAP',
      'released_at': 'Dec 15, 2026 9:30 AM',
      'released_by_name': 'Maria Santos',
      'days_overdue': 3,
      'estimated_late_fee': 150.0,
      'late_fee_per_day': 50.0,
      'damage_fee': 0.0,
      'items': [
        {
          'equipment_id': 10,
          'name': 'Projector',
          'qty': 1,
          'asset_tag': 'PRJ-001',
          'return_condition': null,
        },
      ],
    });

    expect(slip.isOverdue, isTrue);
    expect(slip.releasedAt, 'Dec 15, 2026 9:30 AM');
    expect(slip.releasedByName, 'Maria Santos');
    expect(slip.daysOverdue, 3);
    expect(slip.effectiveLateFee, 150.0);
    expect(slip.effectiveTotalFee, 150.0);
    expect(slip.hasPenalties, isTrue);

    final returned = BorrowSlip.fromJson({
      'slip_no': 'BRW-2026-0098',
      'status': 'Returned',
      'actual_return_at': 'Dec 17, 2026 2:00 PM',
      'late_days': 2,
      'late_fee': 100.0,
      'damage_fee': 500.0,
      'total_fee': 600.0,
      'fee_status': 'Paid',
      'fee_or_number': 'OR-2026-441',
      'items': [
        {
          'equipment_id': 11,
          'name': 'Speaker',
          'qty': 1,
          'return_condition': 'Damaged',
          'late_fee': 100.0,
          'damage_fee': 500.0,
        },
      ],
    });

    expect(returned.actualReturnAt, 'Dec 17, 2026 2:00 PM');
    expect(returned.lateFee, 100.0);
    expect(returned.damageFee, 500.0);
    expect(returned.totalFee, 600.0);
    expect(returned.feeStatus, 'Paid');
    expect(returned.feeOrNumber, 'OR-2026-441');
    expect(returned.items.single.returnCondition, 'Damaged');
  });

  test('BorrowCaution.fromJson parses accrued late fees and unpaid balance', () {
    final caution = BorrowCaution.fromJson({
      'overdue': 1,
      'open': 1,
      'late_fee_per_day': 50.0,
      'total_accrued_late_fee': 100.0,
      'total_unpaid_fees': 250.0,
      'overdue_items': [
        {
          'name': 'HDMI Cable',
          'asset_tag': 'CAB-004',
          'qty': 1,
          'days': 2,
          'days_label': '2 days overdue',
          'estimated_late_fee': 100.0,
        },
      ],
      'borrowed_items': const [],
    });

    expect(caution.lateFeePerDay, 50.0);
    expect(caution.totalAccruedLateFee, 100.0);
    expect(caution.totalUnpaidFees, 250.0);
    expect(caution.overdueItems.single.estimatedLateFee, 100.0);
  });

  test('AdminBorrowSlip.fromJson parses release and overdue penalty fields', () {
    final slip = AdminBorrowSlip.fromJson({
      'slip_no': 'BRW-2026-0100',
      'status': 'Overdue',
      'status_label': 'Overdue',
      'borrower_name': 'Juan Dela Cruz',
      'borrower_employee_id': 'EMP-101',
      'released_at': 'Dec 14, 2026 10:00 AM',
      'released_by_name': 'Admin User',
      'days_overdue': 2,
      'estimated_late_fee': 200.0,
      'late_fee_per_day': 50.0,
      'lines': const [],
      'released_units': [
        {
          'equipment_id': 5,
          'asset_tag': 'CHR-001',
          'name': 'Monoblock Chair',
        },
      ],
    });

    expect(slip.releasedAt, 'Dec 14, 2026 10:00 AM');
    expect(slip.releasedByName, 'Admin User');
    expect(slip.daysOverdue, 2);
    expect(slip.estimatedLateFee, 200.0);
    expect(slip.releasedUnits.single.assetTag, 'CHR-001');
  });

  testWidgets('AuthGate blocks Maintenance-only users from admin routes',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AuthGate(
          requireAdminRole: true,
          sessionReader: () async => (
            token: 'valid-token',
            roleIds: {RoleSession.maintenanceRoleId},
          ),
          child: const Scaffold(body: Text('Admin Borrowing Queue')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Access Restricted'), findsOneWidget);
    expect(find.text('Admin Borrowing Queue'), findsNothing);
  });

  testWidgets('AuthGate allows System Administrators on admin routes',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AuthGate(
          requireAdminRole: true,
          sessionReader: () async => (
            token: 'valid-token',
            roleIds: {RoleSession.adminRoleId},
          ),
          child: const Scaffold(body: Text('Admin Borrowing Queue')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Admin Borrowing Queue'), findsOneWidget);
    expect(find.text('Access Restricted'), findsNothing);
  });

  test('buildPartialReturnSummary includes only scanned units and keeps unscanned out',
      () {
    final released = [
      AdminReleasedUnit(equipmentId: 201, assetTag: 'CHR-01', name: 'Chair'),
      AdminReleasedUnit(equipmentId: 202, assetTag: 'CHR-02', name: 'Chair'),
      AdminReleasedUnit(equipmentId: 203, assetTag: 'CHR-03', name: 'Chair'),
    ];

    final partial = buildPartialReturnSummary(
      releasedUnits: released,
      scannedResults: {
        201: (status: 'good', remarks: null),
        203: (status: 'damaged', remarks: 'Scratched seat'),
      },
    );

    expect(partial.length, 2);
    expect(partial[0].equipmentId, 201);
    expect(partial[0].returnStatus, 'good');
    expect(partial[1].equipmentId, 203);
    expect(partial[1].returnStatus, 'damaged');
    expect(partial[1].returnRemarks, 'Scratched seat');
  });
}
