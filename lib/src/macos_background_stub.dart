// Web / non-IO fallback: macOS launch agents use dart:io.
const backgroundAgentLabel = 'com.securityagent.security-agent.background';

Future<bool> isMacosAgentRunning() async => false;

Future<bool> installMacosAgent({
  required String script,
  required int intervalSeconds,
  required int confirmations,
  required bool alertsEnabled,
  required String webhookUrl,
}) async =>
    false;

Future<bool> uninstallMacosAgent() async => false;
