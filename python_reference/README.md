# Python reference agent (optional)

This is the earlier headless Python version of Security Agent. It is **not**
used by the Flutter app; it is kept because it adds two things the app does
not: a long-running service loop and an MQTT / Home Assistant discovery bridge.

Tested on macOS with Python 3.13, standard library only (MQTT needs
`paho-mqtt`).

## Run

```bash
cd python_reference
python3 -m security_agent --once          # one poll, exits 1 if anything is not online
python3 -m security_agent --once --json   # machine-readable snapshot
python3 -m security_agent                 # continuous loop + local dashboard
python3 -m security_agent --test-alert    # test desktop notification
python3 -m security_agent --list-checks
python3 -m security_agent --help
```

Run continuously:

```bash
python3 -m security_agent --interval 15 --quiet
```

The dashboard is served at `http://127.0.0.1:8787/` (JSON at `/api/status`).
Events are appended to `logs/security_events.jsonl`, and the last confirmed
state is saved to `logs/security_state.json`.

## Configuration

Defaults work out of the box. To customise, copy `config.example.toml` to
`config.toml` in this directory (or pass `--config path`). Highlights:

- `interval_seconds`, `confirmations` — polling cadence and debounce.
- `[wifi] require_internet`, `interface` (auto-detected when empty).
- `[camera] network_cameras = ["192.168.1.50:554", "front-door.local"]` —
  extra TCP probes for IP cameras / NVRs.
- `[alerts] webhook_url`, `webhook_kind` (`generic`/`slack`/`discord`).
- `[mqtt] enabled = true` + broker settings; publishes Home Assistant
  discovery for each check (`binary_sensor` with `connectivity` device class)
  and an availability topic. Requires `pip install paho-mqtt`.
- `[web] enabled`, `host`, `port`.

Secrets can come from the environment: `SECURITY_AGENT_MQTT_PASSWORD`,
`SECURITY_AGENT_WEBHOOK`, or `${VAR}` placeholders in `config.toml`.

## Platform support

Same probe logic as the Flutter desktop build: macOS
(`system_profiler`, `ipconfig`, `ifconfig`), Windows (`netsh`, PowerShell),
Linux (`nmcli`, `iwgetid`, `/dev/video*`).

## Differences from the original snippet

- No longer looks for a Chinese-localised `状态` key from `netsh` on every OS.
- Uses the right Wi-Fi interface instead of hard-coding `en0` (auto-detected
  from `networksetup -listallhardwareports` / default route).
- Camera check is OS-aware instead of `ls /dev/video*` everywhere.
- Adds confirmation/debounce, cooldown, event log, state persistence, desktop
  notifications, webhook alerts, a local dashboard and optional MQTT.
