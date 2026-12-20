import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:security_agent/main.dart';
import 'package:security_agent/src/alerts.dart';
import 'package:security_agent/src/checks/check.dart';
import 'package:security_agent/src/monitor_controller.dart';
import 'package:security_agent/src/settings.dart';
import 'package:security_agent/src/ui/dashboard_page.dart';

import 'support/fake_check.dart';

const _testSettings = MonitorSettings(
  intervalSeconds: 3600,
  confirmations: 1,
  alertsEnabled: false,
);

MonitorController _pumpReady(
  List<SecurityCheck> checks, {
  MonitorSettings settings = _testSettings,
}) {
  return MonitorController(
    checks: checks,
    settings: settings,
    store: MemorySettingsStore(settings),
    alerts: AlertDispatcher(settings),
  );
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  testWidgets('dashboard renders checks and reports a confirmed outage', (
    tester,
  ) async {
    final wifi = FakeCheck('wifi', 'Wi-Fi');
    final camera = FakeCheck('camera', 'Camera');
    final controller = _pumpReady([wifi, camera]);

    await tester.pumpWidget(
      SecurityAgentApp(home: DashboardPage(controller: controller)),
    );
    await _settle(tester);

    expect(find.text('Security Agent'), findsOneWidget);
    expect(find.text('Wi-Fi'), findsOneWidget);
    expect(find.text('Camera'), findsOneWidget);
    expect(find.text('All systems online'), findsOneWidget);

    wifi.state = CheckState.offline;
    wifi.detail = 'Not connected · en1';
    await tester.tap(find.byTooltip('Check now'));
    await _settle(tester);

    expect(find.text('Attention required'), findsOneWidget);
    expect(find.textContaining('Wi-Fi: online'), findsOneWidget);
    expect(find.text('Not connected · en1'), findsNWidgets(2)); // card + timeline
    expect(find.text('ONLINE'), findsNWidgets(2)); // camera pill + "ONLINE" stat
    expect(find.text('OFFLINE'), findsNWidgets(2)); // wifi card + summary pill

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('settings dialog saves the webhook URL', (tester) async {
    final wifi = FakeCheck('wifi', 'Wi-Fi');
    final controller = _pumpReady([wifi]);

    await tester.pumpWidget(
      SecurityAgentApp(home: DashboardPage(controller: controller)),
    );
    await _settle(tester);

    await tester.tap(find.byTooltip('Settings'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Monitoring settings'), findsOneWidget);
    expect(find.text('60 minutes'), findsOneWidget); // 3600 s snaps to a preset

    await tester.enterText(
      find.byType(TextField),
      'https://example.test/security-hook',
    );
    await tester.tap(find.text('Save'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(controller.settings.webhookUrl, 'https://example.test/security-hook');
    expect(find.text('Settings saved'), findsOneWidget);

    // Let the snack bar expire, then tear the tree down cleanly.
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });

  testWidgets('paused state is shown in the UI', (tester) async {
    final wifi = FakeCheck('wifi', 'Wi-Fi');
    final controller = _pumpReady([wifi]);

    await tester.pumpWidget(
      SecurityAgentApp(home: DashboardPage(controller: controller)),
    );
    await _settle(tester);
    expect(find.text('PAUSED'), findsNothing);

    await tester.tap(find.byTooltip('Pause monitoring'));
    await _settle(tester);
    expect(find.text('PAUSED'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    controller.dispose();
  });
}
