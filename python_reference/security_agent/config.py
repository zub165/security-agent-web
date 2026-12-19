"""Configuration loading: TOML file -> dataclasses, with env-var expansion."""

from __future__ import annotations

import os
import re
import tomllib
from dataclasses import dataclass, field, fields, is_dataclass
from pathlib import Path
from typing import Any

_ENV_RE = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}")


def _expand(value: Any) -> Any:
    """Replace ${VAR} with the matching environment variable."""
    if isinstance(value, str):
        return _ENV_RE.sub(lambda m: os.environ.get(m.group(1), ""), value)
    return value


@dataclass
class WifiConfig:
    enabled: bool = True
    # Leave empty to auto-detect (default route interface, then the Wi-Fi port).
    interface: str = ""
    # A connected Wi-Fi link without working internet is reported as "degraded".
    require_internet: bool = True
    internet_host: str = "1.1.1.1"
    internet_port: int = 53
    internet_timeout: float = 2.5


@dataclass
class CameraConfig:
    enabled: bool = True
    # Local camera enumeration is slow on some platforms; results are cached.
    refresh_seconds: float = 60.0
    # Network cameras / NVRs to probe, as "host" or "host:port" (default port 554).
    network_cameras: list[str] = field(default_factory=list)
    probe_timeout: float = 3.0


@dataclass
class AlertConfig:
    desktop_notifications: bool = True
    sound: bool = True
    # Generic JSON webhook, Slack incoming webhook, or Discord webhook.
    webhook_url: str = ""
    webhook_kind: str = "generic"  # generic | slack | discord
    webhook_timeout: float = 5.0
    notify_on: list[str] = field(default_factory=lambda: ["offline", "degraded", "recovered"])
    cooldown_seconds: float = 120.0


@dataclass
class MqttConfig:
    enabled: bool = False
    host: str = "localhost"
    port: int = 1883
    username: str = ""
    password: str = ""
    tls: bool = False
    # Home Assistant MQTT discovery prefix.
    discovery_prefix: str = "homeassistant"
    node_id: str = "security_agent"
    discovery: bool = True
    retain: bool = True
    keepalive: int = 60


@dataclass
class WebConfig:
    enabled: bool = True
    host: str = "127.0.0.1"
    port: int = 8787


@dataclass
class Config:
    interval_seconds: float = 10.0
    # Consecutive matching readings required before a change is believed.
    # 2 means one bad sample (e.g. a Wi-Fi roam) will not trigger an alert.
    confirmations: int = 2
    log_file: str = "logs/security_events.jsonl"
    state_file: str = "logs/security_state.json"
    log_level: str = "INFO"
    wifi: WifiConfig = field(default_factory=WifiConfig)
    camera: CameraConfig = field(default_factory=CameraConfig)
    alerts: AlertConfig = field(default_factory=AlertConfig)
    mqtt: MqttConfig = field(default_factory=MqttConfig)
    web: WebConfig = field(default_factory=WebConfig)
    warnings: list[str] = field(default_factory=list)

    def resolve_paths(self, base: Path) -> "Config":
        """Make relative log/state paths absolute, relative to the config file."""
        for attr in ("log_file", "state_file"):
            p = Path(getattr(self, attr)).expanduser()
            if not p.is_absolute():
                p = base / p
            setattr(self, attr, str(p))
        return self


def _apply(obj: Any, data: dict[str, Any], prefix: str, warnings: list[str]) -> None:
    known = {f.name: f for f in fields(obj)}
    for key, raw in data.items():
        if key not in known:
            warnings.append(f"Unknown config key: {prefix}{key}")
            continue
        current = getattr(obj, key)
        value = _expand(raw)
        if is_dataclass(current):
            if not isinstance(value, dict):
                warnings.append(f"Expected a table for {prefix}{key}")
                continue
            _apply(current, value, f"{prefix}{key}.", warnings)
            continue
        try:
            if isinstance(current, bool):
                coerced = value if isinstance(value, bool) else str(value).lower() in ("1", "true", "yes", "on")
            elif isinstance(current, int):
                coerced = int(value)
            elif isinstance(current, float):
                coerced = float(value)
            elif isinstance(current, list):
                if not isinstance(value, list):
                    warnings.append(f"Expected a list for {prefix}{key}")
                    continue
                coerced = [str(v) for v in value]
            else:
                coerced = str(value)
        except (TypeError, ValueError):
            warnings.append(f"Bad value for {prefix}{key}: {raw!r}")
            continue
        setattr(obj, key, coerced)


def default_config_path() -> Path:
    return Path(__file__).resolve().parent.parent / "config.toml"


def load_config(path: str | Path | None = None) -> Config:
    """Load config from *path*, falling back to built-in defaults."""
    cfg = Config()
    target = Path(path).expanduser() if path else default_config_path()
    data: dict[str, Any] = {}
    if target.is_file():
        with target.open("rb") as fh:
            try:
                data = tomllib.load(fh)
            except tomllib.TOMLDecodeError as exc:
                raise SystemExit(f"Cannot parse {target}: {exc}") from exc
    elif path:
        raise SystemExit(f"Config file not found: {target}")

    _apply(cfg, data, "", cfg.warnings)
    base = target.parent if target.is_file() else Path.cwd()
    cfg.resolve_paths(base)

    # Environment overrides win over the file, which is handy for secrets.
    if os.environ.get("SECURITY_AGENT_MQTT_PASSWORD"):
        cfg.mqtt.password = os.environ["SECURITY_AGENT_MQTT_PASSWORD"]
    if os.environ.get("SECURITY_AGENT_WEBHOOK"):
        cfg.alerts.webhook_url = os.environ["SECURITY_AGENT_WEBHOOK"]

    if cfg.confirmations < 1:
        cfg.confirmations = 1
    if cfg.interval_seconds <= 0:
        cfg.interval_seconds = 10.0
    return cfg
