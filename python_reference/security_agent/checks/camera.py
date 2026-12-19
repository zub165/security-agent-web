"""Camera checks: local device enumeration plus optional IP-camera probing."""

from __future__ import annotations

import glob
import os
import platform
import re
import socket
import time
from urllib.parse import urlparse

from .base import CheckResult, OFFLINE, ONLINE, UNKNOWN, run_cmd


def parse_system_profiler(text: str) -> list[str]:
    """Extract camera names from `system_profiler SPCameraDataType`.

    Camera names sit on their own line, indented four spaces, ending in ':'.
    """
    cameras: list[str] = []
    for line in text.splitlines():
        if re.match(r"^\s{4}\S.*:\s*$", line):
            name = line.strip().rstrip(":").strip()
            if name and name.lower() != "camera":
                cameras.append(name)
    if not cameras:
        # Fallback: any camera exposes a Model ID.
        cameras = ["camera"] * len(re.findall(r"^\s*Model ID:", text, re.MULTILINE))
    return cameras


def parse_pnp_devices(text: str) -> list[str]:
    """Parse PowerShell camera device output (one device per line)."""
    skip = {"", "status", "name"}
    return [line.strip() for line in text.splitlines() if line.strip().lower() not in skip]


def parse_video_devices() -> list[str]:
    """Readable /dev/video* devices (Linux)."""
    return [path for path in sorted(glob.glob("/dev/video*")) if os.access(path, os.R_OK)]


class CameraCheck:
    name = "camera"
    label = "Camera"

    def __init__(self, cfg):
        self.cfg = cfg
        self._cache: tuple[float, str, str] | None = None

    def run(self) -> CheckResult:
        now = time.time()
        if self._cache and now - self._cache[0] < self.cfg.refresh_seconds:
            return CheckResult(self.name, self._cache[1], self._cache[2])

        try:
            status, detail = self._detect()
        except Exception as exc:
            return CheckResult(self.name, UNKNOWN, f"check failed: {exc}")

        self._cache = (now, status, detail)
        return CheckResult(self.name, status, detail)

    def _detect(self) -> tuple[str, str]:
        system = platform.system()
        if system == "Darwin":
            return self._darwin()
        if system == "Linux":
            return self._linux()
        if system == "Windows":
            return self._windows()
        return UNKNOWN, f"unsupported platform: {system}"

    def _darwin(self) -> tuple[str, str]:
        code, out = run_cmd(["system_profiler", "SPCameraDataType"], timeout=25)
        if code != 0:
            return UNKNOWN, f"system_profiler failed: {out.strip()[:120]}"
        cameras = parse_system_profiler(out)
        if not cameras:
            return OFFLINE, "no camera detected"
        return ONLINE, ", ".join(cameras)

    def _linux(self) -> tuple[str, str]:
        devices = parse_video_devices()
        if devices:
            return ONLINE, ", ".join(devices)
        # An IP camera or NVR may still be configured; local capture is absent.
        return OFFLINE, "no readable /dev/video* device"

    def _windows(self) -> tuple[str, str]:
        script = "Get-PnpDevice -Class Camera -Status OK | Select-Object -ExpandProperty FriendlyName"
        code, out = run_cmd(["powershell", "-NoProfile", "-Command", script], timeout=20)
        if code == 0:
            devices = parse_pnp_devices(out)
            if devices:
                return ONLINE, ", ".join(devices)
            return OFFLINE, "no camera device reported by Windows"
        return UNKNOWN, f"PowerShell failed: {out.strip()[:120]}"


class NetworkCameraCheck:
    """TCP probe for an IP camera / NVR, e.g. '192.168.1.50:554'."""

    def __init__(self, spec: str, timeout: float = 3.0):
        self.spec = spec.strip()
        host, port = self._split(self.spec)
        self.host = host
        self.port = port
        self.timeout = timeout
        slug = re.sub(r"[^a-z0-9]+", "_", f"{host}_{port}".lower()).strip("_")
        self.name = f"camera_{slug}"
        self.label = f"Camera {host}:{port}"

    @staticmethod
    def _split(spec: str) -> tuple[str, int]:
        raw = spec
        if "://" in raw:
            parsed = urlparse(raw)
            return parsed.hostname or raw, parsed.port or 554
        host, sep, port = raw.rpartition(":")
        if sep and port.isdigit():
            return host, int(port)
        return raw, 554

    def run(self) -> CheckResult:
        try:
            with socket.create_connection((self.host, self.port), timeout=self.timeout):
                return CheckResult(self.name, ONLINE, f"TCP {self.host}:{self.port} reachable")
        except OSError as exc:
            return CheckResult(
                self.name, OFFLINE, f"TCP {self.host}:{self.port} unreachable ({exc.__class__.__name__})"
            )
