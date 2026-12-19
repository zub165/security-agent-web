import 'package:flutter/material.dart';
import 'package:security_agent/src/checks/check.dart';

/// Controllable check used across tests.
class FakeCheck extends SecurityCheck {
  FakeCheck(this.id, this.label);

  @override
  final String id;
  @override
  final String label;

  CheckState state = CheckState.online;
  String detail = 'ok';
  int runs = 0;
  bool permissionNeeded = false;
  int permissionRequests = 0;

  @override
  IconData get icon => Icons.wifi_rounded;

  @override
  bool get needsPermission => permissionNeeded;

  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    permissionNeeded = false;
    return true;
  }

  @override
  Future<CheckResult> run() async {
    runs++;
    return CheckResult(
      id: id,
      label: label,
      state: state,
      checkedAt: DateTime.now(),
      detail: detail,
    );
  }
}

class ThrowingCheck extends SecurityCheck {
  @override
  String get id => 'boom';
  @override
  String get label => 'Boom';
  @override
  IconData get icon => Icons.warning_amber_rounded;

  @override
  Future<CheckResult> run() async => throw StateError('boom');
}
