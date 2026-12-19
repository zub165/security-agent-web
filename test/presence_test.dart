import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:security_agent/src/presence/presence.dart';

void main() {
  group('PresenceReading', () {
    test('parses ESP32 JSON and clamps confidence', () {
      final reading = PresenceReading.fromJson(
        'living',
        jsonEncode({
          'state': 'motion',
          'zoneName': 'Living Room',
          'confidence': 1.4,
          'motion': 0.72,
          'rssi': -51,
          'sensorId': 'esp32-01',
          'timestamp': '2026-12-19T12:00:00Z',
        }),
      );

      expect(reading, isNotNull);
      expect(reading!.zoneId, 'living');
      expect(reading.zoneName, 'Living Room');
      expect(reading.state, PresenceState.motion);
      expect(reading.confidence, 1.0);
      expect(reading.motion, 0.72);
      expect(reading.rssi, -51);
    });

    test('accepts occupied and clear aliases', () {
      expect(
        PresenceReading.fromJson('bedroom', '{"state":"occupied"}')!.state,
        PresenceState.present,
      );
      expect(
        PresenceReading.fromJson('bedroom', '{"presence":"0"}')!.state,
        PresenceState.clear,
      );
    });

    test('invalid JSON becomes unknown without crashing', () {
      expect(PresenceReading.fromJson('hallway', 'not json'), isNull);
      expect(
        PresenceReading.fromJson('hallway', '{"state":"garbled"}')!.state,
        PresenceState.unknown,
      );
    });
  });

  group('PresenceController', () {
    test('requires consecutive confirmations before changing state', () {
      final controller = PresenceController(confirmations: 2);
      final now = DateTime.utc(2026, 12, 19);

      controller.accept(
        PresenceReading(
          zoneId: 'living',
          zoneName: 'Living Room',
          state: PresenceState.clear,
          confidence: 0.9,
          checkedAt: now,
        ),
      );
      controller.accept(
        PresenceReading(
          zoneId: 'living',
          zoneName: 'Living Room',
          state: PresenceState.present,
          confidence: 0.8,
          checkedAt: now,
        ),
      );
      expect(controller.readings['living']!.state, PresenceState.clear);

      controller.accept(
        PresenceReading(
          zoneId: 'living',
          zoneName: 'Living Room',
          state: PresenceState.present,
          confidence: 0.9,
          checkedAt: now,
        ),
      );
      expect(controller.readings['living']!.state, PresenceState.present);
    });

    test('unknown sensor failures do not replace confirmed state', () {
      final controller = PresenceController(confirmations: 1);
      final now = DateTime.utc(2026, 12, 19);

      controller.accept(
        PresenceReading(
          zoneId: 'kitchen',
          zoneName: 'Kitchen',
          state: PresenceState.present,
          confidence: 0.9,
          checkedAt: now,
        ),
      );
      controller.accept(
        PresenceReading(
          zoneId: 'kitchen',
          zoneName: 'Kitchen',
          state: PresenceState.unknown,
          confidence: 0,
          checkedAt: now,
        ),
      );

      expect(controller.readings['kitchen']!.state, PresenceState.unknown);
    });
  });
}
