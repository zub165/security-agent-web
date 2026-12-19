import 'package:mqtt_client/mqtt_client.dart';

MqttClient createPlatformMqttClient({
  required String host,
  required int port,
  required String clientId,
  required bool tls,
}) {
  throw UnsupportedError('MQTT is not supported on this platform');
}
