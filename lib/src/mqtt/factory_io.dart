import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

MqttClient createPlatformMqttClient({
  required String host,
  required int port,
  required String clientId,
  required bool tls,
}) {
  final client = MqttServerClient.withPort(host, clientId, port);
  client.secure = tls;
  return client;
}
