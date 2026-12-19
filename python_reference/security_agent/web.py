"""Local status dashboard (stdlib only, no dependencies)."""

from __future__ import annotations

import json
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Callable

PAGE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Security Agent</title>
<style>
  :root {
    --bg:#0d1117; --panel:#161b22; --line:#262d38; --text:#e6edf3;
    --muted:#8b949e; --ok:#3fb950; --warn:#d29922; --bad:#f85149; --unknown:#6e7681;
  }
  * { box-sizing:border-box; }
  body { margin:0; padding:28px 22px 48px; background:var(--bg); color:var(--text);
         font:15px/1.5 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,sans-serif; }
  header { max-width:980px; margin:0 auto 22px; display:flex; flex-wrap:wrap;
           align-items:baseline; gap:12px; }
  h1 { font-size:20px; margin:0; letter-spacing:.2px; }
  .meta { color:var(--muted); font-size:13px; margin-left:auto; }
  .grid { max-width:980px; margin:0 auto; display:grid; gap:14px;
          grid-template-columns:repeat(auto-fit,minmax(260px,1fr)); }
  .card { background:var(--panel); border:1px solid var(--line); border-radius:12px;
          padding:16px 18px; }
  .card h2 { margin:0 0 10px; font-size:14px; font-weight:600; color:var(--muted);
             text-transform:uppercase; letter-spacing:.08em; }
  .status { display:flex; align-items:center; gap:10px; font-size:22px;
            font-weight:600; text-transform:capitalize; }
  .dot { width:12px; height:12px; border-radius:50%; background:var(--unknown);
         box-shadow:0 0 0 4px rgba(110,118,129,.15); }
  .online .dot { background:var(--ok); box-shadow:0 0 0 4px rgba(63,185,80,.15); }
  .degraded .dot { background:var(--warn); box-shadow:0 0 0 4px rgba(210,153,34,.15); }
  .offline .dot { background:var(--bad); box-shadow:0 0 0 4px rgba(248,81,73,.15); }
  .detail { color:var(--muted); font-size:13px; margin-top:8px; word-break:break-word; }
  .stamp { color:#5b636e; font-size:12px; margin-top:6px; }
  section.events { max-width:980px; margin:26px auto 0; }
  section.events h2 { font-size:14px; color:var(--muted); text-transform:uppercase;
                      letter-spacing:.08em; margin:0 0 10px; }
  table { width:100%; border-collapse:collapse; font-size:13px; }
  th,td { text-align:left; padding:8px 10px; border-bottom:1px solid var(--line); }
  th { color:var(--muted); font-weight:500; }
  td.when { color:var(--muted); white-space:nowrap; width:1%; }
  .empty { color:var(--muted); font-size:13px; padding:10px; }
  footer { max-width:980px; margin:26px auto 0; color:#5b636e; font-size:12px; }
</style>
</head>
<body>
<header>
  <h1>Security Agent</h1>
  <span class="meta" id="meta">connecting…</span>
</header>
<div class="grid" id="checks"></div>
<section class="events">
  <h2>Recent events</h2>
  <table>
    <thead><tr><th class="when">Time</th><th>Check</th><th>Change</th><th>Detail</th></tr></thead>
    <tbody id="events"><tr><td colspan="4" class="empty">No events yet.</td></tr></tbody>
  </table>
</section>
<footer id="footer"></footer>
<script>
const esc = s => String(s ?? "").replace(/[&<>"']/g, c =>
  ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));

function when(ts) {
  if (!ts) return "—";
  const d = new Date(ts * 1000);
  return d.toLocaleString(undefined, {hour:"2-digit", minute:"2-digit", second:"2-digit"});
}

function render(d) {
  const box = document.getElementById("checks");
  box.innerHTML = Object.entries(d.checks).map(([name, c]) => `
    <div class="card ${esc(c.status)}">
      <h2>${esc(c.label || name)}</h2>
      <div class="status ${esc(c.status)}"><span class="dot"></span>${esc(c.status)}</div>
      <div class="detail">${esc(c.detail || "—")}</div>
      <div class="stamp">checked ${esc(when(c.checked_at))}${
        c.changed_at ? " · changed " + esc(when(c.changed_at)) : ""}</div>
    </div>`).join("");

  const rows = (d.events || []).slice(0, 20).map(e => `
    <tr><td class="when">${esc(when(e.ts))}</td><td>${esc(e.label || e.check)}</td>
    <td>${esc(e.from)} → ${esc(e.to)}</td><td>${esc(e.detail || "")}</td></tr>`).join("");
  document.getElementById("events").innerHTML =
    rows || '<tr><td colspan="4" class="empty">No events yet.</td></tr>';

  const up = Math.floor(d.uptime_seconds || 0);
  const h = Math.floor(up / 3600), m = Math.floor((up % 3600) / 60), s = up % 60;
  document.getElementById("meta").textContent = "updated " + when(Date.now() / 1000) +
    " · polling every " + d.interval_seconds + "s";
  document.getElementById("footer").textContent =
    `uptime ${h}h ${m}m ${s}s · interval ${d.interval_seconds}s · v${d.version}`;
}

async function refresh() {
  try {
    const res = await fetch("api/status", {cache: "no-store"});
    if (!res.ok) throw new Error(res.status);
    render(await res.json());
  } catch (err) {
    document.getElementById("meta").textContent = "monitor offline (" + err.message + ")";
  }
}
refresh();
setInterval(refresh, 5000);
</script>
</body>
</html>
"""


class _Handler(BaseHTTPRequestHandler):
    server_version = "SecurityAgent/1.0"
    provider: Callable[[], dict] = staticmethod(lambda: {})
    log: Callable[[str, str], None] = staticmethod(lambda level, msg: None)

    def do_GET(self) -> None:  # noqa: N802 (stdlib naming)
        path = self.path.split("?")[0]
        if path in ("/", "/index.html"):
            self._send(200, "text/html; charset=utf-8", PAGE.encode())
        elif path == "/api/status":
            body = json.dumps(self.provider(), indent=2).encode()
            self._send(200, "application/json", body)
        elif path == "/healthz":
            self._send(200, "text/plain", b"ok\n")
        else:
            self._send(404, "text/plain", b"not found\n")

    def _send(self, code: int, ctype: str, body: bytes) -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, fmt: str, *args) -> None:
        self.log("DEBUG", f"web {self.address_string()} {fmt % args}")


class WebServer:
    def __init__(self, cfg, provider: Callable[[], dict], log: Callable[[str, str], None]):
        self.cfg = cfg
        self._provider = provider
        self._log = log
        self._httpd: ThreadingHTTPServer | None = None
        self._thread: threading.Thread | None = None

    def start(self) -> bool:
        handler = type("Handler", (_Handler,), {"provider": staticmethod(self._provider),
                                                "log": staticmethod(self._log)})
        try:
            self._httpd = ThreadingHTTPServer((self.cfg.host, self.cfg.port), handler)
        except OSError as exc:
            self._log("WARNING", f"dashboard disabled: {exc}")
            return False
        self._httpd.daemon_threads = True
        self._thread = threading.Thread(target=self._httpd.serve_forever, daemon=True,
                                        name="web")
        self._thread.start()
        self._log("INFO", f"dashboard at http://{self.cfg.host}:{self.cfg.port}/")
        return True

    def stop(self) -> None:
        if self._httpd:
            self._httpd.shutdown()
            self._httpd.server_close()
            self._httpd = None
