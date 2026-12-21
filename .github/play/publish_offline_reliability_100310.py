"""Publish verified Complete spike timing and offline recovery 100310 to Internal and Closed Alpha only."""
import hashlib
import json
import os
from pathlib import Path

from google.auth.transport.requests import AuthorizedSession
from google.oauth2.service_account import Credentials

PACKAGE = "com.notel.notel"
EXPECTED_PREVIOUS = "100309"
NEXT = "100310"
BUNDLE = Path("verified-phone/app-prod-release.aab")
assert BUNDLE.is_file() and BUNDLE.stat().st_size > 0
digest = hashlib.sha256(BUNDLE.read_bytes()).hexdigest()
creds = Credentials.from_service_account_info(json.loads(os.environ["PLAY_SERVICE_ACCOUNT_JSON"]), scopes=["https://www.googleapis.com/auth/androidpublisher"])
session = AuthorizedSession(creds)
root = f"https://androidpublisher.googleapis.com/androidpublisher/v3/applications/{PACKAGE}/edits"
upload = f"https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/{PACKAGE}/edits"

def checked(method, url, label, **kwargs):
    r = session.request(method, url, timeout=300, **kwargs)
    if not r.ok:
        # Never print credentials, request headers, or raw account data.
        try:
            message = r.json().get("error", {}).get("message", "")
        except Exception:
            message = ""
        raise RuntimeError(f"{label} HTTP {r.status_code}: {message[:400]}")
    return r.json() if r.content else {}

def begin():
    return checked("POST", root, "create edit", json={})["id"]

def tracks(edit):
    return {t["track"]: t.get("releases", []) for t in checked("GET", f"{root}/{edit}/tracks", "list tracks").get("tracks", [])}

def bundles(edit):
    return {str(b["versionCode"]): b for b in checked("GET", f"{root}/{edit}/bundles", "list bundles").get("bundles", [])}

def state(releases):
    return sorted((r.get("status"), tuple(sorted(map(str, r.get("versionCodes", []))))) for r in releases)

def discard(edit):
    try:
        checked("DELETE", f"{root}/{edit}", "discard edit")
    except Exception:
        print("Unable to discard unused edit; no commit requested.")

edit = begin()
committed = False
try:
    before = tracks(edit)
    for target in ("internal", "alpha"):
        assert state(before.get(target, [])) == [("completed", (EXPECTED_PREVIOUS,))], f"Unexpected {target} state {state(before.get(target, []))}; inspect before retrying"
    assert NEXT not in bundles(edit), "Version already uploaded; stop and inspect"
    print(f"Verified internal and alpha {EXPECTED_PREVIOUS}; publishing {NEXT} only to these two tracks")
    with BUNDLE.open("rb") as file:
        uploaded = checked("POST", f"{upload}/{edit}/bundles", "upload signed AAB", params={"uploadType": "media"}, data=file, headers={"Content-Type": "application/octet-stream"})
    assert str(uploaded["versionCode"]) == NEXT, "Unexpected bundle version"
    assert uploaded.get("sha256", "").lower() == digest, "Uploaded bundle digest mismatch"
    print(f"Bundle validated as version {NEXT}, SHA-256 {digest}")
    release = {"name": "Tabs 100310 (Complete spike timing and offline recovery)", "versionCodes": [NEXT], "status": "completed", "releaseNotes": [{"language": "en-US", "text": "All detected spike start hours are recorded locally during existing health captures, Key Metrics shows available device data without waiting for the server, and medication retries keep the original entry identity to prevent duplicates."}]}
    for target in ("internal", "alpha"):
        checked("PUT", f"{root}/{edit}/tracks/{target}", f"set {target} release", json={"track": target, "releases": [release]})
    proposed = tracks(edit)
    assert set(proposed) == set(before)
    for target in ("internal", "alpha"):
        assert state(proposed.get(target, [])) == [("completed", (NEXT,))]
    assert all(proposed[k] == v for k, v in before.items() if k not in ("internal", "alpha")), "Non-testing track changed"
    checked("POST", f"{root}/{edit}:validate", "validate testing edit")
    checked("POST", f"{root}/{edit}:commit", "commit testing edit")
    committed = True
    print(f"Successfully committed testing edit {edit}: internal, alpha only")
finally:
    if not committed:
        discard(edit)

readback = begin()
try:
    after = tracks(readback)
    for target in ("internal", "alpha"):
        assert state(after.get(target, [])) == [("completed", (NEXT,))]
    assert all(after.get(k) == v for k,v in before.items() if k not in ("internal", "alpha")), "Non-testing track changed"
    assert NEXT in bundles(readback)
    print(f"READBACK VERIFIED: API accepted {NEXT} on internal and alpha. Availability after Play review must be checked separately.")
finally:
    discard(readback)
