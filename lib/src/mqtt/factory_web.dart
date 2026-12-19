import 'package:mqtt_client/mqtt_browser_client.dart';
import 'package:mqtt_client/mqtt_client.dart';

/// Browsers cannot open raw TCP sockets, so MQTT goes over a WebSocket
/// listener on the broker (e.g. mosquitto `listener 9001` + `protocol websockets`).
///
/// [host] may be a full `ws://` / `wss://` URL (including a custom path), or a
/// plain hostname in which case `ws://host:port/mqtt` (or `wss` with TLS) is used.
MqttClient createPlatformMqttClient({
  required String host,
  required int port,
  required String clientId,
  required bool tls,
}) {
  final trimmed = host.trim();
  final String uri;
  if (trimmed.startsWith('ws://') || trimmed.startsWith('wss://')) {
    uri = Uri.parse(trimmed).replace(port: port).toString();
  } else {
    uri = '${tls ? 'wss' : 'ws'}://$trimmed:$port/mqtt';
  }
  return MqttBrowserClient(uri, clientId);
}
