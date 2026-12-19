import 'dart:io';

/// launchd label for the macOS background monitor.
const backgroundAgentLabel = 'com.securityagent.security-agent.background';

String _xmlEscape(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

String _home() => Platform.environment['HOME'] ?? '';

/// Folder holding the helper script, its state and logs.
String backgroundSupportDirPath() =>
    '${_home()}/Library/Application Support/Security Agent';

/// ~/Library/LaunchAgents/<label>.plist
String backgroundAgentPlistPath() =>
    '${_home()}/Library/LaunchAgents/$backgroundAgentLabel.plist';

/// Builds the launchd property list that runs [scriptPath] every
/// [intervalSeconds]. Pure so the XML can be unit-tested.
String buildBackgroundAgentPlist({
  required String scriptPath,
  required String logPath,
  required int intervalSeconds,
  required int confirmations,
  required bool alertsEnabled,
  required String webhookUrl,
  String label = backgroundAgentLabel,
  String bashPath = '/bin/bash',
}) {
  final interval = intervalSeconds.clamp(2, 3600);
  final confirm = confirmations.clamp(1, 10);
  final webhook = webhookUrl.trim();
  final args = <String>[
    bashPath,
    scriptPath,
    '--interval',
    '$interval',
    '--confirmations',
    '$confirm',
    '--alerts',
    alertsEnabled ? '1' : '0',
    if (webhook.isNotEmpty) ...['--webhook', webhook],
  ];

  final buffer = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln(
      '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" '
      '"http://www.apple.com/DTDs/PropertyList-1.0.dtd">',
    )
    ..writeln('<plist version="1.0">')
    ..writeln('<dict>')
    ..writeln('  <key>Label</key>')
    ..writeln('  <string>${_xmlEscape(label)}</string>')
    ..writeln('  <key>ProgramArguments</key>')
    ..writeln('  <array>');
  for (final arg in args) {
    buffer.writeln('    <string>${_xmlEscape(arg)}</string>');
  }
  buffer
    ..writeln('  </array>')
    ..writeln('  <key>RunAtLoad</key>')
    ..writeln('  <true/>')
    ..writeln('  <key>StartInterval</key>')
    ..writeln('  <integer>$interval</integer>')
    // launchd defaults to 10s between launches; keep the selected cadence.
    ..writeln('  <key>ThrottleInterval</key>')
    ..writeln('  <integer>$interval</integer>')
    ..writeln('  <key>ProcessType</key>')
    ..writeln('  <string>Background</string>')
    ..writeln('  <key>StandardOutPath</key>')
    ..writeln('  <string>${_xmlEscape(logPath)}</string>')
    ..writeln('  <key>StandardErrorPath</key>')
    ..writeln('  <string>${_xmlEscape(logPath)}</string>')
    ..writeln('</dict>')
    ..writeln('</plist>');
  return buffer.toString();
}

Future<int?> _uid() async {
  try {
    final result = await Process.run('id', ['-u']);
    if (result.exitCode == 0) return int.tryParse('${result.stdout}'.trim());
  } catch (_) {
    // fall through
  }
  return null;
}

/// True when the launchd agent plist exists and launchd has it loaded.
Future<bool> isMacosAgentRunning() async {
  try {
    if (!await File(backgroundAgentPlistPath()).exists()) return false;
    final uid = await _uid();
    if (uid == null) return false;
    final result = await Process.run(
      'launchctl',
      ['print', 'gui/$uid/$backgroundAgentLabel'],
    );
    return result.exitCode == 0;
  } catch (_) {
    return false;
  }
}

/// Installs the helper script and launch agent, then (re)loads it.
Future<bool> installMacosAgent({
  required String script,
  required int intervalSeconds,
  required int confirmations,
  required bool alertsEnabled,
  required String webhookUrl,
}) async {
  try {
    final baseDir = backgroundSupportDirPath();
    final stateDir = Directory('$baseDir/state');
    await stateDir.create(recursive: true);

    final scriptFile = File('$baseDir/background_monitor.sh');
    await scriptFile.writeAsString(script, flush: true);
    await Process.run('chmod', ['755', scriptFile.path]);

    final plistFile = File(backgroundAgentPlistPath());
    await plistFile.parent.create(recursive: true);
    await plistFile.writeAsString(
      buildBackgroundAgentPlist(
        scriptPath: scriptFile.path,
        logPath: '${stateDir.path}/launchd.log',
        intervalSeconds: intervalSeconds,
        confirmations: confirmations,
        alertsEnabled: alertsEnabled,
        webhookUrl: webhookUrl,
      ),
      flush: true,
    );

    final uid = await _uid();
    if (uid == null) return false;

    // Replace any existing agent so new settings take effect.
    await Process.run('launchctl', ['bootout', 'gui/$uid/$backgroundAgentLabel']);
    var result = await Process.run(
      'launchctl',
      ['bootstrap', 'gui/$uid', plistFile.path],
    );
    if (result.exitCode != 0) {
      // bootout is asynchronous; give launchd a moment before retrying.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      result = await Process.run(
        'launchctl',
        ['bootstrap', 'gui/$uid', plistFile.path],
      );
    }
    if (result.exitCode != 0) {
      stderr.writeln(
        'security_agent: launchctl bootstrap failed: ${result.stderr}',
      );
      return false;
    }
    return true;
  } catch (error) {
    stderr.writeln('security_agent: could not install background agent: $error');
    return false;
  }
}

/// Unloads the launch agent and removes its plist (state/logs are kept).
Future<bool> uninstallMacosAgent() async {
  try {
    final uid = await _uid();
    if (uid != null) {
      await Process.run(
        'launchctl',
        ['bootout', 'gui/$uid/$backgroundAgentLabel'],
      );
    }
    final plist = File(backgroundAgentPlistPath());
    if (await plist.exists()) await plist.delete();
    return !(await isMacosAgentRunning());
  } catch (_) {
    return false;
  }
}
