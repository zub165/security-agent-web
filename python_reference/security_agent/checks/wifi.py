"""Wi-Fi connectivity check with per-platform probing.

The original snippet only understood `netsh` (Windows) while looking for a
Chinese-localised key, so it reported "Unknown" on every other system.  This
module detects the platform, uses the right command, and keeps the parsing in
pure functions so it can be unit-tested without a network.
"""

from __future__ import annotations

import platform
import re
import socket
import time

from .base import CheckResult, DEGRADED, OFFLINE, ONLINE, UNKNOWN, run_cmd

_STATE_RE = re.compile(r"^\s*(?:State|状态|狀態|상태)\s*:\s*(.+)$", re.MULTILINE)
_SSID_RE = re.compile(r"^\s*SSID\s*:\s*(.+)$", re.MULTILINE)
_CONNECTED_HINTS = ("connected", "已连接", "已連線", "连接", "연결")
_DISCONNECTED_HINTS = ("disconnected", "未连接", "已断开", "断开", "disconnected")


# --------------------------------------------------------------------------
# Pure parsers (unit-tested)
# --------------------------------------------------------------------------
def parse_netsh(text: str) -> tuple[bool, str]:
    """Parse `netsh wlan show interfaces`. Locale independent.

    Windows translates both the key and the value, so prefer an explicit
    state line and fall back to "an SSID is present => associated".
    """
    state = _STATE_RE.search(text)
    if state:
        value = state.group(1).strip().lower()
        if any(h in value for h in _DISCONNECTED_HINTS):
            return False, ""
        if any(h in value for h in _CONNECTED_HINTS):
            ssid = _SSID_RE.search(text)
            return True, ssid.group(1).strip() if ssid else ""
    ssid = _SSID_RE.search(text)
    if ssid and ssid.group(1).strip():
        return True, ssid.group(1).strip()
    return False, ""


def parse_nmcli(text: str) -> tuple[bool, str]:
    """Parse `nmcli -t -f GENERAL.STATE,GENERAL.CONNECTION device show IFACE`."""
    state, connection = "", ""
    for line in text.splitlines():
        key, _, value = line.partition(":")
        key = key.strip()
        if key == "GENERAL.STATE":
            state = value.strip()
        elif key == "GENERAL.CONNECTION":
            connection = value.strip()
    connected = "connected" in state and "disconnected" not in state
    return connected, connection if connected else ""


def parse_airport_profile(text: str) -> tuple[bool | None, str]:
    """Parse `system_profiler SPAirPortDataType`.

    Returns (connected, ssid); connected is None when the status is unclear.
    """
    connected: bool | None = None
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.lower().startswith("status:"):
            value = stripped.split(":", 1)[1].strip().lower()
            if value.startswith("connected"):
                connected = True
            elif value.startswith("off") or value.startswith("not connected"):
                connected = False
            break
    if connected is None:
        return None, ""

    ssid = ""
    lines = text.splitlines()
    for idx, line in enumerate(lines):
        if "Current Network Information" not in line:
            continue
        for follow in lines[idx + 1 : idx + 12]:
            if not follow.strip():
                continue
            if not follow.endswith(":"):
                break
            candidate = follow.strip()[:-1]
            # macOS 14+ redacts SSID without Location permission.
            if candidate and candidate != "<redacted>":
                ssid = candidate
            break
    return connected, ssid


def parse_ipconfig_summary(text: str) -> tuple[bool | None, str]:
    """Parse `ipconfig getsummary <iface>`."""
    active = re.search(r"LinkStatusActive\s*:\s*(TRUE|FALSE)", text, re.IGNORECASE)
    ssid_match = re.search(r"^\s*SSID\s*:\s*(.+)$", text, re.MULTILINE)
    ssid = ""
    if ssid_match:
        value = ssid_match.group(1).strip()
        if value and value != "<redacted>":
            ssid = value
    if active:
        return active.group(1).upper() == "TRUE", ssid
    return None, ssid


def parse_networksetup(text: str) -> tuple[bool, str]:
    """Parse `networksetup -getairportnetwork <iface>`."""
    match = re.search(r"Current Wi-Fi Network:\s*(.+)", text)
    if match:
        return True, match.group(1).strip()
    if "not associated" in text.lower():
        return False, ""
    return False, ""


def parse_ifconfig(text: str) -> tuple[bool, str]:
    """Parse `ifconfig <iface>`: active link plus a routable IPv4 address."""
    active = re.search(r"^\s*status:\s*active", text, re.MULTILINE)
    ipv4 = re.search(r"^\s*inet\s+(\d+\.\d+\.\d+\.\d+)", text, re.MULTILINE)
    return bool(active and ipv4), (ipv4.group(1) if ipv4 else "")


# --------------------------------------------------------------------------
def _first_line(text: str, limit: int = 160) -> str:
    for line in text.splitlines():
        if line.strip():
            return line.strip()[:limit]
    return "no output"


class WifiCheck:
    name = "wifi"
    label = "Wi-Fi"

    def __init__(self, cfg):
        self.cfg = cfg
        self._profile_cache: tuple[float, str] | None = None
        self._iface: str | None = None

    # -- platform dispatch -------------------------------------------------
    def run(self) -> CheckResult:
        system = platform.system()
        try:
            if system == "Darwin":
                status, detail = self._darwin()
            elif system == "Windows":
                status, detail = self._windows()
            elif system == "Linux":
                status, detail = self._linux()
            else:
                status, detail = UNKNOWN, f"unsupported platform: {system}"
        except Exception as exc:  # a check must never crash the monitor
            return CheckResult(self.name, UNKNOWN, f"check failed: {exc}")

        if status == ONLINE and self.cfg.require_internet:
            ok, note = self._internet_ok()
            if not ok:
                return CheckResult(self.name, DEGRADED, f"{detail} · {note}")
        return CheckResult(self.name, status, detail)

    # -- macOS -------------------------------------------------------------
    def _darwin(self) -> tuple[str, str]:
        iface = self.cfg.interface or self._wifi_interface() or self._default_interface() or "en0"

        profile = self._airport_profile()
        connected, ssid = parse_airport_profile(profile) if profile else (None, "")

        if connected is None:
            _, summary = run_cmd(["ipconfig", "getsummary", iface], timeout=6)
            connected, summary_ssid = parse_ipconfig_summary(summary)
            ssid = ssid or summary_ssid

        if connected is None:
            _, out = run_cmd(["networksetup", "-getairportnetwork", iface], timeout=6)
            connected, ns_ssid = parse_networksetup(out)
            ssid = ssid or ns_ssid

        if connected is None:
            _, out = run_cmd(["ifconfig", iface], timeout=6)
            connected, ip = parse_ifconfig(out)
            ssid = ssid or ip

        if connected:
            where = ssid or "Wi-Fi network"
            return ONLINE, f"{where} · {iface}"
        return OFFLINE, f"not connected · {iface}"

    def _airport_profile(self) -> str:
        """`system_profiler SPAirPortDataType` is slow, so cache it briefly."""
        now = time.time()
        if self._profile_cache and now - self._profile_cache[0] < 30:
            return self._profile_cache[1]
        code, out = run_cmd(["system_profiler", "SPAirPortDataType"], timeout=15)
        if code != 0:
            return ""
        self._profile_cache = (now, out)
        return out

    def _wifi_interface(self) -> str:
        if self._iface:
            return self._iface
        _, out = run_cmd(["networksetup", "-listallhardwareports"], timeout=6)
        blocks = out.split("Hardware Port:")
        for block in blocks:
            if re.search(r"Wi-?Fi|AirPort", block, re.IGNORECASE):
                match = re.search(r"Device:\s*(\S+)", block)
                if match:
                    self._iface = match.group(1)
                    return self._iface
        return ""

    @staticmethod
    def _default_interface() -> str:
        _, out = run_cmd(["route", "-n", "get", "default"], timeout=6)
        match = re.search(r"interface:\s*(\S+)", out)
        return match.group(1) if match else ""

    # -- Windows -----------------------------------------------------------
    def _windows(self) -> tuple[str, str]:
        code, out = run_cmd(["netsh", "wlan", "show", "interfaces"], timeout=10)
        if code != 0:
            return UNKNOWN, f"netsh failed: {_first_line(out)}"
        connected, ssid = parse_netsh(out)
        if connected:
            return ONLINE, f"{ssid or 'Wi-Fi network'} · netsh"
        radio = re.search(r"(?:Radio status|无线电状态)\s*:\s*(.+)", out)
        if radio and "off" in radio.group(1).lower():
            return OFFLINE, "Wi-Fi radio is off"
        return OFFLINE, "not connected · netsh"

    # -- Linux -------------------------------------------------------------
    def _linux(self) -> tuple[str, str]:
        iface = self.cfg.interface or self._linux_interface()
        if iface:
            code, out = run_cmd(["nmcli", "-t", "-f", "GENERAL.STATE,GENERAL.CONNECTION",
                                 "device", "show", iface], timeout=8)
            if code == 0 and "GENERAL.STATE" in out:
                connected, ssid = parse_nmcli(out)
                return (ONLINE, f"{ssid or 'Wi-Fi network'} · {iface}") if connected else (
                    OFFLINE, f"not connected · {iface}")

        code, out = run_cmd(["iwgetid", "-r"], timeout=6)
        if code == 0 and out.strip():
            return ONLINE, f"{out.strip()} · iwgetid"

        _, out = run_cmd(["ip", "-brief", "addr"], timeout=6)
        return UNKNOWN, f"no Wi-Fi tool available ({_first_line(out)})"

    @staticmethod
    def _linux_interface() -> str:
        code, out = run_cmd(["nmcli", "-t", "-f", "DEVICE,TYPE", "device", "status"], timeout=6)
        if code == 0:
            for line in out.splitlines():
                device, _, dev_type = line.partition(":")
                if dev_type.strip() == "wifi":
                    return device.strip()
        _, out = run_cmd(["sh", "-c", "ls /sys/class/net"], timeout=4)
        for name in out.split():
            if name.startswith(("wl", "wlan")):
                return name
        return ""

    # -- internet ----------------------------------------------------------
    def _internet_ok(self) -> tuple[bool, str]:
        try:
            with socket.create_connection(
                (self.cfg.internet_host, self.cfg.internet_port),
                timeout=self.cfg.internet_timeout,
            ):
                return True, "internet reachable"
        except OSError as exc:
            return False, f"no internet ({exc.__class__.__name__})"
