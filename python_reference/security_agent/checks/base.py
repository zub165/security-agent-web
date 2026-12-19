"""Shared types and helpers for status checks."""

from __future__ import annotations

import subprocess
import time
from dataclasses import dataclass, field
from typing import Protocol

ONLINE = "online"
DEGRADED = "degraded"
OFFLINE = "offline"
UNKNOWN = "unknown"
STATUSES = (ONLINE, DEGRADED, OFFLINE, UNKNOWN)


@dataclass
class CheckResult:
    name: str
    status: str = UNKNOWN
    detail: str = ""
    checked_at: float = field(default_factory=time.time)

    def to_dict(self) -> dict:
        return {
            "name": self.name,
            "status": self.status,
            "detail": self.detail,
            "checked_at": self.checked_at,
        }


class Check(Protocol):
    name: str
    label: str

    def run(self) -> CheckResult: ...


def run_cmd(args: list[str], timeout: float = 8.0) -> tuple[int, str]:
    """Run a command, never raising: returns (returncode, combined output).

    127 means "could not run" (missing binary / timeout / OS error).
    """
    try:
        proc = subprocess.run(
            args,
            capture_output=True,
            text=True,
            errors="replace",
            timeout=timeout,
        )
        return proc.returncode, f"{proc.stdout or ''}{proc.stderr or ''}"
    except subprocess.TimeoutExpired:
        return 127, f"timeout after {timeout}s: {' '.join(args)}"
    except OSError as exc:
        return 127, f"{exc}: {' '.join(args)}"


def build_checks(cfg) -> list[Check]:
    """Instantiate the enabled checks from config."""
    from .camera import CameraCheck, NetworkCameraCheck
    from .wifi import WifiCheck

    checks: list[Check] = []
    if cfg.wifi.enabled:
        checks.append(WifiCheck(cfg.wifi))
    if cfg.camera.enabled:
        checks.append(CameraCheck(cfg.camera))
    for spec in cfg.camera.network_cameras:
        checks.append(NetworkCameraCheck(spec, cfg.camera.probe_timeout))
    return checks
