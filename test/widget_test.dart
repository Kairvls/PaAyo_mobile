import 'package:flutter_test/flutter_test.dart';

import 'package:prism_mobile/main.dart';
import 'package:prism_mobile/models/equipment.dart';
import 'package:prism_mobile/screens/splash/splash_screen.dart';

void main() {
  testWidgets('PaAyoMobile boots cleanly into SplashScreen',
      (WidgetTester tester) async {
    await tester.pumpWidget(const PaAyoMobile());

    expect(find.byType(SplashScreen), findsOneWidget);
  });

  test('MaintenanceRecord.fromJson parses parts, cost, and downtime', () {
    final record = MaintenanceRecord.fromJson({
      'equipment_maintenance_status': 'Resolved',
      'user_full_name': 'Tech One',
      'equipment_maintenance_findings': 'Loose HDMI port',
      'equipment_maintenance_repair_action': 'Replaced cable',
      'equipment_maintenance_parts_used': 'HDMI 2.0 cable',
      'equipment_maintenance_repair_cost': '450.50',
      'equipment_maintenance_downtime_hours': 1.5,
      'equipment_maintenance_created_at': '2026-12-13 10:00:00',
    });

    expect(record.partsUsed, 'HDMI 2.0 cable');
    expect(record.repairCost, 450.50);
    expect(record.downtimeHours, 1.5);
  });
}
