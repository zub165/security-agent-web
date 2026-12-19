import '../checks/check.dart';

/// Builds MQTT topics and Home Assistant discovery payloads.
///
/// Kept pure so the wire format is unit-tested without a broker.
class MqttPlan {
  MqttPlan({
    required this.nodeId,
    required this.discoveryPrefix,
    required this.labels,
    this.deviceName = 'Security Agent',
    this.version = '1.0.0',
  });

  final String nodeId;
  final String discoveryPrefix;
  final Map<String, String> labels;
  final String deviceName;
  final String version;

  String get availabilityTopic => '$nodeId/availability';

  String stateTopic(String id) => '$nodeId/$id/state';

  String attributesTopic(String id) => '$nodeId/$id/attributes';

  String discoveryTopic(String id) =>
      '$discoveryPrefix/binary_sensor/${nodeId}_$id/config';

  /// Home Assistant MQTT discovery payload for one binary_sensor.
  Map<String, Object?> discoveryPayload(String id) => {
        'name': labels[id] ?? id,
        'unique_id': '${nodeId}_$id',
        'object_id': '${nodeId}_$id',
        'state_topic': stateTopic(id),
        'availability_topic': availabilityTopic,
        'payload_available': 'online',
        'payload_not_available': 'offline',
        'payload_on': 'online',
        'payload_off': 'offline',
        'device_class': 'connectivity',
        'json_attributes_topic': attributesTopic(id),
        'device': {
          'identifiers': [nodeId],
          'name': deviceName,
          'manufacturer': 'security-agent',
          'model': 'wifi-camera monitor',
          'sw_version': version,
        },
      };

  /// Binary state for the sensor: only a healthy check is "online".
  String binaryState(CheckState state) =>
      state == CheckState.online ? 'online' : 'offline';

  /// Extra attributes published alongside the binary state.
  Map<String, Object?> attributesPayload(CheckResult result) => {
        'status': result.state.label,
        'detail': result.detail,
        'checked_at': result.checkedAt.toUtc().toIso8601String(),
      };
}
