"""Roll out an explicitly authorized purple Tabs release to Closed Alpha.

Internal belongs to the separate red Tabs Staging app. Public Production,
arbitrary tracks, and any other package are rejected before credentials or
the Android Publisher API are accessed.
"""
import json
import os
import sys

API = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications"


def authorized_release(package, tracks, approval):
    return package == "com.notel.notel" and tracks == ["alpha"] and approval == "true"


def main() -> int:
    package = os.environ["PACKAGE_NAME"]
    version_code = os.environ["VERSION_CODE"].strip()
    tracks = [t.strip() for t in os.environ["TRACKS"].split(",") if t.strip()]
    if not version_code.isdigit():
        print(f"::error::version_code {version_code!r} is not an integer")
        return 1
    if not authorized_release(package, tracks, os.environ.get("PUBLISH_CLOSED_ALPHA")):
        print("::error::refusing rollout: original Tabs, Closed Alpha and explicit authorization required")
        return 1

    # Import / access credentials only after all release-policy guards pass.
    import google.auth.transport.requests
    from google.oauth2 import service_account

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
            # Not on Closed Alpha yet: add the explicitly approved already-uploaded build.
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
