"""Alert delivery: desktop notifications, sound, and HTTP webhooks."""

from __future__ import annotations

import json
import platform
import subprocess
import threading
import time
import urllib.error
import urllib.request


def _escape_applescript(text: str) -> str:
    return text.replace("\\", "\\\\").replace('"', '\\"')


class Notifier:
    def __init__(self, cfg, log=None):
        self.cfg = cfg
        self._log = log or (lambda level, msg: None)
        self._lock = threading.Lock()
        self.last_error: str | None = None

    # -- public ------------------------------------------------------------
    def notify(self, title: str, message: str, urgent: bool = False) -> None:
        if self.cfg.desktop_notifications:
            self._desktop(title, message, urgent)
        if self.cfg.sound and urgent:
            self._sound()
        if self.cfg.webhook_url:
            threading.Thread(
                target=self._webhook, args=(title, message, urgent), daemon=True
            ).start()

    # -- desktop -----------------------------------------------------------
    def _desktop(self, title: str, message: str, urgent: bool) -> None:
        system = platform.system()
        try:
            if system == "Darwin":
                script = (
                    f'display notification "{_escape_applescript(message)}" '
                    f'with title "{_escape_applescript(title)}"'
                )
                if urgent:
                    script += ' sound name "Sosumi"'
                subprocess.run(["osascript", "-e", script], check=False,
                               capture_output=True, timeout=10)
            elif system == "Linux":
                args = ["notify-send", "-a", "Security Agent"]
                if urgent:
                    args += ["-u", "critical"]
                subprocess.run(args + [title, message], check=False,
                               capture_output=True, timeout=10)
            elif system == "Windows":
                script = (
                    "Add-Type -AssemblyName System.Windows.Forms;"
                    "$n=New-Object System.Windows.Forms.NotifyIcon;"
                    "$n.Icon=[System.Drawing.SystemIcons]::Warning;"
                    f"$n.Visible=$true;$n.ShowBalloonTip(8000,'{title}','{message}',"
                    "[System.Windows.Forms.ToolTipIcon]::Warning);Start-Sleep -Seconds 9"
                )
                subprocess.Popen(["powershell", "-NoProfile", "-Command", script],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except (OSError, subprocess.SubprocessError) as exc:
            self.last_error = f"desktop notification failed: {exc}"
            self._log("WARNING", self.last_error)

    def _sound(self) -> None:
        try:
            if platform.system() == "Darwin":
                subprocess.Popen(["afplay", "/System/Library/Sounds/Sosumi.aiff"],
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError:
            pass

    # -- webhook -----------------------------------------------------------
    def _payload(self, title: str, message: str, urgent: bool) -> dict:
        kind = (self.cfg.webhook_kind or "generic").lower()
        if kind == "slack":
            return {"text": f"*{title}*\n{message}"}
        if kind == "discord":
            return {"content": f"**{title}**\n{message}"}
        return {
            "source": "security-agent",
            "title": title,
            "message": message,
            "urgent": urgent,
            "timestamp": time.time(),
        }

    def _webhook(self, title: str, message: str, urgent: bool) -> None:
        body = json.dumps(self._payload(title, message, urgent)).encode()
        req = urllib.request.Request(
            self.cfg.webhook_url,
            data=body,
            headers={"Content-Type": "application/json", "User-Agent": "security-agent/1.0"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=self.cfg.webhook_timeout) as resp:
                if resp.status >= 300:
                    raise urllib.error.HTTPError(
                        self.cfg.webhook_url, resp.status, "unexpected status", resp.headers, None
                    )
            self._log("INFO", "webhook delivered")
        except (urllib.error.URLError, OSError, ValueError) as exc:
            self.last_error = f"webhook failed: {exc}"
            self._log("WARNING", self.last_error)
