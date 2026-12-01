import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_native_splash/flutter_native_splash.dart';

import 'theme/app_theme.dart';

import 'screens/splash/splash_screen.dart';
import 'screens/home/home_screen.dart';
import 'screens/home/maintenance_home_screen.dart';
import 'screens/report/report_screen.dart';
import 'screens/borrow/borrow_screen.dart';
import 'screens/qr/qr_scanner_screen.dart';
import 'screens/equipment/equipment_screen.dart';
import 'screens/history/history_screen.dart';
import 'screens/schedule/schedule_screen.dart';
import 'screens/maintenance/maintenance_screen.dart';
import 'screens/reports/reports_screen.dart';
import 'screens/auth/login_screen.dart';
import 'screens/room_inspection/room_inspections_screen.dart';
import 'screens/semester/semester_inspections_screen.dart';
import 'widgets/auth_gate.dart';
import 'widgets/teacher_flow_switcher.dart';

void main() {
  final widgetsBinding = WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(AppTheme.systemOverlayStyle);
  // Keep native splash up until Flutter splash is ready to crossfade.
  FlutterNativeSplash.preserve(widgetsBinding: widgetsBinding);
  runApp(const PaAyoMobile());
}

class PaAyoMobile extends StatelessWidget {
  const PaAyoMobile({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: "PaAyo",
      theme: AppTheme.lightTheme,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: AppTheme.systemOverlayStyle,
        child: child ?? const SizedBox.shrink(),
      ),
      initialRoute: '/',
      routes: {
        '/': (_) => const SplashScreen(),
        '/home': (_) => const HomeScreen(),
        '/dashboard': (_) => const AuthGate(child: MaintenanceHomeScreen()),
        '/login': (_) => const LoginScreen(),
        '/scanner': (_) => const AuthGate(child: QRScannerScreen()),
        '/equipment': (_) => const AuthGate(child: EquipmentScreen()),
        '/history': (_) => const AuthGate(child: HistoryScreen()),
        '/schedule': (_) => const AuthGate(child: ScheduleScreen()),
        '/maintenance': (_) => const AuthGate(child: MaintenanceScreen()),
        '/room-inspections': (_) =>
            const AuthGate(child: RoomInspectionsScreen()),
        '/reports': (_) => const AuthGate(child: ReportsScreen()),
        '/semester-inspections': (_) =>
            const AuthGate(child: SemesterInspectionsScreen()),
      },
      onGenerateRoute: (settings) {
        final args = settings.arguments;
        final startForm = args is Map && args["startForm"] == true;
        final startVerified = args is Map && args["startVerified"] == true;
        final employeeId = args is Map ? args["employeeId"]?.toString() : null;
        final reporterName =
            args is Map ? args["reporterName"]?.toString() : null;
        final Widget? page = switch (settings.name) {
          '/report' => ReportScreen(
              startVerified: startVerified,
              initialEmployeeId: employeeId,
              initialReporterName: reporterName,
            ),
          '/borrow' => BorrowScreen(startInForm: startForm),
          _ => null,
        };
        if (page == null) return null;

        // Instant swap after PIN verify when crossing modules (no fade lag).
        if (startForm || startVerified) {
          return teacherFlowSwitchRoute(
            page: page,
            forward: settings.name == '/borrow',
            name: settings.name,
          );
        }
        return MaterialPageRoute<void>(
          builder: (_) => page,
          settings: settings,
        );
      },
    );
  }
}
