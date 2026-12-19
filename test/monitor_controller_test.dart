import 'package:flutter_test/flutter_test.dart';
import 'package:security_agent/src/alerts.dart';
import 'package:security_agent/src/checks/check.dart';
import 'package:security_agent/src/monitor_controller.dart';
import 'package:security_agent/src/settings.dart';

import 'support/fake_check.dart';

MonitorController buildController(
  List<SecurityCheck> checks, {
  MonitorSettings settings = const MonitorSettings(
    intervalSeconds: 3600,
    confirmations: 2,
  ),
}) {
  return MonitorController(
    checks: checks,
    settings: settings,
    store: MemorySettingsStore(settings),
    alerts: AlertDispatcher(settings),
  );
}

void main() {
  group('MonitorController', () {
    late FakeCheck wifi;
    late MonitorController controller;
    late List<SecurityEvent> alerted;

    setUp(() {
      wifi = FakeCheck('wifi', 'Wi-Fi');
      controller = buildController([wifi]);
      alerted = [];
      controller.onAlert = alerted.add;
    });

    tearDown(() => controller.dispose());

    test('first reading establishes a baseline without an alert', () async {
      await controller.refresh();
      expect(controller.resultFor('wifi')!.state, CheckState.online);
      expect(controller.events, isEmpty);
      expect(alerted, isEmpty);
      expect(controller.overall, CheckState.online);
      expect(controller.polls, 1);
    });

    test('one-off glitch is ignored until confirmed', () async {
      await controller.refresh();
      wifi.state = CheckState.offline;
      wifi.detail = 'Not connected';
      await controller.refresh();
      expect(controller.events, isEmpty, reason: 'needs 2 confirmations');

      wifi.state = CheckState.online;
      await controller.refresh();
      await controller.refresh();
      expect(controller.events, isEmpty);
      expect(alerted, isEmpty);
    });

    test('confirmed outage emits exactly one event and alert', () async {
      await controller.refresh();
      wifi.state = CheckState.offline;
      wifi.detail = 'Not connected · en1';
      await controller.refresh();
      await controller.refresh();

      expect(controller.events, hasLength(1));
      final event = controller.events.first;
      expect(event.from, CheckState.online);
      expect(event.to, CheckState.offline);
      expect(event.detail, 'Not connected · en1');
      expect(event.isRecovery, isFalse);
      expect(alerted, hasLength(1));
      expect(controller.overall, CheckState.offline);
      expect(controller.issueCount, 1);

      // Further offline readings do not repeat the event.
      await controller.refresh();
      expect(controller.events, hasLength(1));
    });

    test('recovery emits a recovery event', () async {
      await controller.refresh();
      wifi.state = CheckState.offline;
      await controller.refresh();
      await controller.refresh();

      wifi.state = CheckState.online;
      await controller.refresh();
      await controller.refresh();

      expect(controller.events, hasLength(2));
      final recovery = controller.events.first;
      expect(recovery.isRecovery, isTrue);
      expect(recovery.from, CheckState.offline);
      expect(recovery.to, CheckState.online);
      expect(controller.overall, CheckState.online);
    });

    test('degraded counts as an issue and alerts', () async {
      await controller.refresh();
      wifi.state = CheckState.degraded;
      await controller.refresh();
      await controller.refresh();
      expect(controller.overall, CheckState.degraded);
      expect(controller.issueCount, 1);
      expect(alerted.single.to, CheckState.degraded);
    });

    test('unknown is shown but never creates an event', () async {
      await controller.refresh();
      wifi.state = CheckState.unknown;
      wifi.detail = 'probe failed';
      await controller.refresh();
      await controller.refresh();
      await controller.refresh();
      expect(controller.resultFor('wifi')!.state, CheckState.unknown);
      expect(controller.events, isEmpty);
      expect(alerted, isEmpty);
    });

    test('a throwing check becomes unknown instead of crashing', () async {
      final c = buildController([ThrowingCheck()]);
      addTearDown(c.dispose);
      await c.refresh();
      expect(c.resultFor('boom')!.state, CheckState.unknown);
      expect(c.resultFor('boom')!.detail, contains('boom'));
      expect(c.overall, CheckState.unknown);
    });

    test('paused controller ignores refresh and resumes polling', () async {
      await controller.refresh();
      controller.togglePaused();
      expect(controller.paused, isTrue);
      await controller.refresh();
      expect(controller.polls, 1);

      controller.togglePaused();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(controller.paused, isFalse);
      expect(controller.polls, 2);
    });

    test('alerts can be disabled while events are still recorded', () async {
      await controller.applySettings(
        controller.settings.copyWith(alertsEnabled: false),
      );
      await controller.refresh();
      wifi.state = CheckState.offline;
      await controller.refresh();
      await controller.refresh();
      expect(controller.events, hasLength(1));
      expect(alerted, isEmpty);
    });

    test('settings persist through the store', () async {
      final store = MemorySettingsStore();
      final c = MonitorController(checks: [wifi], store: store);
      addTearDown(c.dispose);
      await c.applySettings(
        const MonitorSettings(
          intervalSeconds: 30,
          confirmations: 3,
          alertsEnabled: false,
          webhookUrl: 'https://example.test/hook',
        ),
      );
      final saved = await store.load();
      expect(saved.intervalSeconds, 30);
      expect(saved.confirmations, 3);
      expect(saved.alertsEnabled, isFalse);
      expect(saved.webhookUrl, 'https://example.test/hook');
    });

    test('initialize loads stored settings', () async {
      final c = MonitorController(
        checks: [wifi],
        store: MemorySettingsStore(
          const MonitorSettings(intervalSeconds: 45, confirmations: 4),
        ),
      );
      addTearDown(c.dispose);
      await c.initialize();
      expect(c.settings.intervalSeconds, 45);
      expect(c.settings.confirmations, 4);
    });

    test('grantPermission asks checks that need it and refreshes', () async {
      wifi.permissionNeeded = true;
      await controller.refresh();
      expect(controller.needsPermission, isTrue);
      await controller.grantPermission();
      expect(wifi.permissionRequests, 1);
      expect(wifi.permissionNeeded, isFalse);
      expect(controller.needsPermission, isFalse);
      expect(controller.polls, 2);
    });
  });

  group('overall state', () {
    test('offline wins over degraded, degraded over unknown', () async {
      final a = FakeCheck('a', 'A');
      final b = FakeCheck('b', 'B');
      final c = FakeCheck('c', 'C');
      final controller = buildController(
        [a, b, c],
        settings: const MonitorSettings(intervalSeconds: 3600, confirmations: 1),
      );
      addTearDown(controller.dispose);

      b.state = CheckState.degraded;
      c.state = CheckState.unknown;
      await controller.refresh();
      expect(controller.overall, CheckState.degraded);

      a.state = CheckState.offline;
      await controller.refresh();
      expect(controller.overall, CheckState.offline);
      expect(controller.onlineCount, 0);
      expect(controller.issueCount, 2);
    });
  });
}
