#!/usr/bin/env python3
"""Loopback ONLY receiver for invented SDK payloads; prints field names, not values.

Usage: serve <journal> or inspect <journal>. No PostHog credentials, no real
network destination, no customer account. Journal belongs to disposable CI.
A completed probe can report activation blockers; an incomplete probe exits 1.
"""
import collections
import gzip
import http.server
import json
import pathlib
import sys
import threading
import urllib.parse

PORT = 8765
EXPECTED = {"app_opened", "quick_log_completed", "app_backgrounded"}
GLOBALS = {"app_version", "build_number", "os", "language", "theme", "premium"}
ENVELOPE = {"distinct_id", "$geoip_disable", "$process_person_profile"}
ALLOWED_EVENT = {
    "app_opened": set(),
    "quick_log_completed": {"method"},
    "app_backgrounded": set(),
}
TOP = {"event", "properties", "timestamp", "uuid", "distinct_id", "type"}

def serve(path):
    path.unlink(missing_ok=True)
    lock = threading.Lock()
    phase = "initial"

    def append(record):
        with lock, path.open("a", encoding="utf-8") as handle:
            handle.write(json.dumps(record) + "\n")

    class Receiver(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def respond(self):
            payload = json.dumps({
                "status": 1, "featureFlags": {}, "featureFlagPayloads": {},
                "surveys": [], "sessionRecording": False,
            }).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            self.wfile.write(payload)

        def do_GET(self):
            nonlocal phase
            route = urllib.parse.urlsplit(self.path).path
            if route.startswith("/fixture/"):
                phase = route.split("/")[-1]
                append({"marker": phase})
            else:
                append({"method": "GET", "route": route, "phase": phase})
            self.respond()

        def do_POST(self):
            route = urllib.parse.urlsplit(self.path).path
            raw = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            try:
                if raw[:2] == b"\x1f\x8b":
                    raw = gzip.decompress(raw)
                payload = json.loads(raw)
                batch = payload.get("batch", [payload]) if isinstance(payload, dict) else payload
                if not isinstance(batch, list):
                    raise ValueError("not batch")
                events = []
                for item in batch:
                    if not isinstance(item, dict) or not isinstance(item.get("event"), str):
                        continue
                    props = item.get("properties") or {}
                    if not isinstance(props, dict):
                        continue
                    # Store only field names, event names and boolean canary
                    # checks, never anonymous IDs, IPs, user prop values, or
                    # transport headers in the evidence report.
                    events.append({
                        "name": item["event"], "keys": sorted(props),
                        "top_keys": sorted(item),
                        "geoip_disabled": props.get("$geoip_disable") is True,
                        "person_profile_disabled": props.get("$process_person_profile") is False,
                        "has_distinct_id": bool(item.get("distinct_id") or props.get("distinct_id")),
                    })
                canary = any(token in raw for token in (
                    b"CANARY_", b"canary@example.invalid", b"203.0.113.7"
                ))
                append({"method": "POST", "route": route, "phase": phase,
                        "events": events, "forbidden_marker": canary,
                        "body_keys": sorted(payload) if isinstance(payload, dict) else []})
            except (ValueError, OSError, UnicodeDecodeError, TypeError):
                append({"method": "POST", "route": route, "phase": phase, "unparsed": True})
            self.respond()

    http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Receiver).serve_forever()

def inspect(path):
    records = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines()]
    markers = [r["marker"] for r in records if "marker" in r]
    requests = [r for r in records if "method" in r]
    count = collections.Counter()
    blockers = set()
    field_names = set()
    routes = collections.Counter()
    for request in requests:
        routes[request["method"] + " " + request["route"]] += 1
        events = request.get("events", [])
        if request["phase"] != "enabled":
            blockers.add("native request outside opt-in: " + request["method"] + " " + request["route"])
        if request.get("unparsed"):
            blockers.add("unparsed native payload")
        if request.get("forbidden_marker"):
            blockers.add("forbidden synthetic marker present")
        if not events:
            blockers.add("non-allowlisted native endpoint/payload: " + request["route"])
        for event in events:
            name = event["name"]
            count[name] += 1
            keys = set(event["keys"])
            field_names |= keys
            if name not in EXPECTED:
                blockers.add("unexpected event: " + name)
            forbidden = keys - GLOBALS - ENVELOPE - ALLOWED_EVENT.get(name, set())
            blockers.update("extra native property: " + key for key in forbidden)
            blockers.update("extra native envelope key: " + key
                            for key in set(event["top_keys"]) - TOP)
            if not event["geoip_disabled"]:
                blockers.add("missing geoip disable")
            if not event["person_profile_disabled"]:
                blockers.add("missing explicit person-profile disable")
            if not event["has_distinct_id"]:
                blockers.add("missing anonymous distinct id")
    complete = "done" in markers and EXPECTED <= set(count)
    if any(count[name] != 1 for name in EXPECTED):
        blockers.add("expected one capture of each synthetic allowlisted event")
    report = {
        "complete_probe": complete,
        "activation_ready": complete and not blockers,
        "event_counts": dict(count),
        "request_routes": dict(routes),
        "field_names": sorted(field_names),
        "blockers": sorted(blockers),
        "note": "No real provider tested. No customer data or token used; native values omitted.",
    }
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if complete else 1

if __name__ == "__main__":
    mode, journal = sys.argv[1:]
    path = pathlib.Path(journal)
    if mode == "serve":
        serve(path)
    elif mode == "inspect":
        sys.exit(inspect(path))
    else:
        sys.exit(2)
