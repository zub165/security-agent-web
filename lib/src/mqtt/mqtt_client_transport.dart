import 'dart:convert';

import 'package:mqtt_client/mqtt_client.dart';
import 'package:typed_data/typed_data.dart' as typed;

import 'mqtt_client_factory.dart';
import 'mqtt_transport.dart';

/// MQTT transport backed by package:mqtt_client (TCP/TLS on native, WebSocket
/// in the browser). Only publishes; no subscriptions are needed.
class ClientMqttTransport implements MqttTransport {
  MqttClient? _client;
  bool _connected = false;

  @override
  String? lastError;

  @override
  void Function()? onConnected;

  @override
  void Function(String? error)? onDisconnected;

  @override
  void Function(String topic, String payload)? onMessage;

  @override
  bool get isConnected =>
      _connected &&
      _client?.connectionStatus?.state == MqttConnectionState.connected;

  @override
  Future<void> connect(MqttOptions options) async {
    final client = createPlatformMqttClient(
      host: options.host,
      port: options.port,
      clientId: options.clientId,
      tls: options.tls,
    );
    _client = client;
    client
      ..logging(on: false)
      ..keepAlivePeriod = 30
      ..autoReconnect = true
      ..connectTimeoutPeriod = 6000
      ..setProtocolV311();

    client.connectionMessage = MqttConnectMessage()
        .withClientIdentifier(options.clientId)
        .withWillQos(MqttQos.atLeastOnce)
        .withWillRetain()
        .withWillTopic(options.willTopic)
        .withWillMessage(options.willPayload)
        .startClean();

    client.onConnected = () {
      _connected = true;
      lastError = null;
      onConnected?.call();
    };
    client.onAutoReconnected = () {
      // Same transport instance after a drop: republish discovery and state.
      _connected = true;
      lastError = null;
      onConnected?.call();
    };
    client.onDisconnected = () {
      _connected = false;
      onDisconnected?.call(lastError);
    };
    client.updates?.listen((List<MqttReceivedMessage<MqttMessage>> messages) {
      for (final received in messages) {
        final topic = received.topic;
        final payload = received.payload;
        if (payload is MqttPublishMessage) {
          final body = MqttPublishPayload.bytesToStringAsString(
            payload.payload.message,
          );
          onMessage?.call(topic, body);
        }
      }
    });

    final user = options.username.isEmpty ? null : options.username;
    final pass = options.password.isEmpty ? null : options.password;
    try {
      final status = await client.connect(user, pass);
      if (status?.state == MqttConnectionState.connected) {
        _connected = true;
      } else {
        final code =
            status?.returnCode?.name ?? status?.state.name ?? 'unknown';
        lastError = 'Broker refused the connection ($code)';
        _connected = false;
      }
    } catch (error) {
      lastError = _cleanError(error);
      _connected = false;
    }
  }

  @override
  void subscribe(String topic) {
    final client = _client;
    if (client == null ||
        client.connectionStatus?.state != MqttConnectionState.connected) {
      return;
    }
    client.subscribe(topic, MqttQos.atLeastOnce);
  }

  @override
  void publish(String topic, String payload, {bool retain = false}) {
    final client = _client;
    if (client == null ||
        client.connectionStatus?.state != MqttConnectionState.connected) {
      return;
    }
    try {
      // Build a UTF-8 buffer explicitly: package's addString() iterates UTF-16
      // code units and fails on non-ASCII payloads (e.g. SSIDs with accents).
      final bytes = typed.Uint8Buffer()..addAll(utf8.encode(payload));
      final builder = MqttClientPayloadBuilder()..addBuffer(bytes);
      client.publishMessage(
        topic,
        MqttQos.atLeastOnce,
        builder.payload!,
        retain: retain,
      );
    } catch (error) {
      lastError = 'Publish failed: ${_cleanError(error)}';
    }
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
    final client = _client;
    _client = null;
    if (client == null) return;
    client.autoReconnect = false;
    try {
      client.disconnect();
    } catch (_) {
      // Already closed.
    }
  }

  static String _cleanError(Object error) {
    final text = error.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length > 140 ? '${text.substring(0, 137)}...' : text;
  }
}
