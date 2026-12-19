# Security Agent

A cross-platform Flutter app that watches **Wi-Fi** and **camera** availability,
confirms real state changes, and alerts you. Runs on **web**, **macOS** (desktop
"OS"), and **Android**.

The chat's original Python snippet mixed Windows (`netsh`) and Linux
(`/dev/video*`) commands, looked for a Chinese-localised key, and never
integrated with MQTT. This project is the working application built from that
idea; the earlier Python agent is kept, fixed, under `python_reference/`.

## Features

- **Checks**
  - Wi-Fi connectivity, with an internet-reachability probe (connected but no
    internet is reported as `degraded`, not `online`).
  - Camera presence (built-in / attached devices).
- **No false alarms**
  - First reading is a silent baseline.
  - A change must be seen `confirmations` polls in a row (default 2) before it
    counts, so one dropped sample does not alert.
  - `unknown` (probe failed) is displayed but never treated as an outage.
- **Alerts**
  - In-app banner, alert sound and haptic on outages, plus an optional webhook
    (generic JSON, Slack, Discord, or Home Assistant `/api/webhook/...`).
  - 60-second cooldown per check and kind.
  - Recovery events are recorded and announced.
- **Dashboard**
  - Overall status, per-check cards, event timeline, pause/resume, check-now.
  - Persisted settings: poll interval (2–60 s), confirmations (1–5), alerts
    on/off, webhook URL.

## Run it

```bash
flutter pub get

flutter run -d chrome        # Web
flutter run -d macos         # macOS desktop
flutter run -d <device-id>   # Android (use `flutter devices` to list)
```

Build artifacts:

```bash
flutter build web            # build/web
flutter build macos          # build/macos/Build/Products/Release/security_agent.app
flutter build apk --debug    # build/app/outputs/flutter-apk/app-debug.apk
```

Tests and static analysis:

```bash
flutter analyze              # no issues
flutter test                 # 33 tests
```

## What each platform can read

| Platform | Wi-Fi | Camera | Notes |
|---|---|---|---|
| macOS | `system_profiler SPAirPortDataType`, fallback `ipconfig getsummary`, `ifconfig`, `networksetup` | `system_profiler SPCameraDataType` | macOS 14+ redacts the SSID unless Location is granted to the app; it then shows `Wi-Fi network · en1`. App Sandbox is disabled in the entitlements so system tools can be queried. |
| Android | `WifiManager` + `ConnectivityManager` in `MainActivity.kt` | `CameraManager.cameraIdList` | SSID is hidden until `ACCESS_FINE_LOCATION` (and `NEARBY_WIFI_DEVICES` on Android 13+) is granted; the dashboard shows a "Grant Wi-Fi permission" banner. |
| Web | `navigator.onLine` + Network Information API (`connection.type`) | `navigator.mediaDevices.enumerateDevices()` (`videoinput`) | Browsers cannot expose the Wi-Fi SSID. Camera labels appear only after the browser is granted camera permission. |

Desktop code paths for Windows (`netsh`, PowerShell) and Linux (`nmcli`,
`/dev/video*`) are implemented in `lib/src/checks/checks_io.dart`, but the
Windows/Linux runners were not generated. Add them with:

```bash
flutter create --platforms=windows,linux .
```

## Alert rules

```
baseline (first good reading)  -> no alert
state == confirmed state       -> pending reset
state != confirmed state       -> pending += 1
pending >= confirmations       -> confirm change, write event, alert
state == unknown               -> ignored for transitions
```

If a reading flips back before reaching the confirmation count, the pending
counter resets and nothing is recorded.

### Webhook payload

Generic endpoints receive:

```json
{
  "source": "security-agent",
  "title": "Wi-Fi offline",
  "message": "Wi-Fi went offline. Not connected · en1",
  "urgent": true,
  "timestamp": "2026-12-18T21:30:00.000Z"
}
```

Slack hosts (`hooks.slack.com`) get `{"text": "*Wi-Fi offline*\n..."}` and Discord
webhooks get `{"content": "**Wi-Fi offline**\n..."}`.

### Home Assistant without MQTT

Home Assistant supports webhook triggers directly. Point the webhook URL at
`http://<home-assistant>:8123/api/webhook/security_agent` and add:

```yaml
automation:
  - alias: Security Agent alert
    trigger:
      platform: webhook
      webhook_id: security_agent
      allowed_methods: [POST]
      local_only: false
    action:
      service: notify.notify
      data:
        title: "{{ trigger.json.title }}"
        message: "{{ trigger.json.message }}"
```

## Project layout

```
lib/main.dart                       App entry + Material theme wiring
lib/src/theme.dart                  Colors and dark theme
lib/src/checks/check.dart           CheckState, CheckResult, SecurityEvent, SecurityCheck
lib/src/checks/checks.dart          Platform facade (conditional imports)
lib/src/checks/checks_io.dart       macOS/Windows/Linux/Android checks + parsers
lib/src/checks/checks_web.dart      Web checks (package:web + JS interop)
lib/src/checks/checks_stub.dart     Fallback for unknown platforms
lib/src/monitor_controller.dart     Polling, confirmation, events, alert dispatch
lib/src/alerts.dart                 Webhook client (Slack/Discord/generic)
lib/src/settings.dart               Settings model + shared_preferences store
lib/src/format.dart                 Relative time / uptime formatting
lib/src/ui/dashboard_page.dart      Dashboard screen
lib/src/ui/status_card.dart         Status pill and check card
lib/src/ui/events_panel.dart        Event timeline
lib/src/ui/settings_dialog.dart     Settings dialog
android/app/src/main/kotlin/.../MainActivity.kt   Native Wi-Fi/camera bridge
test/parsers_test.dart              Platform output parsers
test/monitor_controller_test.dart   State machine, alerts, settings
test/widget_test.dart               Dashboard, settings dialog, pause
python_reference/                   Optional Python agent (MQTT + HA discovery)
```

## Known limits / possible next steps

- The Flutter app only polls while it is open; it has no background service or
  push notification when closed. For 24/7 monitoring on a server, the Python
  reference agent runs headless and can publish to MQTT.
- The Flutter app sends alerts via webhook, not MQTT. MQTT + Home Assistant
  discovery lives in `python_reference/`.
- macOS SSID visibility depends on Location permission; without it the app
  reports connectivity and interface but not the network name.
- Android runtime permission state is checked on every Wi-Fi poll; if the user
  denies "Don't ask again", the grant button becomes a no-op until enabled in
  system settings.
