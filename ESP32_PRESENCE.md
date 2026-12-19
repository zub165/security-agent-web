# ESP32 Wi-Fi Presence Sensor

This firmware is compatible with the Flutter app's MQTT presence parser.

## Hardware

- ESP32 DevKit V1 or compatible board
- Stable 2.4 GHz Wi-Fi network
- USB power or external 5V supply
- Optional second ESP32 for separate-zone sensing

## MQTT payload

Publish retained JSON to:

```text
security-agent/presence/living
security-agent/presence/hallway
security-agent/presence/bedroom
security-agent/presence/kitchen
```

Payload format:

```json
{
  "zone": "living",
  "zoneName": "Living Room",
  "state": "motion",
  "confidence": 0.84,
  "motion": 0.71,
  "rssi": -48,
  "sensorId": "esp32-living-01",
  "timestamp": "2026-12-19T12:00:00Z"
}
```

Valid states: `clear`, `motion`, `present`, `unknown`.

## Firmware algorithm

1. Connect to Wi‑Fi and MQTT.
2. Enable the Wi‑Fi radio for RSSI/CSI collection.
3. Collect a rolling baseline for 30–60 seconds while the room is empty.
4. Calculate deviation from the baseline.
5. Debounce motion for two consecutive readings.
6. Return to `clear` after the configured inactivity timeout.
7. Publish JSON every 1–5 seconds with retain enabled.

## Placement

- Mount approximately 1–2 metres above the floor.
- Face the device toward the monitored room.
- Avoid placing it behind metal furniture or thick masonry.
- Keep an unobstructed connection to the Wi‑Fi router.
- Calibrate each room separately.

## Privacy

The sensor does not capture identity, faces, photographs, or video. It reports only an abstract zone state and confidence score.
