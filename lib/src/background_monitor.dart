import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'macos_background_stub.dart'
    if (dart.library.io) 'macos_background_io.dart' as macos;

const _channel = MethodChannel('com.securityagent.security_agent/checks');

/// Bundled launchd helper script for macOS.
const macosBackgroundScriptAsset = 'assets/background/macos_monitor.sh';

bool get _isAndroid =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

bool get _isMacos => !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

/// True on the platforms with a background monitor (Android, macOS).
bool get backgroundMonitoringSupported => _isAndroid || _isMacos;

/// Section heading used by the settings dialog.
String get backgroundMonitorSection =>
    _isMacos ? 'BACKGROUND · MACOS' : 'BACKGROUND · ANDROID';

/// Explains what runs while the app is closed, per platform.
String get backgroundMonitorDescription => _isMacos
    ? 'Launch agent keeps watching while the app is closed. Confirmed '
        'outages pop a notification and call your webhook.'
    : 'Foreground service keeps watching and notifies you on outages while '
        'the app is closed.';

/// Controls the persistent background monitor:
///  * Android — a foreground service (`SecurityMonitorService.kt`) that polls
///    every [intervalSeconds] and posts notifications.
///  * macOS — a launchd agent that runs
///    `assets/background/macos_monitor.sh` every [intervalSeconds] and posts
///    notifications plus webhook alerts.
class BackgroundMonitor {
  /// Whether the background monitor is currently active.
  static Future<bool> isRunning() async {
    if (_isAndroid) return (await _android<bool>('backgroundStatus')) ?? false;
    if (_isMacos) return macos.isMacosAgentRunning();
    return false;
  }

  /// Installs/starts (or reconfigures) the background monitor.
  static Future<bool> start({
    required int intervalSeconds,
    required int confirmations,
    required bool alertsEnabled,
    String webhookUrl = '',
  }) async {
    if (_isAndroid) {
      return await _android<bool>('startBackground', {
            'intervalSeconds': intervalSeconds,
            'confirmations': confirmations,
            'alertsEnabled': alertsEnabled,
          }) ??
          false;
    }
    if (_isMacos) {
      try {
        final script = await rootBundle.loadString(macosBackgroundScriptAsset);
        return await macos.installMacosAgent(
          script: script,
          intervalSeconds: intervalSeconds,
          confirmations: confirmations,
          alertsEnabled: alertsEnabled,
          webhookUrl: webhookUrl,
        );
      } catch (error) {
        debugPrint('security_agent: could not load background script: $error');
        return false;
      }
    }
    return false;
  }

  /// Stops and removes the background monitor.
  static Future<bool> stop() async {
    if (_isAndroid) return await _android<bool>('stopBackground') ?? false;
    if (_isMacos) return macos.uninstallMacosAgent();
    return false;
  }

  static Future<T?> _android<T>(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (error) {
      debugPrint('security_agent: $method failed: ${error.message}');
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
