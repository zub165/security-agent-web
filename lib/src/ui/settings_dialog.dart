import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../background_monitor.dart';
import '../settings.dart';
import '../theme.dart';

class SettingsDialog extends StatefulWidget {
  const SettingsDialog({super.key, required this.initial});

  final MonitorSettings initial;

  static Future<MonitorSettings?> show(
    BuildContext context,
    MonitorSettings initial,
  ) {
    return showDialog<MonitorSettings>(
      context: context,
      builder: (_) => SettingsDialog(initial: initial),
    );
  }

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late int _intervalStep;
  late double _confirmations;
  late bool _alerts;
  late final TextEditingController _webhook;

  late bool _mqttEnabled;
  late bool _mqttTls;
  late bool _mqttDiscovery;
  late final TextEditingController _mqttHost;
  late final TextEditingController _mqttPort;
  late final TextEditingController _mqttUser;
  late final TextEditingController _mqttPassword;
  late final TextEditingController _mqttPrefix;
  late final TextEditingController _mqttNode;

  bool _background = false;
  bool _backgroundInitial = false;
  bool _backgroundKnown = false;

  int get _interval => pollIntervalSteps[_intervalStep];

  /// Index of the preset closest to [seconds].
  static int _nearestStep(int seconds) {
    var best = 0;
    for (var i = 1; i < pollIntervalSteps.length; i++) {
      if ((pollIntervalSteps[i] - seconds).abs() <
          (pollIntervalSteps[best] - seconds).abs()) {
        best = i;
      }
    }
    return best;
  }

  static String _intervalLabel(int seconds) {
    if (seconds < 60) return '$seconds seconds';
    final minutes = seconds ~/ 60;
    return minutes == 1 ? '1 minute' : '$minutes minutes';
  }

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _intervalStep = _nearestStep(initial.intervalSeconds);
    _confirmations = initial.confirmations.toDouble().clamp(1, 10);
    _alerts = initial.alertsEnabled;
    _webhook = TextEditingController(text: initial.webhookUrl);

    _mqttEnabled = initial.mqttEnabled;
    _mqttTls = initial.mqttTls;
    _mqttDiscovery = initial.mqttDiscovery;
    _mqttHost = TextEditingController(text: initial.mqttHost);
    _mqttPort = TextEditingController(text: '${initial.mqttPort}');
    _mqttUser = TextEditingController(text: initial.mqttUsername);
    _mqttPassword = TextEditingController(text: initial.mqttPassword);
    _mqttPrefix = TextEditingController(text: initial.mqttDiscoveryPrefix);
    _mqttNode = TextEditingController(text: initial.mqttNodeId);

    if (backgroundMonitoringSupported) {
      BackgroundMonitor.isRunning().then((running) {
        if (!mounted) return;
        setState(() {
          _background = running;
          _backgroundInitial = running;
          _backgroundKnown = true;
        });
      });
    }
  }

  @override
  void dispose() {
    _webhook.dispose();
    _mqttHost.dispose();
    _mqttPort.dispose();
    _mqttUser.dispose();
    _mqttPassword.dispose();
    _mqttPrefix.dispose();
    _mqttNode.dispose();
    super.dispose();
  }

  static String _orDefault(String value, String fallback) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? fallback : trimmed;
  }

  void _save() {
    final port = int.tryParse(_mqttPort.text.trim());
    final settings = MonitorSettings(
      intervalSeconds: _interval,
      confirmations: _confirmations.round(),
      alertsEnabled: _alerts,
      webhookUrl: _webhook.text.trim(),
      mqttEnabled: _mqttEnabled,
      mqttHost: _orDefault(_mqttHost.text, 'localhost'),
      mqttPort: (port == null || port < 1 || port > 65535) ? 1883 : port,
      mqttUsername: _mqttUser.text.trim(),
      mqttPassword: _mqttPassword.text,
      mqttTls: _mqttTls,
      mqttDiscovery: _mqttDiscovery,
      mqttDiscoveryPrefix: _orDefault(_mqttPrefix.text, 'homeassistant'),
      mqttNodeId: _orDefault(_mqttNode.text, 'security_agent'),
    );

    // Until the running state is known the toggle is disabled, so saving
    // must not stop a monitor that may already be running.
    if (backgroundMonitoringSupported && _backgroundKnown) {
      if (_background) {
        unawaited(
          BackgroundMonitor.start(
            intervalSeconds: settings.intervalSeconds,
            confirmations: settings.confirmations,
            alertsEnabled: settings.alertsEnabled,
            webhookUrl: settings.webhookUrl,
          ),
        );
      } else if (_backgroundInitial) {
        unawaited(BackgroundMonitor.stop());
      }
    }

    Navigator.of(context).pop(settings);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.tune_rounded, size: 20, color: accentColor),
          SizedBox(width: 10),
          Expanded(
            child: Text('Monitoring settings', style: TextStyle(fontSize: 18)),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const _SectionLabel('POLLING'),
              _sliderHeader(
                'Poll interval',
                _intervalLabel(_interval),
              ),
              Slider(
                value: _intervalStep.toDouble(),
                min: 0,
                max: (pollIntervalSteps.length - 1).toDouble(),
                divisions: pollIntervalSteps.length - 1,
                label: _intervalLabel(_interval),
                onChanged: (value) =>
                    setState(() => _intervalStep = value.round()),
              ),
              const _Helper('How often every check is polled.'),
              const SizedBox(height: 12),
              _sliderHeader(
                'Confirmations before alerting',
                '${_confirmations.round()} reading${_confirmations.round() == 1 ? '' : 's'}',
              ),
              Slider(
                value: _confirmations,
                min: 1,
                max: 10,
                divisions: 9,
                onChanged: (value) => setState(() => _confirmations = value),
              ),
              const _Helper(
                'A change must be seen this many polls in a row before it '
                'counts, so a single dropped packet will not alert you.',
              ),
              const SizedBox(height: 18),
              const _SectionLabel('ALERTS'),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _alerts,
                onChanged: (value) => setState(() => _alerts = value),
                title: const Text('Alerts', style: TextStyle(fontSize: 14.5)),
                subtitle: const Text(
                  'In-app banner, alert sound, haptics and webhook.',
                  style: TextStyle(fontSize: 12.5, color: mutedText),
                ),
              ),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: _field(
                      controller: _webhook,
                      label: 'Webhook URL (optional)',
                      hint: 'https://hooks.slack.com/services/…',
                      keyboardType: TextInputType.url,
                    ),
                  ),
                ],
              ),
              const _Helper(
                'Generic JSON, Slack, Discord, or a Home Assistant '
                '/api/webhook/... URL.',
              ),
              const SizedBox(height: 18),
              const _SectionLabel('HOME ASSISTANT · MQTT'),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _mqttEnabled,
                onChanged: (value) => setState(() => _mqttEnabled = value),
                title: const Text(
                  'Publish to MQTT broker',
                  style: TextStyle(fontSize: 14.5),
                ),
                subtitle: const Text(
                  'Publishes status and Home Assistant discovery sensors.',
                  style: TextStyle(fontSize: 12.5, color: mutedText),
                ),
              ),
              if (_mqttEnabled) ...[
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: _field(
                        controller: _mqttHost,
                        label: 'Broker host',
                        hint: '192.168.1.10',
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: _field(
                        controller: _mqttPort,
                        label: 'Port',
                        hint: '1883',
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
                if (kIsWeb) ...[
                  const SizedBox(height: 6),
                  const _Helper(
                    'Web builds connect over MQTT/WebSockets using '
                    'ws://host:port/mqtt. You can also enter a full '
                    'ws:// or wss:// URL as the host.',
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _field(
                        controller: _mqttUser,
                        label: 'Username',
                        hint: 'optional',
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _field(
                        controller: _mqttPassword,
                        label: 'Password',
                        hint: 'optional',
                        obscure: true,
                      ),
                    ),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _mqttTls,
                  onChanged: (value) => setState(() => _mqttTls = value),
                  title: const Text('TLS', style: TextStyle(fontSize: 14)),
                  subtitle: const Text(
                    'mqtts:// on native, wss:// on web.',
                    style: TextStyle(fontSize: 12, color: mutedText),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _mqttDiscovery,
                  onChanged: (value) =>
                      setState(() => _mqttDiscovery = value),
                  title: const Text(
                    'Home Assistant discovery',
                    style: TextStyle(fontSize: 14),
                  ),
                  subtitle: const Text(
                    'Auto-creates a connectivity binary_sensor per check.',
                    style: TextStyle(fontSize: 12, color: mutedText),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: _field(
                        controller: _mqttPrefix,
                        label: 'Discovery prefix',
                        hint: 'homeassistant',
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _field(
                        controller: _mqttNode,
                        label: 'Node ID',
                        hint: 'security_agent',
                      ),
                    ),
                  ],
                ),
                const _Helper(
                  'Topics: <node>/<check>/state, <node>/<check>/attributes and '
                  '<node>/availability (LWT).',
                ),
              ],
              if (backgroundMonitoringSupported) ...[
              const SizedBox(height: 18),
              _SectionLabel(backgroundMonitorSection),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _background,
                onChanged: _backgroundKnown
                    ? (value) => setState(() => _background = value)
                    : null,
                title: const Text(
                  'Background monitoring',
                  style: TextStyle(fontSize: 14.5),
                ),
                subtitle: Text(
                  backgroundMonitorDescription,
                  style: const TextStyle(fontSize: 12.5, color: mutedText),
                ),
              ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }

  Widget _sliderHeader(String label, String value) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
          ),
        ),
        Text(
          value,
          style: const TextStyle(
            fontSize: 13,
            color: accentColor,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  Widget _field({
    required TextEditingController controller,
    required String label,
    String? hint,
    TextInputType? keyboardType,
    bool obscure = false,
  }) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      obscureText: obscure,
      autocorrect: false,
      enableSuggestions: !obscure,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        isDense: true,
        labelStyle: const TextStyle(fontSize: 13.5),
        hintStyle: const TextStyle(fontSize: 13, color: Color(0xFF4B5A6D)),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
      ),
      style: const TextStyle(fontSize: 13.5),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 1.1,
          color: Color(0xFF5B6B7F),
        ),
      ),
    );
  }
}

class _Helper extends StatelessWidget {
  const _Helper(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        text,
        style: const TextStyle(fontSize: 12, color: mutedText, height: 1.4),
      ),
    );
  }
}
