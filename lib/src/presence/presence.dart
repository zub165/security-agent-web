import 'dart:convert';

import 'package:flutter/material.dart';

enum PresenceState { clear, motion, present, unknown }

extension PresenceStateLabels on PresenceState {
  String get label => switch (this) {
    PresenceState.clear => 'clear',
    PresenceState.motion => 'motion',
    PresenceState.present => 'present',
    PresenceState.unknown => 'unknown',
  };

  Color get color => switch (this) {
    PresenceState.clear => const Color(0xFF64748B),
    PresenceState.motion => const Color(0xFFFBBF24),
    PresenceState.present => const Color(0xFF34D399),
    PresenceState.unknown => const Color(0xFF94A3B8),
  };

  IconData get icon => switch (this) {
    PresenceState.clear => Icons.check_circle_outline_rounded,
    PresenceState.motion => Icons.directions_walk_rounded,
    PresenceState.present => Icons.person_rounded,
    PresenceState.unknown => Icons.help_outline_rounded,
  };
}

@immutable
class PresenceReading {
  const PresenceReading({
    required this.zoneId,
    required this.zoneName,
    required this.state,
    required this.confidence,
    required this.checkedAt,
    this.motion = 0,
    this.rssi,
    this.sensorId,
  });

  final String zoneId;
  final String zoneName;
  final PresenceState state;
  final double confidence;
  final DateTime checkedAt;
  final double motion;
  final int? rssi;
  final String? sensorId;

  static PresenceReading? fromJson(String zoneId, String payload) {
    try {
      final decoded = jsonDecode(payload);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final rawState = '${map['state'] ?? map['presence'] ?? ''}'
          .trim()
          .toLowerCase();
      final state = switch (rawState) {
        'present' || 'occupied' || 'detected' || '1' => PresenceState.present,
        'motion' || 'moving' || 'walk' || 'activity' => PresenceState.motion,
        'clear' || 'empty' || 'unoccupied' || '0' => PresenceState.clear,
        _ => PresenceState.unknown,
      };

      final confidence =
          ((map['confidence'] as num?)?.toDouble() ??
                  (state == PresenceState.unknown ? 0 : 0.5))
              .clamp(0.0, 1.0);
      final atRaw = map['timestamp'] ?? map['checked_at'];
      final at = atRaw is String
          ? DateTime.tryParse(atRaw)?.toLocal() ?? DateTime.now()
          : DateTime.now();

      return PresenceReading(
        zoneId: zoneId,
        zoneName: '${map['zoneName'] ?? map['room'] ?? map['zone'] ?? zoneId}',
        state: state,
        confidence: confidence,
        checkedAt: at,
        motion: ((map['motion'] as num?)?.toDouble() ?? 0).clamp(0.0, 1.0),
        rssi: (map['rssi'] as num?)?.toInt(),
        sensorId: map['sensorId']?.toString() ?? map['sensor_id']?.toString(),
      );
    } catch (_) {
      return null;
    }
  }

  Map<String, Object?> toJson() => {
    'zone': zoneId,
    'zoneName': zoneName,
    'state': state.label,
    'confidence': confidence,
    'motion': motion,
    'rssi': rssi,
    'sensorId': sensorId,
    'timestamp': checkedAt.toUtc().toIso8601String(),
  };
}

class PresenceController extends ChangeNotifier {
  PresenceController({this.confirmations = 2});

  int confirmations;
  final Map<String, PresenceReading> _readings = {};
  final Map<String, PresenceState> _confirmed = {};
  final Map<String, PresenceState> _pendingState = {};
  final Map<String, int> _pendingCount = {};

  Map<String, PresenceReading> get readings => Map.unmodifiable(_readings);

  void accept(PresenceReading reading) {
    final confirmed = _confirmed[reading.zoneId];
    if (confirmed == null) {
      _confirmed[reading.zoneId] = reading.state;
      _pendingState.remove(reading.zoneId);
      _pendingCount.remove(reading.zoneId);
    } else if (reading.state == PresenceState.unknown) {
      // Failed sensor data never replaces a confirmed state.
    } else if (reading.state == confirmed) {
      _pendingState.remove(reading.zoneId);
      _pendingCount.remove(reading.zoneId);
    } else {
      final same = _pendingState[reading.zoneId] == reading.state;
      _pendingState[reading.zoneId] = reading.state;
      final count = same ? (_pendingCount[reading.zoneId] ?? 0) + 1 : 1;
      _pendingCount[reading.zoneId] = count;
      if (count >= confirmations) {
        _confirmed[reading.zoneId] = reading.state;
        _pendingState.remove(reading.zoneId);
        _pendingCount.remove(reading.zoneId);
      }
    }

    if (reading.state == PresenceState.unknown) {
      _readings[reading.zoneId] = PresenceReading(
        zoneId: reading.zoneId,
        zoneName: reading.zoneName,
        state: PresenceState.unknown,
        confidence: 0,
        checkedAt: reading.checkedAt,
        sensorId: reading.sensorId,
      );
    } else {
      _readings[reading.zoneId] = PresenceReading(
        zoneId: reading.zoneId,
        zoneName: reading.zoneName,
        state: _confirmed[reading.zoneId]!,
        confidence: reading.confidence,
        checkedAt: reading.checkedAt,
        motion: reading.motion,
        rssi: reading.rssi,
        sensorId: reading.sensorId,
      );
    }
    notifyListeners();
  }

  void calibrate(int newConfirmations) {
    confirmations = newConfirmations.clamp(1, 10);
    _pendingState.clear();
    _pendingCount.clear();
  }
}
