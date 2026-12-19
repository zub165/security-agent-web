import 'package:flutter_test/flutter_test.dart';
import 'package:security_agent/src/checks/checks_io.dart';

void main() {
  group('parseNetsh (Windows, locale independent)', () {
    test('English connected output', () {
      const out = '''
There is 1 interface on the system:

    Name                   : Wi-Fi
    Description            : Intel Wireless
    State                  : connected
    SSID                   : HomeNet
    BSSID                  : aa:bb:cc:dd:ee:ff
''';
      final result = parseNetsh(out);
      expect(result.connected, isTrue);
      expect(result.ssid, 'HomeNet');
    });

    test('Chinese connected output', () {
      const out = '''
    名称                   : WLAN
    状态                   : 已连接
    SSID                   : 我的网络
''';
      final result = parseNetsh(out);
      expect(result.connected, isTrue);
      expect(result.ssid, '我的网络');
    });

    test('disconnected output with no SSID', () {
      const out = '''
    Name                   : Wi-Fi
    State                  : disconnected
''';
      final result = parseNetsh(out);
      expect(result.connected, isFalse);
    });

    test('Chinese disconnected output', () {
      const out = '''
    状态                   : 未连接
''';
      expect(parseNetsh(out).connected, isFalse);
    });
  });

  group('parseNmcli (Linux)', () {
    test('connected', () {
      const out = '''GENERAL.STATE:100 (connected)
GENERAL.CONNECTION:OfficeWiFi''';
      final result = parseNmcli(out);
      expect(result.connected, isTrue);
      expect(result.ssid, 'OfficeWiFi');
    });

    test('disconnected state does not match "connected"', () {
      const out = '''GENERAL.STATE:30 (disconnected)
GENERAL.CONNECTION:''';
      expect(parseNmcli(out).connected, isFalse);
    });
  });

  group('parseAirportProfile (macOS system_profiler)', () {
    const connectedWithSsid = '''
          Status: Connected
          Current Network Information:
              HomeNet:
                PHY Mode: 802.11ac
                Channel: 112 (5GHz, 80MHz)
''';

    test('connected with visible SSID', () {
      final result = parseAirportProfile(connectedWithSsid);
      expect(result.connected, isTrue);
      expect(result.ssid, 'HomeNet');
    });

    test('redacted SSID is reported as empty, still connected', () {
      const redacted = '''
          Status: Connected
          Current Network Information:
              <redacted>:
                PHY Mode: 802.11ac
''';
      final result = parseAirportProfile(redacted);
      expect(result.connected, isTrue);
      expect(result.ssid, isEmpty);
    });

    test('off', () {
      const off = '''
          Status: Off
          Current Network Information:
''';
      final result = parseAirportProfile(off);
      expect(result.connected, isFalse);
    });

    test('missing status is inconclusive (null)', () {
      expect(parseAirportProfile('').connected, isNull);
    });
  });

  group('macOS fallbacks', () {
    test('parseIpconfigSummary active', () {
      const out = '''
  BSSID : aa:bb
        State : BOUND
  LinkStatusActive : TRUE
  SSID : <redacted>
''';
      final result = parseIpconfigSummary(out);
      expect(result.connected, isTrue);
      expect(result.ssid, isEmpty);
    });

    test('parseIpconfigSummary inactive', () {
      const out = '  LinkStatusActive : FALSE\n';
      expect(parseIpconfigSummary(out).connected, isFalse);
    });

    test('parseNetworksetup connected and not associated', () {
      expect(parseNetworksetup('Current Wi-Fi Network: Cafe\n').connected, isTrue);
      expect(
        parseNetworksetup('You are not associated with an AirPort network.\n')
            .connected,
        isFalse,
      );
    });

    test('parseIfconfig requires active plus inet', () {
      const active = '''
en1: flags=8863<UP>
	inet 192.168.4.26 netmask 0xfffffc00 broadcast 192.168.7.255
	status: active
''';
      final parsed = parseIfconfig(active);
      expect(parsed.connected, isTrue);
      expect(parsed.ip, '192.168.4.26');

      const inactive = 'en1: flags=8863\n\tstatus: inactive\n';
      expect(parseIfconfig(inactive).connected, isFalse);
    });
  });

  group('camera parsers', () {
    test('system_profiler camera names', () {
      const out = '''
Camera:

    FaceTime HD Camera (Built-in):

      Model ID: UVC Camera VendorID_1452 ProductID_34065
      Unique ID: 0x1460000005ac8511

    Ziphone Camera:

      Model ID: iPhone17,2
      Unique ID: 35B2FDE4-525D-49B2-B3C7-966400000001
''';
      final cameras = parseSystemProfilerCameras(out);
      expect(cameras, ['FaceTime HD Camera (Built-in)', 'Ziphone Camera']);
    });

    test('no cameras yields empty list', () {
      expect(parseSystemProfilerCameras('Camera:\n\n'), isEmpty);
    });

    test('powershell device list trims headers', () {
      const out = 'Name\nHD Webcam\nIntegrated Camera\n';
      expect(parsePowershellDevices(out), ['HD Webcam', 'Integrated Camera']);
    });
  });
}
