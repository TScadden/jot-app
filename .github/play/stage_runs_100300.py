"""Stage exactly one verified Runs AAB as an INTERNAL DRAFT, never a rollout."""
import hashlib
import json
import os
from pathlib import Path

from google.auth.transport.requests import AuthorizedSession
from google.oauth2.service_account import Credentials

PACKAGE = "com.notel.notel"
EXPECTED_PREVIOUS = "100299"
NEXT = "100300"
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
    current = before.get("internal", [])
    alpha = before.get("alpha", [])
    assert state(current) == [("completed", (EXPECTED_PREVIOUS,))], f"Unexpected active/internal state {state(current)}"
    assert state(alpha) == [("completed", (EXPECTED_PREVIOUS,))], f"Unexpected active/alpha state {state(alpha)}"
    assert NEXT not in bundles(edit), "Version already uploaded; stop and inspect"
    print(f"Verified existing internal and alpha {EXPECTED_PREVIOUS}; draft-only staging of {NEXT}")
    with BUNDLE.open("rb") as file:
        uploaded = checked("POST", f"{upload}/{edit}/bundles", "upload signed AAB", params={"uploadType": "media"}, data=file, headers={"Content-Type": "application/octet-stream"})
    assert str(uploaded["versionCode"]) == NEXT, "Unexpected bundle version"
    if uploaded.get("sha256"):
        assert uploaded["sha256"].lower() == digest
    print(f"Bundle validated as version {NEXT}, SHA-256 {digest}")
    draft = {"name": "Tabs 100300 (Runs testing draft)", "versionCodes": [NEXT], "status": "draft", "releaseNotes": [{"language": "en-US", "text": "Runs improvements: weekly activity dashboard, easier workout connection and refresh, accurate GPX, TCX and FIT imports, optional private GPS routes, and transparent activity stickers."}]}
    checked("PUT", f"{root}/{edit}/tracks/internal", "attach internal DRAFT only", json={"track": "internal", "releases": current + [draft]})
    proposed = tracks(edit)
    assert state(proposed.get("internal", [])) == sorted([("completed", (EXPECTED_PREVIOUS,)), ("draft", (NEXT,))]), "Draft must coexist with prior active build"
    assert all(state(proposed.get(k, [])) == state(v) for k, v in before.items() if k != "internal"), "Non-internal track changed"
    checked("POST", f"{root}/{edit}:validate", "validate draft edit")
    checked("POST", f"{root}/{edit}:commit", "commit DRAFT edit")
    committed = True
    print(f"Committed internal draft edit {edit}; no rollout requested")
finally:
    if not committed:
        discard(edit)

readback = begin()
try:
    after = tracks(readback)
    assert state(after.get("internal", [])) == sorted([("completed", (EXPECTED_PREVIOUS,)), ("draft", (NEXT,))])
    assert state(after.get("alpha", [])) == [("completed", (EXPECTED_PREVIOUS,))]
    assert NEXT in bundles(readback)
    print(f"READBACK VERIFIED: internal active {EXPECTED_PREVIOUS} and draft {NEXT}; closed remains {EXPECTED_PREVIOUS}; no Runs distribution.")
finally:
    discard(readback)
