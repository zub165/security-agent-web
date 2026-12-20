import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show MethodChannel, MissingPluginException, PlatformException;

import 'check.dart';

const _channelName = 'com.securityagent.security_agent/checks';
const _channel = MethodChannel(_channelName);

String get platformLabel {
  if (Platform.isMacOS) return 'macOS';
  if (Platform.isWindows) return 'Windows';
  if (Platform.isLinux) return 'Linux';
  if (Platform.isAndroid) return 'Android';
  if (Platform.isIOS) return 'iOS';
  return Platform.operatingSystem;
}

String get platformNote {
  if (Platform.isAndroid) {
    return 'Android reports Wi-Fi state through the system service; SSID needs permission.';
  }
  if (Platform.isIOS) {
    return 'iOS reports Wi-Fi from the en0 interface; the network name is not '
        'exposed without a special entitlement.';
  }
  return 'Reads Wi-Fi and camera state from this machine.';
}

List<SecurityCheck> createChecks() {
  if (Platform.isAndroid) {
    return <SecurityCheck>[AndroidWifiCheck(), AndroidCameraCheck()];
  }
  if (Platform.isIOS) {
    return <SecurityCheck>[IosWifiCheck(), AndroidCameraCheck()];
  }
  if (Platform.isMacOS) {
    return <SecurityCheck>[_DarwinWifi(), _DarwinCamera()];
  }
  if (Platform.isWindows) {
    return <SecurityCheck>[_WindowsWifi(), _WindowsCamera()];
  }
  if (Platform.isLinux) {
    return <SecurityCheck>[_LinuxWifi(), _LinuxCamera()];
  }
  return <SecurityCheck>[_UnsupportedCheck()];
}

// ---------------------------------------------------------------------------
// Process helpers
// ---------------------------------------------------------------------------
class _Cmd {
  const _Cmd(this.code, this.out);
  final int code;
  final String out;
}

Future<_Cmd> _run(String exe, List<String> args, {int timeoutSeconds = 8}) async {
  try {
    final result = await Process.run(exe, args)
        .timeout(Duration(seconds: timeoutSeconds));
    return _Cmd(result.exitCode, '${result.stdout}${result.stderr}');
  } on TimeoutException {
    return const _Cmd(127, 'timed out');
  } on ProcessException catch (e) {
    return _Cmd(127, e.message);
  }
}

/// Null when a TCP connection to a public resolver succeeds.
Future<String?> _internetProblem() async {
  try {
    final socket = await Socket.connect('1.1.1.1', 53,
        timeout: const Duration(milliseconds: 2500));
    socket.destroy();
    return null;
  } on SocketException {
    return 'no internet route';
  } on TimeoutException {
    return 'internet probe timed out';
  }
}

// ---------------------------------------------------------------------------
// Pure parsers (kept public for tests)
// ---------------------------------------------------------------------------
final _stateRe = RegExp(
  r'^\s*(?:State|状态|狀態|상태)\s*:\s*(.+)$',
  multiLine: true,
);
final _ssidRe = RegExp(r'^\s*SSID\s*:\s*(.+)$', multiLine: true);

/// Parses `netsh wlan show interfaces` without relying on a UI language.
({bool connected, String ssid}) parseNetsh(String text) {
  final state = _stateRe.firstMatch(text);
  final ssid = _ssidRe.firstMatch(text)?.group(1)?.trim() ?? '';
  if (state != null) {
    final value = state.group(1)!.toLowerCase();
    if (value.contains('disconnect') || value.contains('未连接') ||
        value.contains('断开')) {
      return (connected: false, ssid: '');
    }
    if (value.contains('connected') || value.contains('已连接') ||
        value.contains('连接') || value.contains('연결')) {
      return (connected: true, ssid: ssid);
    }
  }
  return (connected: ssid.isNotEmpty, ssid: ssid);
}

/// Parses `nmcli -t -f GENERAL.STATE,GENERAL.CONNECTION device show IFACE`.
({bool connected, String ssid}) parseNmcli(String text) {
  var state = '';
  var connection = '';
  for (final line in text.split('\n')) {
    final index = line.indexOf(':');
    if (index < 0) continue;
    final key = line.substring(0, index).trim();
    final value = line.substring(index + 1).trim();
    if (key == 'GENERAL.STATE') state = value;
    if (key == 'GENERAL.CONNECTION') connection = value;
  }
  final connected = state.contains('connected') &&
      !state.contains('disconnected') &&
      state.isNotEmpty;
  return (connected: connected, ssid: connected ? connection : '');
}

/// Parses `system_profiler SPAirPortDataType`. `connected` is null if unclear.
({bool? connected, String ssid}) parseAirportProfile(String text) {
  bool? connected;
  final lines = text.split('\n');
  for (final line in lines) {
    final trimmed = line.trim();
    if (trimmed.toLowerCase().startsWith('status:')) {
      final value = trimmed.split(':').last.trim().toLowerCase();
      if (value.startsWith('connected')) connected = true;
      if (value.startsWith('off') || value.startsWith('not connected')) {
        connected = false;
      }
      break;
    }
  }
  if (connected == null) return (connected: null, ssid: '');

  var ssid = '';
  for (var i = 0; i < lines.length; i++) {
    if (!lines[i].contains('Current Network Information')) continue;
    for (var j = i + 1; j < lines.length && j < i + 12; j++) {
      final follow = lines[j];
      if (follow.trim().isEmpty) continue;
      if (!follow.trimRight().endsWith(':')) break;
      final candidate = follow.trim().substring(0, follow.trim().length - 1);
      // macOS 14+ redacts the SSID without Location permission.
      if (candidate.isNotEmpty && candidate != '<redacted>') ssid = candidate;
      break;
    }
    break;
  }
  return (connected: connected, ssid: ssid);
}

/// Parses `ipconfig getsummary <iface>`.
({bool? connected, String ssid}) parseIpconfigSummary(String text) {
  final active =
      RegExp(r'LinkStatusActive\s*:\s*(TRUE|FALSE)', caseSensitive: false)
          .firstMatch(text);
  final ssidMatch =
      RegExp(r'^\s*SSID\s*:\s*(.+)$', multiLine: true).firstMatch(text);
  var ssid = ssidMatch?.group(1)?.trim() ?? '';
  if (ssid == '<redacted>') ssid = '';
  if (active == null) return (connected: null, ssid: ssid);
  return (connected: active.group(1)!.toUpperCase() == 'TRUE', ssid: ssid);
}

/// Parses `networksetup -getairportnetwork <iface>`.
({bool connected, String ssid}) parseNetworksetup(String text) {
  final match = RegExp(r'Current Wi-Fi Network:\s*(.+)').firstMatch(text);
  if (match != null) {
    return (connected: true, ssid: match.group(1)!.trim());
  }
  return (connected: false, ssid: '');
}

/// Parses `ifconfig <iface>`: active link plus a routable IPv4 address.
({bool connected, String ip}) parseIfconfig(String text) {
  final active = RegExp(r'^\s*status:\s*active', multiLine: true).hasMatch(text);
  final ip = RegExp(r'^\s*inet\s+(\d+\.\d+\.\d+\.\d+)', multiLine: true)
      .firstMatch(text)
      ?.group(1) ??
      '';
  return (connected: active && ip.isNotEmpty, ip: ip);
}

/// Camera names from `system_profiler SPCameraDataType`.
List<String> parseSystemProfilerCameras(String text) {
  final cameras = <String>[];
  for (final line in text.split('\n')) {
    if (RegExp(r'^\s{4}\S.*:\s*$').hasMatch(line)) {
      final name = line.trim().replaceFirst(RegExp(r':$'), '').trim();
      if (name.isNotEmpty && name.toLowerCase() != 'camera') cameras.add(name);
    }
  }
  if (cameras.isEmpty) {
    final count = RegExp(r'^\s*Model ID:', multiLine: true).allMatches(text).length;
    for (var i = 0; i < count; i++) {
      cameras.add('camera');
    }
  }
  return cameras;
}

List<String> parsePowershellDevices(String text) {
  return text
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.isNotEmpty && line.toLowerCase() != 'name')
      .toList();
}

// ---------------------------------------------------------------------------
// macOS
// ---------------------------------------------------------------------------
class _DarwinWifi extends SecurityCheck {
  String? _iface;
  DateTime? _profileAt;
  String? _profile;

  @override
  String get id => 'wifi';
  @override
  String get label => 'Wi-Fi';
  @override
  IconData get icon => Icons.wifi_rounded;

  Future<String> _interface() async {
    if (_iface != null) return _iface!;
    final ports = await _run('networksetup', ['-listallhardwareports']);
    for (final block in ports.out.split('Hardware Port:')) {
      if (RegExp(r'Wi-?Fi|AirPort', caseSensitive: false).hasMatch(block)) {
        final match = RegExp(r'Device:\s*(\S+)').firstMatch(block);
        if (match != null) return _iface = match.group(1)!;
      }
    }
    final route = await _run('route', ['-n', 'get', 'default']);
    final match = RegExp(r'interface:\s*(\S+)').firstMatch(route.out);
    return _iface = match?.group(1) ?? 'en0';
  }

  Future<String?> _profileText() async {
    final now = DateTime.now();
    if (_profile != null &&
        _profileAt != null &&
        now.difference(_profileAt!) < const Duration(seconds: 30)) {
      return _profile;
    }
    final result = await _run('system_profiler', ['SPAirPortDataType'],
        timeoutSeconds: 15);
    if (result.code != 0) return null;
    _profileAt = now;
    return _profile = result.out;
  }

  @override
  Future<CheckResult> run() async {
    final started = DateTime.now();
    final iface = await _interface();

    final profile = await _profileText();
    final ({bool? connected, String ssid}) parsed = profile == null
        ? (connected: null, ssid: '')
        : parseAirportProfile(profile);
    bool? connected = parsed.connected;
    var ssid = parsed.ssid;

    if (connected == null) {
      final summary = await _run('ipconfig', ['getsummary', iface]);
      final parsedSummary = parseIpconfigSummary(summary.out);
      connected = parsedSummary.connected;
      if (ssid.isEmpty) ssid = parsedSummary.ssid;
    }
    if (connected == null) {
      // Only trust ifconfig when it positively shows a routable address.
      final cfg = await _run('ifconfig', [iface]);
      final parsedIf = parseIfconfig(cfg.out);
      if (parsedIf.connected) {
        connected = true;
        if (ssid.isEmpty) ssid = parsedIf.ip;
      }
    }
    if (connected == null) {
      // networksetup is last: on macOS 14+ it reports "not associated"
      // without Location permission even when Wi-Fi is connected.
      final ns = await _run('networksetup', ['-getairportnetwork', iface]);
      connected = parseNetworksetup(ns.out).connected;
    }

    if (connected != true) {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.offline,
        checkedAt: started,
        detail: 'Not connected · $iface',
      );
    }

    final where = ssid.isEmpty ? 'Wi-Fi network' : ssid;
    final problem = await _internetProblem();
    return CheckResult(
      id: id,
      label: label,
      state: problem == null ? CheckState.online : CheckState.degraded,
      checkedAt: started,
      detail: problem == null ? '$where · $iface' : '$where · $iface · $problem',
    );
  }
}

class _DarwinCamera extends SecurityCheck {
  DateTime? _cachedAt;
  CheckResult? _cached;

  @override
  String get id => 'camera';
  @override
  String get label => 'Camera';
  @override
  IconData get icon => Icons.videocam_rounded;

  @override
  Future<CheckResult> run() async {
    final now = DateTime.now();
    if (_cached != null &&
        _cachedAt != null &&
        now.difference(_cachedAt!) < const Duration(seconds: 60)) {
      return CheckResult(
        id: id,
        label: label,
        state: _cached!.state,
        checkedAt: now,
        detail: _cached!.detail,
      );
    }

    final result =
        await _run('system_profiler', ['SPCameraDataType'], timeoutSeconds: 25);
    if (result.code != 0) {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'Camera enumeration failed',
      );
    }
    final cameras = parseSystemProfilerCameras(result.out);
    final checked = CheckResult(
      id: id,
      label: label,
      state: cameras.isEmpty ? CheckState.offline : CheckState.online,
      checkedAt: now,
      detail: cameras.isEmpty ? 'No camera detected' : cameras.join(', '),
    );
    _cachedAt = now;
    _cached = checked;
    return checked;
  }
}

// ---------------------------------------------------------------------------
// Windows
// ---------------------------------------------------------------------------
class _WindowsWifi extends SecurityCheck {
  @override
  String get id => 'wifi';
  @override
  String get label => 'Wi-Fi';
  @override
  IconData get icon => Icons.wifi_rounded;

  @override
  Future<CheckResult> run() async {
    final now = DateTime.now();
    final result =
        await _run('netsh', ['wlan', 'show', 'interfaces'], timeoutSeconds: 10);
    if (result.code != 0) {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'netsh is unavailable',
      );
    }
    final parsed = parseNetsh(result.out);
    if (!parsed.connected) {
      final radio = RegExp(r'(?:Radio status|无线电状态)\s*:\s*(.+)')
          .firstMatch(result.out);
      final radioOff = radio != null &&
          radio.group(1)!.toLowerCase().contains('off');
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.offline,
        checkedAt: now,
        detail: radioOff ? 'Wi-Fi radio is off' : 'Not connected',
      );
    }
    final detail = parsed.ssid.isEmpty ? 'Wi-Fi network' : parsed.ssid;
    return CheckResult(
      id: id,
      label: label,
      state: CheckState.online,
      checkedAt: now,
      detail: detail,
    );
  }
}

class _WindowsCamera extends SecurityCheck {
  @override
  String get id => 'camera';
  @override
  String get label => 'Camera';
  @override
  IconData get icon => Icons.videocam_rounded;

  @override
  Future<CheckResult> run() async {
    final now = DateTime.now();
    final result = await _run(
      'powershell',
      [
        '-NoProfile',
        '-Command',
        'Get-PnpDevice -Class Camera -Status OK | '
            'Select-Object -ExpandProperty FriendlyName',
      ],
      timeoutSeconds: 20,
    );
    if (result.code != 0) {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'PowerShell query failed',
      );
    }
    final devices = parsePowershellDevices(result.out);
    return CheckResult(
      id: id,
      label: label,
      state: devices.isEmpty ? CheckState.offline : CheckState.online,
      checkedAt: now,
      detail: devices.isEmpty ? 'No camera device reported' : devices.join(', '),
    );
  }
}

// ---------------------------------------------------------------------------
// Linux
// ---------------------------------------------------------------------------
class _LinuxWifi extends SecurityCheck {
  @override
  String get id => 'wifi';
  @override
  String get label => 'Wi-Fi';
  @override
  IconData get icon => Icons.wifi_rounded;

  Future<String> _interface() async {
    final status = await _run('nmcli', ['-t', '-f', 'DEVICE,TYPE', 'device', 'status']);
    if (status.code == 0) {
      for (final line in status.out.split('\n')) {
        final parts = line.split(':');
        if (parts.length >= 2 && parts[1].trim() == 'wifi') {
          return parts[0].trim();
        }
      }
    }
    try {
      for (final entity in Directory('/sys/class/net').listSync()) {
        final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (name.startsWith('wl') || name.startsWith('wlan')) return name;
      }
    } on FileSystemException {
      // ignore
    }
    return '';
  }

  @override
  Future<CheckResult> run() async {
    final now = DateTime.now();
    final iface = await _interface();
    if (iface.isNotEmpty) {
      final result = await _run(
        'nmcli',
        ['-t', '-f', 'GENERAL.STATE,GENERAL.CONNECTION', 'device', 'show', iface],
      );
      if (result.code == 0 && result.out.contains('GENERAL.STATE')) {
        final parsed = parseNmcli(result.out);
        return CheckResult(
          id: id,
          label: label,
          state: parsed.connected ? CheckState.online : CheckState.offline,
          checkedAt: now,
          detail: parsed.connected
              ? '${parsed.ssid.isEmpty ? 'Wi-Fi network' : parsed.ssid} · $iface'
              : 'Not connected · $iface',
        );
      }
    }
    final iw = await _run('iwgetid', ['-r']);
    if (iw.code == 0 && iw.out.trim().isNotEmpty) {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.online,
        checkedAt: now,
        detail: iw.out.trim(),
      );
    }
    return CheckResult(
      id: id,
      label: label,
      state: CheckState.unknown,
      checkedAt: now,
      detail: 'No Wi-Fi tool available (nmcli/iwgetid)',
    );
  }
}

class _LinuxCamera extends SecurityCheck {
  @override
  String get id => 'camera';
  @override
  String get label => 'Camera';
  @override
  IconData get icon => Icons.videocam_rounded;

  @override
  Future<CheckResult> run() async {
    final now = DateTime.now();
    final devices = <String>[];
    try {
      for (final entity in Directory('/dev').listSync()) {
        final path = entity.path;
        if (path.contains('/video')) devices.add(path);
      }
    } on FileSystemException {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'Cannot read /dev',
      );
    }
    devices.sort();
    return CheckResult(
      id: id,
      label: label,
      state: devices.isEmpty ? CheckState.offline : CheckState.online,
      checkedAt: now,
      detail: devices.isEmpty ? 'No /dev/video* device' : devices.join(', '),
    );
  }
}

// ---------------------------------------------------------------------------
// Android (native side in MainActivity.kt)
// ---------------------------------------------------------------------------
class AndroidWifiCheck extends SecurityCheck {
  bool _permissionGranted = true;

  @override
  String get id => 'wifi';
  @override
  String get label => 'Wi-Fi';
  @override
  IconData get icon => Icons.wifi_rounded;

  @override
  bool get needsPermission => !_permissionGranted;

  @override
  Future<bool> requestPermission() async {
    try {
      final granted =
          await _channel.invokeMethod<bool>('requestWifiPermission') ?? false;
      _permissionGranted = granted;
      return granted;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<CheckResult> run() async {
    final now = DateTime.now();
    Map<String, dynamic>? data;
    try {
      data = await _channel.invokeMapMethod<String, dynamic>('wifi');
    } on PlatformException {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'Android Wi-Fi service unavailable',
      );
    }
    if (data == null) {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'No response from Android Wi-Fi service',
      );
    }

    _permissionGranted = data['permission'] == true;
    final enabled = data['wifiEnabled'] == true;
    final connected = data['connected'] == true;
    final validated = data['validated'] == true;
    var ssid = (data['ssid'] as String?) ?? '';
    if (ssid == '<unknown ssid>' || ssid == 'unknown') ssid = '';

    final parts = <String>[
      if (ssid.isNotEmpty) ssid,
      'Android',
      if (!_permissionGranted) 'SSID hidden (permission needed)',
      if (connected && !validated) 'no validated internet',
    ];

    final state = !enabled
        ? CheckState.offline
        : !connected
            ? CheckState.offline
            : validated
                ? CheckState.online
                : CheckState.degraded;

    return CheckResult(
      id: id,
      label: label,
      state: state,
      checkedAt: now,
      detail: !enabled
          ? 'Wi-Fi radio is off'
          : !connected
              ? 'Not connected to a Wi-Fi network'
              : parts.join(' · '),
    );
  }
}

// ---------------------------------------------------------------------------
// iOS (camera count comes from AppDelegate.swift over the same channel)
// ---------------------------------------------------------------------------
class IosWifiCheck extends SecurityCheck {
  @override
  String get id => 'wifi';
  @override
  String get label => 'Wi-Fi';
  @override
  IconData get icon => Icons.wifi_rounded;

  @override
  Future<CheckResult> run() async {
    final now = DateTime.now();
    List<NetworkInterface> interfaces;
    try {
      interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
    } on SocketException {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'Network interfaces unavailable',
      );
    }
    final wifi = interfaces.where((i) => i.name == 'en0').firstOrNull;
    final address = wifi?.addresses
        .where((a) => !a.isLinkLocal && !a.isLoopback)
        .firstOrNull
        ?.address;
    if (address == null) {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.offline,
        checkedAt: now,
        detail: 'Not connected to a Wi-Fi network',
      );
    }
    final problem = await _internetProblem();
    return CheckResult(
      id: id,
      label: label,
      state: problem == null ? CheckState.online : CheckState.degraded,
      checkedAt: now,
      detail: problem == null
          ? 'Wi-Fi network · $address'
          : 'Wi-Fi network · $address · $problem',
    );
  }
}

/// Native camera count (Android `CameraManager`, iOS `AVCaptureDevice`).
class AndroidCameraCheck extends SecurityCheck {
  @override
  String get id => 'camera';
  @override
  String get label => 'Camera';
  @override
  IconData get icon => Icons.videocam_rounded;

  @override
  Future<CheckResult> run() async {
    final now = DateTime.now();
    Map<String, dynamic>? data;
    try {
      data = await _channel.invokeMapMethod<String, dynamic>('camera');
    } on PlatformException {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'Camera service unavailable',
      );
    } on MissingPluginException {
      return CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: now,
        detail: 'Camera service unavailable',
      );
    }
    final count = (data?['count'] as num?)?.toInt() ?? 0;
    return CheckResult(
      id: id,
      label: label,
      state: count > 0 ? CheckState.online : CheckState.offline,
      checkedAt: now,
      detail: count > 0
          ? '$count camera${count == 1 ? '' : 's'} detected'
          : 'No camera hardware reported',
    );
  }
}

class _UnsupportedCheck extends SecurityCheck {
  @override
  String get id => 'platform';
  @override
  String get label => 'Platform';
  @override
  IconData get icon => Icons.devices_other_rounded;

  @override
  Future<CheckResult> run() async => CheckResult(
        id: id,
        label: label,
        state: CheckState.unknown,
        checkedAt: DateTime.now(),
        detail: 'Unsupported platform: ${Platform.operatingSystem}',
      );
}
