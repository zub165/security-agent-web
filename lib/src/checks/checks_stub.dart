import 'package:flutter/material.dart';

import 'check.dart';

String get platformLabel => 'Unknown';

String get platformNote => 'No platform checks are available in this build.';

List<SecurityCheck> createChecks() => <SecurityCheck>[_UnsupportedCheck()];

class _UnsupportedCheck extends SecurityCheck {
  @override
  String get id => 'platform';
  @override
  String get label => 'Platform';
  @override
  IconData get icon => Icons.devices_other_rounded;

  @override
  Future<CheckResult> run() async => CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: DateTime.now(),
        detail: 'This build has no platform checks.',
      );
}
