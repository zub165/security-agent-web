// Live integration check against a real MQTT broker. Skipped unless
// LIVE_MQTT_HOST is set, e.g.:
//
//   LIVE_MQTT_HOST=127.0.0.1 LIVE_MQTT_PORT=18830 flutter test test/mqtt_live_test.dart
//
// The broker must allow anonymous connections. Nothing is sent to a broker
// unless the environment variable is present.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:security_agent/src/checks/check.dart';
import 'package:security_agent/src/mqtt/mqtt_bridge.dart';
import 'package:security_agent/src/settings.dart';

CheckResult _result(String id, String label, CheckState state, String detail) {
  return CheckResult(
    id: id,
    label: label,
    state: state,
    checkedAt: DateTime.now(),
    detail: detail,
  );
}

void main() {
  final host = Platform.environment['LIVE_MQTT_HOST'];
  final port = int.tryParse(Platform.environment['LIVE_MQTT_PORT'] ?? '') ?? 1883;

  group(
    'live MQTT broker',
    () {
      test('connect, publish discovery + state, then disconnect cleanly',
          () async {
        final bridge = MqttBridge(labels: const {'wifi': 'Wi-Fi', 'camera': 'Camera'});
        final settings = MonitorSettings(
          intervalSeconds: 3600,
          mqttEnabled: true,
          mqttHost: host!,
          mqttPort: port,
          mqttNodeId: 'live_agent',
        );
        await bridge.configure(settings);
        expect(bridge.status, MqttStatus.connected, reason: bridge.error);

        bridge.publishSnapshot({
          'wifi': _result('wifi', 'Wi-Fi', CheckState.online, 'HomeNet · en1'),
          'camera': _result('camera', 'Camera', CheckState.offline, 'No camera detected'),
        });
        await Future<void>.delayed(const Duration(milliseconds: 600));

        await bridge.dispose();
        expect(bridge.status, MqttStatus.disabled);
      });

      test('an unreachable broker ends in the error state', () async {
        final bridge = MqttBridge(labels: const {'wifi': 'Wi-Fi'});
        final settings = MonitorSettings(
          intervalSeconds: 3600,
          mqttEnabled: true,
          mqttHost: host!,
          mqttPort: 18839,
          mqttNodeId: 'live_bad',
        );
        await bridge.configure(settings);
        expect(bridge.status, MqttStatus.error);
        expect(bridge.error, isNotNull);
        await bridge.dispose();
      });
    },
    skip: host == null
        ? 'Set LIVE_MQTT_HOST (and optionally LIVE_MQTT_PORT) to run'
        : false,
  );
}
