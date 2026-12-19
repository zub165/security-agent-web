/// Connection parameters for one MQTT session.
class MqttOptions {
  const MqttOptions({
    required this.host,
    required this.port,
    required this.clientId,
    required this.username,
    required this.password,
    required this.tls,
    required this.willTopic,
    required this.willPayload,
  });

  final String host;
  final int port;
  final String clientId;
  final String username;
  final String password;
  final bool tls;
  final String willTopic;
  final String willPayload;
}

/// Minimal publish-only MQTT transport. Implemented by `ClientMqttTransport`
/// on top of package:mqtt_client, and by fakes in tests.
abstract class MqttTransport {
  /// Last transport-level error, if any.
  String? get lastError;

  bool get isConnected;

  /// Fired on initial connect and again after an automatic reconnect.
  void Function()? onConnected;

  /// Fired when the connection drops and will not be retried.
  void Function(String? error)? onDisconnected;

  /// Fired for every subscribed MQTT payload.
  void Function(String topic, String payload)? onMessage;

  Future<void> connect(MqttOptions options);

  void subscribe(String topic);

  void publish(String topic, String payload, {bool retain = false});

  Future<void> disconnect();
}
