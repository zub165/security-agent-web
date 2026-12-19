import 'dart:async';

import 'package:flutter/foundation.dart';

import 'alerts.dart';
import 'checks/check.dart';
import 'mqtt/mqtt_bridge.dart';
import 'mqtt/mqtt_transport.dart';
import 'presence/presence.dart';
import 'settings.dart';

typedef AlertCallback = void Function(SecurityEvent event);

/// Polls every check, confirms state changes, and emits alerts.
class MonitorController extends ChangeNotifier {
  MonitorController({
    required List<SecurityCheck> checks,
    MonitorSettings settings = MonitorSettings.defaults,
    SettingsStore? store,
    AlertDispatcher? alerts,
    MqttTransport Function()? mqttTransportFactory,
  }) : checks = List.unmodifiable(checks),
       _settings = settings,
       _store = store ?? PrefsSettingsStore(),
       _alerts = alerts ?? AlertDispatcher(settings),
       _mqtt = MqttBridge(
         labels: {for (final check in checks) check.id: check.label},
         transportFactory: mqttTransportFactory,
       ) {
    _alerts.settings = settings;
    _presence = PresenceController(confirmations: settings.confirmations);
    _mqtt
      ..onChanged = _notify
      ..onPresence = _presence.accept
      ..log = (message) => debugPrint('security_agent: $message');
    _restartTimer();
  }

  final List<SecurityCheck> checks;
  final SettingsStore _store;
  final AlertDispatcher _alerts;
  final MqttBridge _mqtt;
  late final PresenceController _presence;

  MonitorSettings _settings;
  MonitorSettings get settings => _settings;

  final Map<String, CheckResult> _results = {};
  final Map<String, CheckState> _confirmed = {};
  final Map<String, DateTime> _changedAt = {};
  final Map<String, int> _pending = {};
  final Map<String, DateTime> _lastAlertAt = {};
  final List<SecurityEvent> _events = [];

  Timer? _timer;
  bool _polling = false;
  bool _paused = false;
  bool _disposed = false;
  int _polls = 0;

  DateTime? lastPollAt;
  final DateTime startedAt = DateTime.now();
  AlertCallback? onAlert;

  // -- read-only views ----------------------------------------------------
  Map<String, CheckResult> get results => Map.unmodifiable(_results);
  List<SecurityEvent> get events => List.unmodifiable(_events);
  bool get isPolling => _polling;
  bool get paused => _paused;
  int get polls => _polls;
  String? get webhookError => _alerts.lastError;
  String? get webhookHost => _alerts.webhookHost;

  MqttStatus get mqttStatus => _mqtt.status;
  String? get mqttError => _mqtt.error;
  PresenceController get presence => _presence;

  CheckResult? resultFor(String id) => _results[id];
  DateTime? changedAtFor(String id) => _changedAt[id];

  bool get needsPermission => checks.any((check) => check.needsPermission);

  int get onlineCount =>
      checks.where((c) => _results[c.id]?.state == CheckState.online).length;

  int get issueCount =>
      checks.where((c) => _results[c.id]?.state.needsAttention ?? false).length;

  /// Worst state across all checks: offline > degraded > unknown > online.
  CheckState get overall {
    if (_results.isEmpty) return CheckState.unknown;
    var unknown = 0;
    var degraded = false;
    for (final check in checks) {
      final state = _results[check.id]?.state ?? CheckState.unknown;
      switch (state) {
        case CheckState.offline:
          return CheckState.offline;
        case CheckState.degraded:
          degraded = true;
        case CheckState.unknown:
          unknown++;
        case CheckState.online:
          break;
      }
    }
    if (degraded) return CheckState.degraded;
    if (unknown == checks.length) return CheckState.unknown;
    return CheckState.online;
  }

  // -- lifecycle ----------------------------------------------------------
  /// Loads persisted settings; safe to call once after construction.
  Future<void> initialize() async {
    final loaded = await _store.load();
    if (_disposed) return;
    await applySettings(loaded, persist: false);
  }

  Future<void> applySettings(
    MonitorSettings next, {
    bool persist = true,
  }) async {
    final intervalChanged = next.intervalSeconds != _settings.intervalSeconds;
    final confirmationsChanged = next.confirmations != _settings.confirmations;
    _settings = next;
    _alerts.settings = next;
    if (confirmationsChanged) {
      _pending.clear();
      _presence.calibrate(next.confirmations);
    }
    if (intervalChanged && !_paused) _restartTimer();
    if (persist) await _store.save(next);
    // Connects, reconnects or disconnects as needed; not awaited so saving
    // settings never blocks on a broker handshake.
    unawaited(_mqtt.configure(next));
    _notify();
  }

  void _restartTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(
      Duration(seconds: _settings.intervalSeconds),
      (_) => refresh(),
    );
  }

  void togglePaused() {
    _paused = !_paused;
    if (_paused) {
      _timer?.cancel();
    } else {
      _restartTimer();
      unawaited(refresh());
    }
    _notify();
  }

  Future<void> grantPermission() async {
    for (final check in checks) {
      if (check.needsPermission) {
        await check.requestPermission();
      }
    }
    await refresh();
  }

  void clearEvents() {
    _events.clear();
    _notify();
  }

  // -- polling ------------------------------------------------------------
  Future<void> refresh() async {
    if (_polling || _paused || _disposed) return;
    _polling = true;
    _notify();
    try {
      final batch = await Future.wait(checks.map(_runCheck));
      if (_disposed) return;
      _evaluate(batch);
      _mqtt.publishSnapshot(_results);
      lastPollAt = DateTime.now();
      _polls++;
    } finally {
      _polling = false;
      _notify();
    }
  }

  Future<CheckResult> _runCheck(SecurityCheck check) async {
    final started = DateTime.now();
    try {
      final result = await check.run().timeout(const Duration(seconds: 40));
      return result;
    } catch (error) {
      return CheckResult(
        id: check.id,
        label: check.label,
        state: CheckState.unknown,
        checkedAt: started,
        detail: 'Check failed: $error',
      );
    }
  }

  void _evaluate(List<CheckResult> batch) {
    for (var i = 0; i < checks.length; i++) {
      final check = checks[i];
      final fresh = batch[i];
      _results[check.id] = fresh;

      // "unknown" is noise (a failed probe), never treated as an outage.
      if (fresh.state == CheckState.unknown) continue;

      final confirmed = _confirmed[check.id];
      if (confirmed == null) {
        // First successful reading: record baseline, do not alert.
        _confirmed[check.id] = fresh.state;
        _changedAt[check.id] = fresh.checkedAt;
        continue;
      }
      if (fresh.state == confirmed) {
        _pending[check.id] = 0;
        continue;
      }

      final streak = (_pending[check.id] ?? 0) + 1;
      _pending[check.id] = streak;
      if (streak < _settings.confirmations) continue;

      _pending[check.id] = 0;
      _confirmed[check.id] = fresh.state;
      _changedAt[check.id] = fresh.checkedAt;

      final event = SecurityEvent(
        at: fresh.checkedAt,
        checkId: check.id,
        checkLabel: check.label,
        from: confirmed,
        to: fresh.state,
        detail: fresh.detail,
      );
      _events.insert(0, event);
      if (_events.length > 100) _events.removeLast();
      _handleAlert(event);
    }
  }

  void _handleAlert(SecurityEvent event) {
    if (!_settings.alertsEnabled) return;

    final kind = event.isRecovery ? 'recovered' : event.to.name;
    final cooldownKey = '${event.checkId}:$kind';
    final now = DateTime.now();
    final last = _lastAlertAt[cooldownKey];
    if (last != null && now.difference(last) < const Duration(seconds: 60)) {
      return;
    }
    _lastAlertAt[cooldownKey] = now;

    onAlert?.call(event);

    final urgent = event.to != CheckState.online;
    final String title;
    final String message;
    if (event.isRecovery) {
      title = '${event.checkLabel} recovered';
      message = '${event.checkLabel} is back online. ${event.detail}';
    } else if (event.to == CheckState.degraded) {
      title = '${event.checkLabel} degraded';
      message =
          '${event.checkLabel} is connected but degraded. ${event.detail}';
    } else {
      title = '${event.checkLabel} offline';
      message = '${event.checkLabel} went offline. ${event.detail}';
    }

    unawaited(
      _alerts.send(title: title, message: message, urgent: urgent).then((_) {
        if (_alerts.lastError != null) {
          debugPrint('security_agent: ${_alerts.lastError}');
        }
      }),
    );
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _alerts.dispose();
    unawaited(_mqtt.dispose());
    super.dispose();
  }
}
