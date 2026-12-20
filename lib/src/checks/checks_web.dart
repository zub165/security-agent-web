import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

import 'check.dart';

String get platformLabel => 'Web';

String get platformNote =>
    'Browsers cannot read the Wi-Fi SSID. Network state comes from the browser '
    'and camera access requires permission.';

List<SecurityCheck> createChecks() => <SecurityCheck>[
      WebNetworkCheck(),
      WebCameraCheck(),
    ];

@JS('navigator.connection')
external JSObject? get _connectionObject;

extension type _Connection._(JSObject _) implements JSObject {
  // Desktop Chrome leaves `type` undefined; Safari/Firefox lack both.
  external String? get type;
  external String? get effectiveType;
}

class WebNetworkCheck extends SecurityCheck {
  @override
  String get id => 'wifi';
  @override
  String get label => 'Network';
  @override
  IconData get icon => Icons.wifi_rounded;
  @override
  String? get note => 'Browser network state; SSID is not exposed to web apps.';

  @override
  Future<CheckResult> run() async {
    final now = DateTime.now();
    final online = web.window.navigator.onLine;

    String? type;
    String? effective;
    final raw = _connectionObject;
    if (raw != null) {
      final connection = _Connection._(raw);
      type = connection.type;
      effective = connection.effectiveType;
    }

    if (!online) {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.offline,
        checkedAt: now,
        detail: 'Browser reports offline',
      );
    }

    final parts = <String>[
      if (type != null && type.isNotEmpty) type,
      if (effective != null && effective.isNotEmpty) effective,
      'browser',
    ];

    return CheckResult(
      id: id,
      label: label,
      state: type == 'none' ? CheckState.degraded : CheckState.online,
      checkedAt: now,
      detail: parts.join(' · '),
    );
  }
}

class WebCameraCheck extends SecurityCheck {
  @override
  String get id => 'camera';
  @override
  String get label => 'Camera';
  @override
  IconData get icon => Icons.videocam_rounded;
  @override
  String? get note =>
      'Camera names appear after the browser is granted camera permission.';

  @override
  Future<CheckResult> run() async {
    final now = DateTime.now();
    try {
      final devices = await web.window.navigator.mediaDevices
          .enumerateDevices()
          .toDart
          .timeout(const Duration(seconds: 8));
      final cameras = devices.toDart
          .where((device) => device.kind == 'videoinput')
          .toList();

      if (cameras.isEmpty) {
        return CheckResult(
          id: id,
          label: label,
          state: CheckState.offline,
          checkedAt: now,
          detail: 'No video input exposed to the browser',
        );
      }
      final labels = cameras
          .map((device) => device.label.isEmpty ? 'camera' : device.label)
          .toSet()
          .join(', ');
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.online,
        checkedAt: now,
        detail: '${cameras.length} video input${cameras.length == 1 ? '' : 's'} · $labels',
      );
    } on TimeoutException {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'Camera enumeration timed out',
      );
    } catch (_) {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'Camera enumeration is blocked in this context',
      );
    }
  }
}
