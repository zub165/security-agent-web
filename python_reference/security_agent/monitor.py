"""Monitor engine and command-line interface."""

from __future__ import annotations

import argparse
import json
import logging
import os
import signal
import sys
import threading
import time
from collections import deque
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime
from pathlib import Path

from . import APP_NAME, __version__
from .alerts import Notifier
from .checks import CheckResult, build_checks
from .config import Config, load_config
from .mqtt import MqttBridge
from .web import WebServer

_COLORS = {
    "online": "\033[32m",
    "degraded": "\033[33m",
    "offline": "\033[31m",
    "unknown": "\033[90m",
    "bold": "\033[1m",
    "dim": "\033[90m",
    "reset": "\033[0m",
}


class Monitor:
    def __init__(self, cfg: Config):
        self.cfg = cfg
        self.checks = build_checks(cfg)
        if not self.checks:
            raise SystemExit("No checks enabled; edit config.toml")
        self.labels = {c.name: getattr(c, "label", c.name) for c in self.checks}

        self.results: dict[str, dict] = {}
        self.confirmed: dict[str, str] = {}
        self.changed_at: dict[str, float] = {}
        self.pending: dict[str, int] = {}
        self.events: deque[dict] = deque(maxlen=50)
        self.started_at = time.time()
        self.stop_event = threading.Event()
        self._last_alert: dict[tuple[str, str], float] = {}
        self._events_lock = threading.Lock()
        self._color = sys.stdout.isatty() and not os.environ.get("NO_COLOR")
        self.quiet = False

        self._setup_logging()
        self._load_state()

        self.notifier = Notifier(cfg.alerts, self.log)
        self.mqtt = MqttBridge(cfg.mqtt, self.labels, self.log) if cfg.mqtt.enabled else None
        self.web = WebServer(cfg.web, self.snapshot, self.log) if cfg.web.enabled else None
        self._pool = ThreadPoolExecutor(
            max_workers=max(1, len(self.checks)), thread_name_prefix="check"
        )

    # -- logging -----------------------------------------------------------
    def _setup_logging(self) -> None:
        level = getattr(logging, self.cfg.log_level.upper(), logging.INFO)
        logging.basicConfig(
            level=level,
            format="%(asctime)s %(levelname)-7s %(message)s",
            datefmt="%H:%M:%S",
            stream=sys.stderr,
        )
        logging.getLogger("urllib3").setLevel(logging.WARNING)

    def log(self, level: str, message: str) -> None:
        logging.getLogger("security_agent").log(getattr(logging, level.upper(), logging.INFO), message)

    def _paint(self, text: str, status: str) -> str:
        if not self._color:
            return text
        return f"{_COLORS.get(status, '')}{text}{_COLORS['reset']}"

    # -- state persistence -------------------------------------------------
    def _load_state(self) -> None:
        path = Path(self.cfg.state_file)
        if not path.is_file():
            return
        try:
            data = json.loads(path.read_text())
        except (OSError, json.JSONDecodeError) as exc:
            self.log("WARNING", f"ignoring unreadable state file {path}: {exc}")
            return
        for name, status in data.get("confirmed", {}).items():
            if name in self.labels:
                self.confirmed[name] = status
        for name, ts in data.get("changed_at", {}).items():
            if name in self.labels:
                self.changed_at[name] = float(ts)
        if self.confirmed:
            self.log("INFO", f"restored previous state for {len(self.confirmed)} check(s)")

    def _save_state(self) -> None:
        path = Path(self.cfg.state_file)
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            tmp = path.with_suffix(path.suffix + ".tmp")
            tmp.write_text(json.dumps(
                {"confirmed": self.confirmed, "changed_at": self.changed_at}, indent=2
            ))
            tmp.replace(path)
        except OSError as exc:
            self.log("WARNING", f"could not save state: {exc}")

    def _append_event(self, event: dict) -> None:
        path = Path(self.cfg.log_file)
        try:
            path.parent.mkdir(parents=True, exist_ok=True)
            with self._events_lock, path.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps(event) + "\n")
        except OSError as exc:
            self.log("WARNING", f"could not write event log: {exc}")

    # -- polling -----------------------------------------------------------
    @staticmethod
    def _run_check(check) -> CheckResult:
        try:
            result = check.run()
        except Exception as exc:  # never let one check kill the loop
            return CheckResult(getattr(check, "name", "unknown"), "unknown", f"crashed: {exc}")
        if result.status not in ("online", "degraded", "offline", "unknown"):
            result.status = "unknown"
        return result

    def poll_once(self) -> dict[str, CheckResult]:
        results: dict[str, CheckResult] = {}
        futures = {self._pool.submit(self._run_check, check): check for check in self.checks}
        for future in as_completed(futures):
            result = future.result()
            results[result.name] = result
        return results

    # -- evaluation --------------------------------------------------------
    def evaluate(self, results: dict[str, CheckResult]) -> None:
        for name, result in results.items():
            entry = self.results.setdefault(
                name, {"name": name, "label": self.labels.get(name, name), "status": "unknown",
                       "detail": "", "checked_at": 0.0, "changed_at": self.changed_at.get(name)}
            )
            entry["status"] = result.status
            entry["detail"] = result.detail
            entry["checked_at"] = result.checked_at
            entry["confirmed_status"] = self.confirmed.get(name, result.status)

            # "unknown" is noise, not an outage: show it, but never alert on it.
            if result.status == "unknown":
                continue

            previous = self.confirmed.get(name)
            if result.status == previous:
                self.pending[name] = 0
                continue

            self.pending[name] = self.pending.get(name, 0) + 1
            if self.pending[name] < self.cfg.confirmations:
                continue

            self.pending[name] = 0
            self.confirmed[name] = result.status
            self.changed_at[name] = result.checked_at
            entry["confirmed_status"] = result.status
            entry["changed_at"] = result.checked_at
            self._handle_transition(name, previous, result)

        self._save_state()

    def _handle_transition(self, name: str, previous: str | None, result: CheckResult) -> None:
        label = self.labels.get(name, name)
        kind = "recovered" if result.status == "online" else result.status
        event = {
            "ts": result.checked_at,
            "check": name,
            "label": label,
            "from": previous or "unknown",
            "to": result.status,
            "detail": result.detail,
        }
        self.events.appendleft(event)
        self._append_event(event)

        line = f"{label}: {previous or 'unknown'} -> {result.status}"
        self.log("WARNING" if result.status != "online" else "INFO", line)
        print(self._paint(f"  ! {line}  ({result.detail})", result.status), flush=True)

        if kind not in self.cfg.alerts.notify_on:
            return

        key = (name, kind)
        now = time.time()
        last = self._last_alert.get(key, 0.0)
        if now - last < self.cfg.alerts.cooldown_seconds:
            self.log("DEBUG", f"alert for {name}/{kind} suppressed by cooldown")
            return
        self._last_alert[key] = now

        if kind == "recovered":
            title = f"{label} recovered"
            message = f"{label} is back online. {result.detail}"
            urgent = False
        elif kind == "degraded":
            title = f"{label} degraded"
            message = f"{label} is connected but degraded. {result.detail}"
            urgent = True
        else:
            title = f"{label} offline"
            message = f"{label} went offline. {result.detail}"
            urgent = True
        self.notifier.notify(title, message, urgent=urgent)

    # -- snapshot / output -------------------------------------------------
    def snapshot(self) -> dict:
        checks = {}
        for name, entry in self.results.items():
            item = dict(entry)
            item["label"] = self.labels.get(name, name)
            checks[name] = item
        return {
            "app": APP_NAME,
            "version": __version__,
            "started_at": self.started_at,
            "uptime_seconds": round(time.time() - self.started_at, 1),
            "interval_seconds": self.cfg.interval_seconds,
            "checks": checks,
            "events": list(self.events),
        }

    def print_status(self, results: dict[str, CheckResult] | None = None) -> None:
        stamp = datetime.now().strftime("%H:%M:%S")
        if results is None:
            entries = [
                (name, e["status"], e["detail"]) for name, e in self.results.items()
            ]
        else:
            entries = [
                (name, r.status, r.detail)
                for name, r in results.items()
            ]
        if self.quiet:
            return
        print(f"{self._paint(stamp, 'dim')}  " + "   ".join(
            f"{self.labels.get(name, name)}: {self._paint(status, status)}"
            + (f" ({detail})" if detail else "")
            for name, status, detail in entries
        ), flush=True)

    # -- lifecycle ---------------------------------------------------------
    def run(self) -> int:
        self._install_signals()
        self.log("INFO", f"{APP_NAME} {__version__} starting on {sys.platform}")
        self.log("INFO", "checks: " + ", ".join(self.labels.values()))
        self.log("INFO", f"interval {self.cfg.interval_seconds}s, "
                         f"confirmations {self.cfg.confirmations}")

        if self.mqtt:
            self.mqtt.start()
        if self.web:
            self.web.start()

        try:
            while not self.stop_event.is_set():
                cycle_start = time.monotonic()
                results = self.poll_once()
                self.evaluate(results)
                self.print_status(results)
                if self.mqtt:
                    self.mqtt.publish(self.snapshot())
                elapsed = time.monotonic() - cycle_start
                self.stop_event.wait(max(0.1, self.cfg.interval_seconds - elapsed))
        except KeyboardInterrupt:
            pass
        finally:
            self.log("INFO", "shutting down")
            self.stop_event.set()
            self._save_state()
            if self.mqtt:
                self.mqtt.stop()
            if self.web:
                self.web.stop()
            self._pool.shutdown(wait=False, cancel_futures=True)
        return 0

    def _install_signals(self) -> None:
        def handler(signum, _frame):
            self.log("INFO", f"received signal {signum}")
            self.stop_event.set()

        for sig in (signal.SIGINT, signal.SIGTERM):
            try:
                signal.signal(sig, handler)
            except ValueError:  # not the main thread
                pass


# --------------------------------------------------------------------------
def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="security-agent",
        description="Monitor Wi-Fi and camera availability; alert on changes.",
    )
    parser.add_argument("-c", "--config", help="path to config.toml")
    parser.add_argument("--once", action="store_true", help="poll once and exit")
    parser.add_argument("--json", action="store_true", help="machine-readable output")
    parser.add_argument("--interval", type=float, help="seconds between polls")
    parser.add_argument("--confirmations", type=int,
                        help="consecutive readings before a change counts")
    parser.add_argument("--no-web", action="store_true", help="disable dashboard")
    parser.add_argument("--no-alerts", action="store_true", help="disable notifications")
    parser.add_argument("--no-mqtt", action="store_true", help="disable MQTT")
    parser.add_argument("--test-alert", action="store_true",
                        help="send a test notification and exit")
    parser.add_argument("--list-checks", action="store_true", help="show configured checks")
    parser.add_argument("--quiet", action="store_true", help="only print changes")
    parser.add_argument("--version", action="version", version=f"{APP_NAME} {__version__}")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    cfg = load_config(args.config)

    for warning in cfg.warnings:
        print(f"config warning: {warning}", file=sys.stderr)

    if args.interval is not None:
        cfg.interval_seconds = max(0.5, args.interval)
    if args.confirmations is not None:
        cfg.confirmations = max(1, args.confirmations)
    if args.no_web:
        cfg.web.enabled = False
    if args.no_mqtt:
        cfg.mqtt.enabled = False
    if args.no_alerts:
        cfg.alerts.desktop_notifications = False
        cfg.alerts.sound = False
        cfg.alerts.webhook_url = ""

    monitor = Monitor(cfg)
    monitor.quiet = args.quiet or args.json

    if args.list_checks:
        for check in monitor.checks:
            print(f"{check.name}\t{getattr(check, 'label', check.name)}")
        return 0

    if args.test_alert:
        monitor.notifier.notify(
            "Security Agent test",
            "If you can see this, notifications are configured correctly.",
            urgent=True,
        )
        print("test notification sent")
        return 0

    if args.once:
        results = monitor.poll_once()
        monitor.evaluate(results)
        if args.json:
            print(json.dumps(monitor.snapshot(), indent=2))
        else:
            monitor.print_status(results)
            bad = [r for r in results.values() if r.status != "online"]
        monitor._pool.shutdown(wait=False)
        if args.json:
            return 0
        return 1 if bad else 0

    return monitor.run()


if __name__ == "__main__":
    raise SystemExit(main())
