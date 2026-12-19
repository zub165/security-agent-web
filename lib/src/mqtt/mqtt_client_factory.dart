import 'package:mqtt_client/mqtt_client.dart';

import 'factory_stub.dart'
    if (dart.library.io) 'factory_io.dart'
    if (dart.library.js_interop) 'factory_web.dart' as impl;

/// Creates a platform-appropriate MQTT client (TCP/TLS on native, WebSocket on web).
MqttClient createPlatformMqttClient({
  required String host,
  required int port,
  required String clientId,
  required bool tls,
}) {
  return impl.createPlatformMqttClient(
    host: host,
    port: port,
    clientId: clientId,
    tls: tls,
  );
}
