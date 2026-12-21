#!/usr/bin/env python3
"""Host-side HTTP coordinator for Android emulator smoke tests.

Runs on the CI runner (127.0.0.1:<port>) and is reached from inside the
emulator via `adb -s <serial> reverse tcp:<port> tcp:<port>`. Provides
synchronous OS-level controls (navigation mode, night mode, rotation, IME
hide), PNG screencaps with status/navigation bars, and JSONL telemetry logs.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

SAFE_NAME_RE = re.compile(r"[^A-Za-z0-9._-]+")
NAV_OVERLAYS = {
    "gestural": "com.android.internal.systemui.navbar.gestural",
    "threebutton": "com.android.internal.systemui.navbar.threebutton",
}


def _run_adb(serial: str, *args: str, binary: bool = False, timeout: int = 30) -> subprocess.CompletedProcess[Any]:
    cmd = ["adb", "-s", serial, *args]
    return subprocess.run(
        cmd,
        capture_output=True,
        text=not binary,
        timeout=timeout,
        check=False,
    )


def _active_navbar_overlay(serial: str) -> str:
    proc = _run_adb(serial, "shell", "cmd", "overlay", "list")
    if proc.returncode != 0:
        return f"error:{proc.returncode}"
    hits = [
        line.strip()
        for line in proc.stdout.splitlines()
        if "systemui.navbar" in line and "[x]" in line
    ]
    return "; ".join(hits) if hits else "unknown"


def _wm_size(serial: str) -> str:
    proc = _run_adb(serial, "shell", "wm", "size")
    return " | ".join(line.strip() for line in proc.stdout.splitlines() if line.strip())


def _ime_shown(serial: str) -> bool:
    proc = _run_adb(serial, "shell", "dumpsys", "input_method")
    if proc.returncode != 0:
        return False
    return "mInputShown=true" in proc.stdout


def _current_rotation(serial: str) -> str:
    proc = _run_adb(serial, "shell", "dumpsys", "window", "displays")
    if proc.returncode != 0:
        return f"error:{proc.returncode}"
    for line in proc.stdout.splitlines():
        if "mCurrentRotation=" in line:
            return line.strip()
    return "unknown"


def _append_jsonl(path: Path, record: dict[str, Any]) -> None:
    record = {"ts": time.time(), **record}
    with path.open("a", encoding="utf-8") as fh:
        fh.write(json.dumps(record, sort_keys=True) + "\n")


def _switch_nav(serial: str, nav: str) -> dict[str, Any]:
    target = NAV_OVERLAYS[nav]
    other = NAV_OVERLAYS["threebutton" if nav == "gestural" else "gestural"]
    proc = _run_adb(serial, "shell", "cmd", "overlay", "enable-exclusive", "--category", target)
    used = "enable-exclusive"
    if proc.returncode != 0 or target not in _active_navbar_overlay(serial):
        _run_adb(serial, "shell", "cmd", "overlay", "disable", other)
        proc = _run_adb(serial, "shell", "cmd", "overlay", "enable", target)
        used = "disable+enable"
    return {
        "target": target,
        "strategy": used,
        "rc": proc.returncode,
        "active": _active_navbar_overlay(serial),
    }


def make_handler(serial: str, out_dir: Path) -> type[BaseHTTPRequestHandler]:
    metadata_path = out_dir / "metadata.jsonl"
    events_path = out_dir / "events.jsonl"
    state: dict[str, Any] = {"phase": "gestural", "kv": {}}

    class Handler(BaseHTTPRequestHandler):
        def _send_json(self, status: int, payload: dict[str, Any]) -> None:
            raw = json.dumps(payload).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            try:
                self.wfile.write(raw)
            except BrokenPipeError:
                pass

        def log_message(self, fmt: str, *args: Any) -> None:
            sys.stdout.write(f"[smoke-host] {fmt % args}\n")
            sys.stdout.flush()

        def do_GET(self) -> None:  # noqa: N802
            parsed = urlparse(self.path)
            qs = parse_qs(parsed.query)

            if parsed.path == "/health":
                self._send_json(200, {"ok": True, "serial": serial})
                return

            if parsed.path == "/phase":
                self._send_json(200, {"ok": True, "phase": state["phase"]})
                return

            if parsed.path == "/set_phase":
                phase = (qs.get("phase") or [""])[0]
                if phase not in NAV_OVERLAYS:
                    self._send_json(400, {"ok": False, "error": f"invalid phase: {phase}"})
                    return
                state["phase"] = phase
                _append_jsonl(events_path, {"event": "set_phase", "detail": phase})
                self._send_json(200, {"ok": True, "phase": phase})
                return

            if parsed.path == "/kv":
                k = (qs.get("k") or [""])[0]
                if not k:
                    self._send_json(400, {"ok": False, "error": "missing key k"})
                    return
                if "v" in qs:
                    state["kv"][k] = qs["v"][0]
                self._send_json(200, {"ok": True, "k": k, "v": state["kv"].get(k)})
                return

            if parsed.path == "/mode":
                nav = (qs.get("nav") or [None])[0]
                night = (qs.get("night") or [None])[0]
                orient = (qs.get("orient") or [None])[0]
                details: dict[str, Any] = {}

                if nav is not None:
                    self._send_json(
                        400,
                        {
                            "ok": False,
                            "error": "nav overlay switching is disallowed mid-activity because RRO assetsSeq changes recreate MainActivity",
                        },
                    )
                    return

                if night is not None:
                    if night not in ("yes", "no"):
                        self._send_json(400, {"ok": False, "error": f"invalid night: {night}"})
                        return
                    proc = _run_adb(serial, "shell", "cmd", "uimode", "night", night)
                    details["night"] = {"value": night, "rc": proc.returncode, "out": proc.stdout.strip()}

                if orient is not None:
                    if orient not in ("portrait", "landscape"):
                        self._send_json(400, {"ok": False, "error": f"invalid orient: {orient}"})
                        return
                    rot = "0" if orient == "portrait" else "1"
                    r1 = _run_adb(serial, "shell", "settings", "put", "system", "accelerometer_rotation", "0")
                    r2 = _run_adb(serial, "shell", "settings", "put", "system", "user_rotation", rot)
                    details["orient"] = {"value": orient, "user_rotation": rot, "rc": [r1.returncode, r2.returncode]}

                # Allow WMS night mode and rotation layout to settle.
                time.sleep(1.5)
                details["wm_size"] = _wm_size(serial)
                details["navbar_overlay"] = _active_navbar_overlay(serial)
                details["rotation"] = _current_rotation(serial)
                _append_jsonl(events_path, {"event": "mode", "detail": details})
                self._send_json(200, {"ok": True, **details})
                return

            if parsed.path == "/ime":
                action = (qs.get("action") or [""])[0]
                if action != "hide":
                    self._send_json(400, {"ok": False, "error": f"unsupported ime action: {action}"})
                    return
                was_shown = _ime_shown(serial)
                if was_shown:
                    _run_adb(serial, "shell", "input", "keyevent", "111")  # KEYCODE_ESCAPE
                    time.sleep(0.6)
                    if _ime_shown(serial):
                        # Only press Back when the IME is definitely still open.
                        _run_adb(serial, "shell", "input", "keyevent", "4")  # KEYCODE_BACK
                        time.sleep(0.6)
                still_shown = _ime_shown(serial)
                self._send_json(200, {"ok": True, "was_shown": was_shown, "still_shown": still_shown})
                return

            if parsed.path == "/capture":
                raw_name = (qs.get("name") or [""])[0]
                stem = SAFE_NAME_RE.sub("_", raw_name).strip("._-")
                if not stem:
                    self._send_json(400, {"ok": False, "error": "missing capture name"})
                    return
                proc = _run_adb(serial, "exec-out", "screencap", "-p", binary=True, timeout=60)
                data: bytes = proc.stdout or b""
                if proc.returncode != 0 or not data.startswith(b"\x89PNG\r\n\x1a\n") or len(data) < 100:
                    self._send_json(
                        500,
                        {
                            "ok": False,
                            "error": "screencap failed or invalid PNG",
                            "rc": proc.returncode,
                            "bytes": len(data),
                            "stderr": (proc.stderr or b"").decode("utf-8", errors="replace")[:300],
                        },
                    )
                    return
                png_path = out_dir / f"{stem}.png"
                png_path.write_bytes(data)
                meta = {
                    "name": stem,
                    "file": png_path.name,
                    "bytes": len(data),
                    "wm_size": _wm_size(serial),
                    "ime_shown": _ime_shown(serial),
                    "navbar_overlay": _active_navbar_overlay(serial),
                    "rotation": _current_rotation(serial),
                }
                _append_jsonl(metadata_path, meta)
                self._send_json(200, {"ok": True, **meta})
                return

            if parsed.path == "/log":
                event = (qs.get("event") or ["note"])[0]
                detail = (qs.get("detail") or [""])[0]
                _append_jsonl(events_path, {"event": event, "detail": detail})
                self._send_json(200, {"ok": True})
                return

            self._send_json(404, {"ok": False, "error": f"unknown path: {parsed.path}"})

    return Handler


def main() -> int:
    parser = argparse.ArgumentParser(description="Host coordinator for Android emulator smoke tests.")
    parser.add_argument("--serial", default="emulator-5554", help="adb device serial")
    parser.add_argument("--port", type=int, default=18765, help="loopback HTTP port")
    parser.add_argument("--out", required=True, help="directory for PNG captures and JSONL logs")
    args = parser.parse_args()

    out_dir = Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    server = HTTPServer(("127.0.0.1", args.port), make_handler(args.serial, out_dir))
    sys.stdout.write(f"[smoke-host] listening on http://127.0.0.1:{args.port} for {args.serial} -> {out_dir}\n")
    sys.stdout.flush()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
