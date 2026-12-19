"""Read-only: print every Play track's releases for the app.

Opens a Play edit, lists tracks (versionCodes, status, rollout,
release notes), and deletes the edit without committing anything.
"""
import json
import os

import google.auth.transport.requests
from google.oauth2 import service_account

API = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications"

creds = service_account.Credentials.from_service_account_info(
    json.loads(os.environ["PLAY_SERVICE_ACCOUNT_JSON"]),
    scopes=["https://www.googleapis.com/auth/androidpublisher"],
)
s = google.auth.transport.requests.AuthorizedSession(creds)
base = f"{API}/{os.environ['PACKAGE_NAME']}"
edit = s.post(f"{base}/edits", timeout=60).json()["id"]
try:
    for t in s.get(f"{base}/edits/{edit}/tracks", timeout=60).json().get("tracks", []):
        print(f"== track {t['track']}")
        for r in t.get("releases", []):
            notes = "; ".join(n.get("text", "")[:120] for n in r.get("releaseNotes", []))
            print(f"   {r.get('status')}  codes={r.get('versionCodes')}  "
                  f"fraction={r.get('userFraction')}  name={r.get('name')!r}  notes={notes!r}")
finally:
    s.delete(f"{base}/edits/{edit}", timeout=60)
