import 'package:flutter/material.dart';

/// Severity of a single check at a point in time.
enum CheckState {
  online,
  degraded,
  offline,
  unknown;

  String get label => switch (this) {
        CheckState.online => 'online',
        CheckState.degraded => 'degraded',
        CheckState.offline => 'offline',
        CheckState.unknown => 'unknown',
      };

  bool get isHealthy => this == CheckState.online;

  bool get needsAttention =>
      this == CheckState.offline || this == CheckState.degraded;

  Color get color => switch (this) {
        CheckState.online => const Color(0xFF34D399),
        CheckState.degraded => const Color(0xFFFBBF24),
        CheckState.offline => const Color(0xFFF87171),
        CheckState.unknown => const Color(0xFF64748B),
      };
}

/// One reading from one check.
@immutable
class CheckResult {
  const CheckResult({
    required this.id,
    required this.label,
    required this.state,
    required this.checkedAt,
    this.detail = '',
  });

  final String id;
  final String label;
  final CheckState state;
  final DateTime checkedAt;
  final String detail;
}

/// A confirmed state change, used for the timeline and for alerts.
@immutable
class SecurityEvent {
  const SecurityEvent({
    required this.at,
    required this.checkId,
    required this.checkLabel,
    required this.from,
    required this.to,
    required this.detail,
  });

  final DateTime at;
  final String checkId;
  final String checkLabel;
  final CheckState from;
  final CheckState to;
  final String detail;

  bool get isRecovery => to == CheckState.online && from != CheckState.online;
}

/// A unit of monitoring, extended per platform.
abstract class SecurityCheck {
  String get id;
  String get label;
  IconData get icon;

  /// Short note shown in the UI about platform limits or permissions.
  String? get note => null;

  /// True when the check cannot read full detail without a runtime permission
  /// (Android hides the Wi-Fi SSID); the UI then offers a "Grant" action.
  bool get needsPermission => false;

  /// Requests the runtime permission if the platform needs one.
  Future<bool> requestPermission() async => true;

  Future<CheckResult> run();
}
