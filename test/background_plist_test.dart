import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:security_agent/src/macos_background_io.dart';
import 'package:security_agent/src/mqtt/mqtt_client_transport.dart';
import 'package:security_agent/src/mqtt/mqtt_transport.dart';

void main() {
  group('buildBackgroundAgentPlist', () {
    final plist = buildBackgroundAgentPlist(
      scriptPath: '/Users/me/Library/Application Support/Security Agent/background_monitor.sh',
      logPath: '/Users/me/Library/Application Support/Security Agent/state/launchd.log',
      intervalSeconds: 15,
      confirmations: 3,
      alertsEnabled: true,
      webhookUrl: 'https://hooks.example.test/notify?a=1&b=2',
    );

    test('runs the bundled script with the configured flags', () {
      expect(plist, contains('<key>Label</key>'));
      expect(plist, contains('<string>$backgroundAgentLabel</string>'));
      expect(plist, contains('<string>/bin/bash</string>'));
      expect(plist, contains('background_monitor.sh</string>'));
      expect(plist, contains('<string>--interval</string>\n    <string>15</string>'));
      expect(
        plist,
        contains('<string>--confirmations</string>\n    <string>3</string>'),
      );
      expect(plist, contains('<string>--alerts</string>\n    <string>1</string>'));
      expect(plist, contains('<string>--webhook</string>'));
    });

    test('escapes XML special characters in the webhook URL', () {
      expect(plist, contains('https://hooks.example.test/notify?a=1&amp;b=2'));
      expect(plist, isNot(contains('a=1&b=2')));
    });

    test('omits the webhook flag when the URL is empty', () {
      final noWebhook = buildBackgroundAgentPlist(
        scriptPath: '/tmp/script.sh',
        logPath: '/tmp/log.txt',
        intervalSeconds: 10,
        confirmations: 2,
        alertsEnabled: false,
        webhookUrl: '   ',
      );
      expect(noWebhook, isNot(contains('--webhook')));
      expect(noWebhook, contains('<string>--alerts</string>\n    <string>0</string>'));
    });

    test('schedules the poll interval and keeps launchd from slowing it', () {
      expect(plist, contains('<key>StartInterval</key>\n  <integer>15</integer>'));
      expect(plist, contains('<key>ThrottleInterval</key>\n  <integer>15</integer>'));
      expect(plist, contains('<key>RunAtLoad</key>\n  <true/>'));
    });

    test('clamps out-of-range values', () {
      final clamped = buildBackgroundAgentPlist(
        scriptPath: '/tmp/script.sh',
        logPath: '/tmp/log.txt',
        intervalSeconds: 0,
        confirmations: 99,
        alertsEnabled: true,
        webhookUrl: '',
      );
      expect(clamped, contains('<integer>2</integer>'));
      expect(clamped, contains('<string>--confirmations</string>\n    <string>10</string>'));
      expect(
        buildBackgroundAgentPlist(
          scriptPath: '/tmp/s.sh',
          logPath: '/tmp/l.txt',
          intervalSeconds: 99999,
          confirmations: 0,
          alertsEnabled: true,
          webhookUrl: '',
        ),
        contains('<integer>3600</integer>'),
      );
    });

    test('is accepted by plutil', () {
      final dir = Directory.systemTemp.createTempSync('agent_plist_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final file = File('${dir.path}/agent.plist')..writeAsStringSync(plist);
      final result = Process.runSync('plutil', ['-lint', file.path]);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    }, skip: !Platform.isMacOS);
  });

  group('MqttOptions / transport contract', () {
    test('ClientMqttTransport exposes the MqttTransport interface', () {
      final transport = ClientMqttTransport();
      expect(transport, isA<MqttTransport>());
      expect(transport.isConnected, isFalse);
      // Publishing while disconnected is a silent no-op.
      transport.publish('a/b', 'online');
      expect(transport.lastError, isNull);
    });
  });
}
