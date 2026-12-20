import 'package:shared_preferences/shared_preferences.dart';

/// Kept in sync with `pubspec.yaml` by `scripts/build-release.sh`.
const appVersion = '1.0.1';

/// Selectable poll intervals in seconds (the settings slider snaps to these).
const pollIntervalSteps = <int>[2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600];

/// User-tunable monitor settings.
class MonitorSettings {
  const MonitorSettings({
    this.intervalSeconds = 10,
    this.confirmations = 2,
    this.alertsEnabled = true,
    this.webhookUrl = '',
    this.mqttEnabled = false,
    this.mqttHost = 'localhost',
    this.mqttPort = 1883,
    this.mqttUsername = '',
    this.mqttPassword = '',
    this.mqttTls = false,
    this.mqttDiscovery = true,
    this.mqttDiscoveryPrefix = 'homeassistant',
    this.mqttNodeId = 'security_agent',
  });

  final int intervalSeconds;
  final int confirmations;
  final bool alertsEnabled;
  final String webhookUrl;

  // MQTT / Home Assistant
  final bool mqttEnabled;
  final String mqttHost;
  final int mqttPort;
  final String mqttUsername;
  final String mqttPassword;
  final bool mqttTls;
  final bool mqttDiscovery;
  final String mqttDiscoveryPrefix;
  final String mqttNodeId;

  static const defaults = MonitorSettings();

  MonitorSettings copyWith({
    int? intervalSeconds,
    int? confirmations,
    bool? alertsEnabled,
    String? webhookUrl,
    bool? mqttEnabled,
    String? mqttHost,
    int? mqttPort,
    String? mqttUsername,
    String? mqttPassword,
    bool? mqttTls,
    bool? mqttDiscovery,
    String? mqttDiscoveryPrefix,
    String? mqttNodeId,
  }) {
    return MonitorSettings(
      intervalSeconds: intervalSeconds ?? this.intervalSeconds,
      confirmations: confirmations ?? this.confirmations,
      alertsEnabled: alertsEnabled ?? this.alertsEnabled,
      webhookUrl: webhookUrl ?? this.webhookUrl,
      mqttEnabled: mqttEnabled ?? this.mqttEnabled,
      mqttHost: mqttHost ?? this.mqttHost,
      mqttPort: mqttPort ?? this.mqttPort,
      mqttUsername: mqttUsername ?? this.mqttUsername,
      mqttPassword: mqttPassword ?? this.mqttPassword,
      mqttTls: mqttTls ?? this.mqttTls,
      mqttDiscovery: mqttDiscovery ?? this.mqttDiscovery,
      mqttDiscoveryPrefix: mqttDiscoveryPrefix ?? this.mqttDiscoveryPrefix,
      mqttNodeId: mqttNodeId ?? this.mqttNodeId,
    );
  }
}

abstract class SettingsStore {
  Future<MonitorSettings> load();
  Future<void> save(MonitorSettings settings);
}

class PrefsSettingsStore implements SettingsStore {
  static const _intervalKey = 'poll_interval_seconds';
  static const _confirmationsKey = 'confirmations';
  static const _alertsKey = 'alerts_enabled';
  static const _webhookKey = 'webhook_url';
  static const _mqttEnabledKey = 'mqtt_enabled';
  static const _mqttHostKey = 'mqtt_host';
  static const _mqttPortKey = 'mqtt_port';
  static const _mqttUserKey = 'mqtt_username';
  static const _mqttPasswordKey = 'mqtt_password';
  static const _mqttTlsKey = 'mqtt_tls';
  static const _mqttDiscoveryKey = 'mqtt_discovery';
  static const _mqttPrefixKey = 'mqtt_discovery_prefix';
  static const _mqttNodeKey = 'mqtt_node_id';

  @override
  Future<MonitorSettings> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return MonitorSettings(
        intervalSeconds: (prefs.getInt(_intervalKey) ?? 10).clamp(2, 3600),
        confirmations: (prefs.getInt(_confirmationsKey) ?? 2).clamp(1, 10),
        alertsEnabled: prefs.getBool(_alertsKey) ?? true,
        webhookUrl: prefs.getString(_webhookKey) ?? '',
        mqttEnabled: prefs.getBool(_mqttEnabledKey) ?? false,
        mqttHost: prefs.getString(_mqttHostKey) ?? 'localhost',
        mqttPort: (prefs.getInt(_mqttPortKey) ?? 1883).clamp(1, 65535),
        mqttUsername: prefs.getString(_mqttUserKey) ?? '',
        mqttPassword: prefs.getString(_mqttPasswordKey) ?? '',
        mqttTls: prefs.getBool(_mqttTlsKey) ?? false,
        mqttDiscovery: prefs.getBool(_mqttDiscoveryKey) ?? true,
        mqttDiscoveryPrefix:
            prefs.getString(_mqttPrefixKey) ?? 'homeassistant',
        mqttNodeId: prefs.getString(_mqttNodeKey) ?? 'security_agent',
      );
    } catch (_) {
      return MonitorSettings.defaults;
    }
  }

  @override
  Future<void> save(MonitorSettings settings) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_intervalKey, settings.intervalSeconds);
      await prefs.setInt(_confirmationsKey, settings.confirmations);
      await prefs.setBool(_alertsKey, settings.alertsEnabled);
      await prefs.setString(_webhookKey, settings.webhookUrl);
      await prefs.setBool(_mqttEnabledKey, settings.mqttEnabled);
      await prefs.setString(_mqttHostKey, settings.mqttHost);
      await prefs.setInt(_mqttPortKey, settings.mqttPort);
      await prefs.setString(_mqttUserKey, settings.mqttUsername);
      await prefs.setString(_mqttPasswordKey, settings.mqttPassword);
      await prefs.setBool(_mqttTlsKey, settings.mqttTls);
      await prefs.setBool(_mqttDiscoveryKey, settings.mqttDiscovery);
      await prefs.setString(_mqttPrefixKey, settings.mqttDiscoveryPrefix);
      await prefs.setString(_mqttNodeKey, settings.mqttNodeId);
    } catch (_) {
      // Persistence is best effort; the in-memory settings still apply.
    }
  }
}

class MemorySettingsStore implements SettingsStore {
  MemorySettingsStore([this._settings = MonitorSettings.defaults]);

  MonitorSettings _settings;

  @override
  Future<MonitorSettings> load() async => _settings;

  @override
  Future<void> save(MonitorSettings settings) async => _settings = settings;
}
