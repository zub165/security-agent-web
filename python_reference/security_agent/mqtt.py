"""Optional MQTT bridge with Home Assistant discovery.

Statuses are mapped to a binary_sensor (online / not-online) and the raw
status plus detail are published as JSON attributes, so HA automations can
distinguish "degraded" from "offline" if they want to.
"""

from __future__ import annotations

import json
import threading
from typing import Callable

from . import APP_NAME, __version__


class MqttBridge:
    def __init__(self, cfg, labels: dict[str, str], log: Callable[[str, str], None]):
        self.cfg = cfg
        self.labels = labels
        self._log = log
        self._client = None
        self._connected = False
        self._lock = threading.Lock()

    # -- lifecycle ---------------------------------------------------------
    def start(self) -> bool:
        try:
            import paho.mqtt.client as mqtt
        except ImportError:
            self._log("WARNING", "paho-mqtt is not installed; MQTT disabled "
                                 "(pip install paho-mqtt)")
            return False

        client_id = f"{self.cfg.node_id}-{__version__}"
        try:
            client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id=client_id)
        except (AttributeError, TypeError):
            client = mqtt.Client(client_id=client_id)

        if self.cfg.username:
            client.username_pw_set(self.cfg.username, self.cfg.password or None)
        if self.cfg.tls:
            client.tls_set()

        self.availability_topic = f"{self.cfg.node_id}/availability"
        client.will_set(self.availability_topic, "offline", retain=True)
        client.on_connect = self._on_connect
        client.on_disconnect = self._on_disconnect
        client.reconnect_delay_set(min_delay=2, max_delay=60)

        try:
            client.connect_async(self.cfg.host, self.cfg.port, self.cfg.keepalive)
            client.loop_start()
        except OSError as exc:
            self._log("WARNING", f"MQTT connect failed: {exc}")
            return False

        self._client = client
        self._log("INFO", f"MQTT connecting to {self.cfg.host}:{self.cfg.port}")
        return True

    def stop(self) -> None:
        with self._lock:
            client = self._client
            self._client = None
        if client is None:
            return
        try:
            client.publish(self.availability_topic, "offline", retain=True).wait_for_publish(2)
        except Exception:
            pass
        try:
            client.loop_stop()
            client.disconnect()
        except Exception:
            pass

    # -- callbacks ---------------------------------------------------------
    def _on_connect(self, client, userdata, flags, reason_code, properties=None) -> None:
        if reason_code not in (0, "Success"):
            self._log("WARNING", f"MQTT rejected connection: {reason_code}")
            return
        self._connected = True
        self._log("INFO", "MQTT connected")
        client.publish(self.availability_topic, "online", retain=True)
        if self.cfg.discovery:
            self._publish_discovery(client)

    def _on_disconnect(self, client, userdata, *args) -> None:
        self._connected = False
        self._log("WARNING", "MQTT disconnected; retrying in background")

    # -- discovery ---------------------------------------------------------
    def _device(self) -> dict:
        return {
            "identifiers": [self.cfg.node_id],
            "name": APP_NAME,
            "manufacturer": "security-agent",
            "model": "wifi-camera monitor",
            "sw_version": __version__,
        }

    def _publish_discovery(self, client) -> None:
        for name, label in self.labels.items():
            unique_id = f"{self.cfg.node_id}_{name}"
            payload = {
                "name": label,
                "unique_id": unique_id,
                "object_id": unique_id,
                "state_topic": f"{self.cfg.node_id}/{name}/state",
                "availability_topic": self.availability_topic,
                "payload_available": "online",
                "payload_not_available": "offline",
                "payload_on": "online",
                "payload_off": "offline",
                "device_class": "connectivity",
                "json_attributes_topic": f"{self.cfg.node_id}/{name}/attributes",
                "device": self._device(),
            }
            topic = f"{self.cfg.discovery_prefix}/binary_sensor/{unique_id}/config"
            client.publish(topic, json.dumps(payload), retain=True)
        self._log("INFO", f"published discovery for {len(self.labels)} sensors")

    # -- publishing --------------------------------------------------------
    def publish(self, snapshot: dict) -> None:
        with self._lock:
            client = self._client
        if client is None or not self._connected:
            return
        retain = self.cfg.retain
        for name, entry in snapshot.get("checks", {}).items():
            status = entry.get("status", "unknown")
            binary = "online" if status == "online" else "offline"
            try:
                client.publish(f"{self.cfg.node_id}/{name}/state", binary, retain=retain)
                attrs = {
                    "status": status,
                    "detail": entry.get("detail", ""),
                    "checked_at": entry.get("checked_at"),
                    "changed_at": entry.get("changed_at"),
                }
                client.publish(f"{self.cfg.node_id}/{name}/attributes",
                               json.dumps(attrs), retain=retain)
            except Exception as exc:
                self._log("WARNING", f"MQTT publish failed: {exc}")
                return
