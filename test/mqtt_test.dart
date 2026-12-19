import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:security_agent/src/alerts.dart';
import 'package:security_agent/src/checks/check.dart';
import 'package:security_agent/src/monitor_controller.dart';
import 'package:security_agent/src/mqtt/mqtt_bridge.dart';
import 'package:security_agent/src/mqtt/mqtt_messages.dart';
import 'package:security_agent/src/mqtt/mqtt_transport.dart';
import 'package:security_agent/src/settings.dart';

import 'support/fake_check.dart';

class FakeMqttTransport implements MqttTransport {
  @override
  String? lastError;

  @override
  void Function()? onConnected;

  @override
  void Function(String? error)? onDisconnected;

  @override
  void Function(String topic, String payload)? onMessage;

  bool connected = false;
  bool failConnect = false;
  int connects = 0;
  int disconnects = 0;
  MqttOptions? options;
  final List<({String topic, String payload, bool retain})> published = [];

  @override
  bool get isConnected => connected;

  @override
  Future<void> connect(MqttOptions options) async {
    connects++;
    this.options = options;
    if (failConnect) {
      lastError = 'Broker refused the connection';
      connected = false;
      return;
    }
    connected = true;
    onConnected?.call();
  }

  @override
  void subscribe(String topic) {}

  @override
  void publish(String topic, String payload, {bool retain = false}) {
    if (!connected) return;
    published.add((topic: topic, payload: payload, retain: retain));
  }

  @override
  Future<void> disconnect() async {
    disconnects++;
    connected = false;
  }
}

const _labels = {'wifi': 'Wi-Fi', 'camera': 'Camera'};

const _mqttSettings = MonitorSettings(
  intervalSeconds: 3600,
  confirmations: 1,
  mqttEnabled: true,
  mqttHost: 'broker.local',
  mqttPort: 1883,
  mqttNodeId: 'agent1',
);

CheckResult _result(String id, CheckState state, {String detail = 'detail'}) {
  return CheckResult(
    id: id,
    label: _labels[id]!,
    state: state,
    checkedAt: DateTime.utc(2026, 12, 18, 12),
    detail: detail,
  );
}

Map<String, Object?> _decode(String payload) =>
    jsonDecode(payload) as Map<String, Object?>;

void main() {
  group('MqttPlan', () {
    final plan = MqttPlan(
      nodeId: 'agent1',
      discoveryPrefix: 'homeassistant',
      labels: _labels,
    );

    test('builds topics from node id and check id', () {
      expect(plan.availabilityTopic, 'agent1/availability');
      expect(plan.stateTopic('wifi'), 'agent1/wifi/state');
      expect(plan.attributesTopic('camera'), 'agent1/camera/attributes');
      expect(
        plan.discoveryTopic('wifi'),
        'homeassistant/binary_sensor/agent1_wifi/config',
      );
    });

    test('discovery payload is a connectivity binary_sensor', () {
      final payload = plan.discoveryPayload('wifi');
      expect(payload['name'], 'Wi-Fi');
      expect(payload['unique_id'], 'agent1_wifi');
      expect(payload['state_topic'], 'agent1/wifi/state');
      expect(payload['availability_topic'], 'agent1/availability');
      expect(payload['device_class'], 'connectivity');
      expect(payload['payload_on'], 'online');
      expect(payload['payload_off'], 'offline');
      expect(payload['json_attributes_topic'], 'agent1/wifi/attributes');
      final device = payload['device']! as Map<String, Object?>;
      expect(device['identifiers'], ['agent1']);
    });

    test('only a healthy check maps to online', () {
      expect(plan.binaryState(CheckState.online), 'online');
      expect(plan.binaryState(CheckState.offline), 'offline');
      expect(plan.binaryState(CheckState.degraded), 'offline');
      expect(plan.binaryState(CheckState.unknown), 'offline');
    });

    test('attributes carry status, detail and timestamp', () {
      final attrs = plan.attributesPayload(
        _result('wifi', CheckState.offline, detail: 'Not connected · en1'),
      );
      expect(attrs['status'], 'offline');
      expect(attrs['detail'], 'Not connected · en1');
      expect(attrs['checked_at'], '2026-12-18T12:00:00.000Z');
    });
  });

  group('MqttBridge', () {
    test('stays idle when disabled', () async {
      var created = 0;
      final bridge = MqttBridge(
        labels: _labels,
        transportFactory: () {
          created++;
          return FakeMqttTransport();
        },
      );
      addTearDown(bridge.dispose);

      await bridge.configure(const MonitorSettings());
      expect(bridge.status, MqttStatus.disabled);
      expect(created, 0);

      // Snapshots while disabled are retained but never sent.
      bridge.publishSnapshot({'wifi': _result('wifi', CheckState.online)});
      expect(created, 0);
    });

    test('connects, publishes discovery and announces availability', () async {
      final transport = FakeMqttTransport();
      final bridge = MqttBridge(
        labels: _labels,
        transportFactory: () => transport,
      );
      addTearDown(bridge.dispose);

      await bridge.configure(_mqttSettings);

      expect(bridge.status, MqttStatus.connected);
      expect(bridge.error, isNull);
      expect(transport.connects, 1);
      expect(transport.options!.host, 'broker.local');
      expect(transport.options!.port, 1883);
      expect(transport.options!.tls, isFalse);
      expect(transport.options!.willTopic, 'agent1/availability');
      expect(transport.options!.willPayload, 'offline');
      expect(transport.options!.clientId, startsWith('agent1-flutter-'));

      final byTopic = {for (final p in transport.published) p.topic: p};
      expect(byTopic['agent1/availability']!.payload, 'online');
      expect(byTopic['agent1/availability']!.retain, isTrue);
      for (final id in _labels.keys) {
        final config = _decode(
          byTopic['homeassistant/binary_sensor/agent1_$id/config']!.payload,
        );
        expect(config['name'], _labels[id]);
        expect(config['state_topic'], 'agent1/$id/state');
      }
    });

    test('publishes state and attributes on each snapshot', () async {
      final transport = FakeMqttTransport();
      final bridge = MqttBridge(
        labels: _labels,
        transportFactory: () => transport,
      );
      addTearDown(bridge.dispose);
      await bridge.configure(_mqttSettings);
      transport.published.clear();

      bridge.publishSnapshot({
        'wifi': _result('wifi', CheckState.online, detail: 'HomeNet · en1'),
        'camera': _result('camera', CheckState.online, detail: 'FaceTime HD'),
      });

      expect(transport.published, hasLength(4));
      final byTopic = {for (final p in transport.published) p.topic: p};
      expect(byTopic['agent1/wifi/state']!.payload, 'online');
      expect(byTopic['agent1/wifi/state']!.retain, isTrue);
      expect(
        _decode(byTopic['agent1/wifi/attributes']!.payload)['detail'],
        'HomeNet · en1',
      );

      transport.published.clear();
      bridge.publishSnapshot({
        'wifi': _result(
          'wifi',
          CheckState.offline,
          detail: 'Not connected · en1',
        ),
        'camera': _result('camera', CheckState.degraded, detail: 'no internet'),
      });
      final next = {for (final p in transport.published) p.topic: p};
      expect(next['agent1/wifi/state']!.payload, 'offline');
      expect(next['agent1/camera/state']!.payload, 'offline');
      expect(
        _decode(next['agent1/camera/attributes']!.payload)['status'],
        'degraded',
      );
    });

    test(
      'a snapshot taken before connecting is published after connect',
      () async {
        final transport = FakeMqttTransport();
        final bridge = MqttBridge(
          labels: _labels,
          transportFactory: () => transport,
        );
        addTearDown(bridge.dispose);

        bridge.publishSnapshot({'wifi': _result('wifi', CheckState.online)});
        expect(transport.published, isEmpty);

        await bridge.configure(_mqttSettings);
        final byTopic = {for (final p in transport.published) p.topic: p};
        expect(byTopic['agent1/wifi/state']!.payload, 'online');
      },
    );

    test('reports a refused connection and recovers on reconfigure', () async {
      final transports = <FakeMqttTransport>[];
      final bridge = MqttBridge(
        labels: _labels,
        transportFactory: () {
          final t = FakeMqttTransport()..failConnect = transports.isEmpty;
          transports.add(t);
          return t;
        },
      );
      addTearDown(bridge.dispose);

      await bridge.configure(_mqttSettings);
      expect(bridge.status, MqttStatus.error);
      expect(bridge.error, 'Broker refused the connection');
      expect(transports.first.disconnects, 1);

      // Unrelated change: no reconnect attempt.
      await bridge.configure(_mqttSettings.copyWith(intervalSeconds: 5));
      expect(transports, hasLength(1));

      // Connection change: a fresh transport connects.
      await bridge.configure(_mqttSettings.copyWith(mqttHost: 'broker2.local'));
      expect(transports, hasLength(2));
      expect(bridge.status, MqttStatus.connected);
      expect(bridge.error, isNull);
      expect(transports.last.options!.host, 'broker2.local');
    });

    test('disabling disconnects and resets status', () async {
      final transport = FakeMqttTransport();
      final bridge = MqttBridge(
        labels: _labels,
        transportFactory: () => transport,
      );
      addTearDown(bridge.dispose);

      await bridge.configure(_mqttSettings);
      await bridge.configure(_mqttSettings.copyWith(mqttEnabled: false));
      expect(bridge.status, MqttStatus.disabled);
      expect(transport.disconnects, 1);
      expect(transport.connected, isFalse);

      // Snapshots while disabled are not sent to the old transport.
      transport.published.clear();
      bridge.publishSnapshot({'wifi': _result('wifi', CheckState.online)});
      expect(transport.published, isEmpty);
    });

    test('a dropped connection is reported and reconnect republishes', () async {
      final transport = FakeMqttTransport();
      final bridge = MqttBridge(
        labels: _labels,
        transportFactory: () => transport,
      );
      addTearDown(bridge.dispose);
      await bridge.configure(_mqttSettings);
      bridge.publishSnapshot({'wifi': _result('wifi', CheckState.online)});

      var notifications = 0;
      bridge.onChanged = () => notifications++;
      transport.published.clear();

      // Simulate the transport losing its connection.
      transport.connected = false;
      transport.onDisconnected?.call('socket closed');
      expect(bridge.status, MqttStatus.error);
      expect(bridge.error, 'socket closed');

      // Auto-reconnect calls onConnected again: discovery + last state return.
      transport.connected = true;
      transport.onConnected?.call();
      expect(bridge.status, MqttStatus.connected);
      final topics = transport.published.map((p) => p.topic).toSet();
      expect(topics, contains('agent1/availability'));
      expect(
        topics,
        contains('homeassistant/binary_sensor/agent1_wifi/config'),
      );
      expect(topics, contains('agent1/wifi/state'));
      expect(notifications, greaterThanOrEqualTo(2));
    });

    test('discovery can be turned off', () async {
      final transport = FakeMqttTransport();
      final bridge = MqttBridge(
        labels: _labels,
        transportFactory: () => transport,
      );
      addTearDown(bridge.dispose);

      await bridge.configure(_mqttSettings.copyWith(mqttDiscovery: false));
      final topics = transport.published.map((p) => p.topic);
      expect(topics, contains('agent1/availability'));
      expect(topics.where((t) => t.contains('config')), isEmpty);
    });

    test('password and TLS are passed through to the transport', () async {
      final transport = FakeMqttTransport();
      final bridge = MqttBridge(
        labels: _labels,
        transportFactory: () => transport,
      );
      addTearDown(bridge.dispose);

      await bridge.configure(
        _mqttSettings.copyWith(
          mqttUsername: 'user',
          mqttPassword: 'secret',
          mqttTls: true,
          mqttPort: 8883,
        ),
      );
      expect(transport.options!.username, 'user');
      expect(transport.options!.password, 'secret');
      expect(transport.options!.tls, isTrue);
      expect(transport.options!.port, 8883);
    });

    test('dispose disconnects and ignores late callbacks', () async {
      final transport = FakeMqttTransport();
      final bridge = MqttBridge(
        labels: _labels,
        transportFactory: () => transport,
      );
      await bridge.configure(_mqttSettings);
      var notifications = 0;
      bridge.onChanged = () => notifications++;

      await bridge.dispose();
      expect(transport.disconnects, 1);

      // Late callbacks from the old transport must not change state.
      transport.onConnected?.call();
      transport.onDisconnected?.call('late');
      expect(bridge.connected, isFalse);
      expect(notifications, 0);
    });
  });

  group('MonitorController + MQTT', () {
    test(
      'initialize connects using stored settings and polls publish state',
      () async {
        final wifi = FakeCheck('wifi', 'Wi-Fi');
        final camera = FakeCheck('camera', 'Camera');
        final transport = FakeMqttTransport();
        final controller = MonitorController(
          checks: [wifi, camera],
          store: MemorySettingsStore(_mqttSettings),
          alerts: AlertDispatcher(_mqttSettings),
          mqttTransportFactory: () => transport,
        );
        addTearDown(controller.dispose);

        await controller.initialize();
        await Future<void>.delayed(Duration.zero);
        expect(controller.mqttStatus, MqttStatus.connected);
        expect(transport.options!.host, 'broker.local');

        transport.published.clear();
        await controller.refresh();

        final byTopic = {for (final p in transport.published) p.topic: p};
        expect(byTopic['agent1/wifi/state']!.payload, 'online');
        expect(byTopic['agent1/camera/state']!.payload, 'online');

        // A confirmed outage reaches the broker as "offline".
        wifi.state = CheckState.offline;
        wifi.detail = 'Not connected · en1';
        transport.published.clear();
        await controller.refresh();
        final outage = {for (final p in transport.published) p.topic: p};
        expect(outage['agent1/wifi/state']!.payload, 'offline');
        expect(
          _decode(outage['agent1/wifi/attributes']!.payload)['detail'],
          'Not connected · en1',
        );
      },
    );

    test('saving settings toggles the bridge without blocking', () async {
      final wifi = FakeCheck('wifi', 'Wi-Fi');
      final transport = FakeMqttTransport();
      const base = MonitorSettings(intervalSeconds: 3600, confirmations: 1);
      final controller = MonitorController(
        checks: [wifi],
        settings: base,
        store: MemorySettingsStore(base),
        alerts: AlertDispatcher(base),
        mqttTransportFactory: () => transport,
      );
      addTearDown(controller.dispose);

      await controller.applySettings(base);
      expect(transport.connects, 0);
      expect(controller.mqttStatus, MqttStatus.disabled);

      await controller.applySettings(
        base.copyWith(mqttEnabled: true, mqttNodeId: 'agent9'),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.mqttStatus, MqttStatus.connected);
      expect(transport.options!.clientId, startsWith('agent9-'));

      await controller.applySettings(base);
      await Future<void>.delayed(Duration.zero);
      expect(controller.mqttStatus, MqttStatus.disabled);
      expect(transport.connected, isFalse);
    });
  });
}
