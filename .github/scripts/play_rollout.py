"""Roll out an already-uploaded Play release on testing tracks.

Sets the release holding VERSION_CODE on each track in TRACKS to
status `completed` (full rollout) in one Play edit, then commits it.
Any testing track (internal, alpha, or a custom closed track) is
allowed; production is refused. The service-account JSON comes
from PLAY_SERVICE_ACCOUNT_JSON and is never printed.
"""
import json
import os
import sys

import google.auth.transport.requests
from google.oauth2 import service_account

FORBIDDEN_TRACKS = {"production"}
API = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications"


def main() -> int:
    package = os.environ["PACKAGE_NAME"]
    version_code = os.environ["VERSION_CODE"].strip()
    tracks = [t.strip() for t in os.environ["TRACKS"].split(",") if t.strip()]
    if not version_code.isdigit():
        print(f"::error::version_code {version_code!r} is not an integer")
        return 1
    bad = [t for t in tracks if t.lower() in FORBIDDEN_TRACKS]
    if bad or not tracks:
        print(f"::error::refusing tracks {bad or tracks}: production is never rolled out here")
        return 1

    creds = service_account.Credentials.from_service_account_info(
        json.loads(os.environ["PLAY_SERVICE_ACCOUNT_JSON"]),
        scopes=["https://www.googleapis.com/auth/androidpublisher"],
    )
    session = google.auth.transport.requests.AuthorizedSession(creds)
    base = f"{API}/{package}"

    def call(method, url, **kw):
        r = session.request(method, url, timeout=60, **kw)
        if r.status_code >= 300:
            print(f"::error::{method} {url.replace(base, '')} -> {r.status_code}: {r.text[:500]}")
            sys.exit(1)
        return r.json() if r.text else {}

    edit = call("POST", f"{base}/edits")["id"]
    for track in tracks:
        current = call("GET", f"{base}/edits/{edit}/tracks/{track}")
        releases = current.get("releases", [])
        target = next((r for r in releases if version_code in r.get("versionCodes", [])), None)
        if target is None:
            if track == "internal":
                print(f"::error::versionCode {version_code} is not on the internal track")
                sys.exit(1)
            # Not on this track yet: add it as a new release of the same build.
            target = {"versionCodes": [version_code]}
        target = {k: v for k, v in target.items() if k not in ("userFraction",)}
        target["status"] = "completed"
        notes_file = os.environ.get("RELEASE_NOTES_FILE", "")
        if notes_file and os.path.exists(notes_file):
            text = open(notes_file, encoding="utf-8").read().strip()[:500]
            target["releaseNotes"] = [{"language": "en-US", "text": text}]
        call("PUT", f"{base}/edits/{edit}/tracks/{track}",
             json={"track": track, "releases": [target]})
        print(f"{track}: versionCode {version_code} set to completed")
    call("POST", f"{base}/edits/{edit}:commit")
    print("Committed: release rolled out.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
