import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../checks/check.dart';
import '../presence/presence.dart';
import '../settings.dart';
import 'mqtt_client_transport.dart';
import 'mqtt_messages.dart';
import 'mqtt_transport.dart';

enum MqttStatus {
  disabled,
  connecting,
  connected,
  error;

  String get label => switch (this) {
    MqttStatus.disabled => 'Off',
    MqttStatus.connecting => 'Connecting…',
    MqttStatus.connected => 'Connected',
    MqttStatus.error => 'Error',
  };
}

/// Keeps a publisher connection to an MQTT broker and mirrors check state to
/// Home Assistant via MQTT discovery.
///
/// Publish-only: no subscriptions are required. State is republished on every
/// poll and discovery is (re)published after each (re)connect.
class MqttBridge {
  MqttBridge({
    required Map<String, String> labels,
    MqttTransport Function()? transportFactory,
    this.onChanged,
    this.log,
  }) : _labels = Map.unmodifiable(labels),
       _newTransport = transportFactory ?? ClientMqttTransport.new;

  final Map<String, String> _labels;
  final MqttTransport Function() _newTransport;

  /// Called whenever [status] or [error] changes.
  void Function()? onChanged;
  void Function(String message)? log;

  /// Receives successfully parsed ESP32/sensor presence messages.
  void Function(PresenceReading reading)? onPresence;

  MonitorSettings? _applied;
  MqttTransport? _transport;
  MqttPlan? _plan;
  MqttStatus _status = MqttStatus.disabled;
  String? _error;
  Map<String, CheckResult> _lastResults = const {};
  int _generation = 0;
  Future<void> _queue = Future<void>.value();
  bool _disposed = false;

  MqttStatus get status => _status;
  String? get error => _error;
  bool get connected => _status == MqttStatus.connected;

  static String _signature(MonitorSettings s) => [
    s.mqttEnabled,
    s.mqttHost.trim(),
    s.mqttPort,
    s.mqttUsername,
    s.mqttPassword,
    s.mqttTls,
    s.mqttDiscoveryPrefix.trim(),
    s.mqttNodeId.trim(),
    s.mqttDiscovery,
  ].join('|');

  /// Applies settings, reconnecting only when a connection setting changed.
  Future<void> configure(MonitorSettings settings) {
    final previous = _applied;
    _applied = settings;
    if (previous != null && _signature(previous) == _signature(settings)) {
      return _queue;
    }

    _plan = MqttPlan(
      nodeId: settings.mqttNodeId.trim().isEmpty
          ? 'security_agent'
          : settings.mqttNodeId.trim(),
      discoveryPrefix: settings.mqttDiscoveryPrefix.trim().isEmpty
          ? 'homeassistant'
          : settings.mqttDiscoveryPrefix.trim(),
      labels: _labels,
    );

    final generation = ++_generation;
    return _enqueue(() async {
      if (_disposed || generation != _generation) return;
      await _teardown();
      if (_disposed || generation != _generation) return;

      if (!settings.mqttEnabled) {
        _setStatus(MqttStatus.disabled, null);
        return;
      }
      await _connect(settings, generation);
    });
  }

  /// Publishes the latest results over the bridge (no-op while disconnected).
  void publishSnapshot(Map<String, CheckResult> results) {
    _lastResults = Map.of(results);
    final transport = _transport;
    final plan = _plan;
    if (transport == null || plan == null || !connected) return;
    _publishAll(transport, plan, results);
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _status = MqttStatus.disabled;
    _error = null;
    await _teardown();
  }

  // -- internals ----------------------------------------------------------
  Future<void> _enqueue(Future<void> Function() operation) {
    final next = _queue.then((_) => operation()).catchError((Object error) {
      log?.call('MQTT error: $error');
      _setStatus(MqttStatus.error, '$error');
    });
    _queue = next;
    return next;
  }

  Future<void> _connect(MonitorSettings settings, int generation) async {
    final transport = _newTransport();
    _transport = transport;
    _setStatus(MqttStatus.connecting, null);

    final plan = _plan!;
    transport
      ..onMessage = (topic, payload) {
        if (!topic.startsWith('security-agent/presence/')) return;
        final zoneId = topic.substring('security-agent/presence/'.length);
        if (zoneId.isEmpty) return;
        final reading = PresenceReading.fromJson(zoneId, payload);
        if (reading != null) onPresence?.call(reading);
      }
      ..onConnected = () {
        if (_disposed ||
            generation != _generation ||
            !identical(_transport, transport)) {
          return;
        }
        _onTransportConnected(settings, plan, transport);
      }
      ..onDisconnected = (error) {
        if (_disposed ||
            generation != _generation ||
            !identical(_transport, transport)) {
          return;
        }
        _setStatus(
          MqttStatus.error,
          transport.lastError ?? error ?? 'Disconnected from broker',
        );
      };

    final suffix = Random().nextInt(0xFFFF).toRadixString(16);
    final options = MqttOptions(
      host: settings.mqttHost.trim(),
      port: settings.mqttPort,
      clientId: '${plan.nodeId}-flutter-$suffix',
      username: settings.mqttUsername,
      password: settings.mqttPassword,
      tls: settings.mqttTls,
      willTopic: plan.availabilityTopic,
      willPayload: 'offline',
    );

    try {
      await transport.connect(options);
    } catch (error) {
      log?.call('MQTT connect failed: $error');
    }
    if (_disposed ||
        generation != _generation ||
        !identical(_transport, transport)) {
      await transport.disconnect();
      return;
    }
    if (transport.isConnected) {
      // The onConnected callback may already have run; this is a no-op then.
      if (_status != MqttStatus.connected) {
        _onTransportConnected(settings, plan, transport);
      }
    } else {
      _setStatus(
        MqttStatus.error,
        transport.lastError ?? 'Could not connect to broker',
      );
      _transport = null;
      await transport.disconnect();
    }
  }

  void _onTransportConnected(
    MonitorSettings settings,
    MqttPlan plan,
    MqttTransport transport,
  ) {
    _setStatus(MqttStatus.connected, null);
    log?.call('MQTT connected to ${settings.mqttHost}:${settings.mqttPort}');
    transport.subscribe('security-agent/presence/+');
    transport.publish(plan.availabilityTopic, 'online', retain: true);
    if (settings.mqttDiscovery) {
      for (final id in _labels.keys) {
        transport.publish(
          plan.discoveryTopic(id),
          jsonEncode(plan.discoveryPayload(id)),
          retain: true,
        );
      }
    }
    _publishAll(transport, plan, _lastResults);
  }

  void _publishAll(
    MqttTransport transport,
    MqttPlan plan,
    Map<String, CheckResult> results,
  ) {
    for (final entry in results.entries) {
      final result = entry.value;
      transport.publish(
        plan.stateTopic(entry.key),
        plan.binaryState(result.state),
        retain: true,
      );
      transport.publish(
        plan.attributesTopic(entry.key),
        jsonEncode(plan.attributesPayload(result)),
        retain: true,
      );
    }
  }

  Future<void> _teardown() async {
    final transport = _transport;
    _transport = null;
    if (transport == null) return;
    try {
      await transport.disconnect();
    } catch (_) {
      // Ignore teardown errors on an old connection.
    }
  }

  void _setStatus(MqttStatus status, String? error) {
    if (_disposed) return;
    if (_status == status && _error == error) return;
    _status = status;
    _error = error;
    onChanged?.call();
  }
}
