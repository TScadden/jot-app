"""Replace only authorized en-US Wear screenshots; no release, track or other listing writes."""
import hashlib
import json
import os
from pathlib import Path
import struct

from google.auth.transport.requests import AuthorizedSession
from google.oauth2.service_account import Credentials

PACKAGE = "com.notel.notel"
LOCALE = "en-US"
EXPECTED = {
    "Tabs-Wear-01-Today.png": "5f4aaf20dd65b8c8f05fc89930298e2c9e2e5db9c29b809e2d3ca584b2f6fc6c",
    "Tabs-Wear-03-Quick-Log.png": "b63e84ac8c5af470ef4326f1a79b2028bccd5debece9aaada5064df1bca40063",
}
files = []
for name, digest in EXPECTED.items():
    p = Path("wear-listing") / name
    data = p.read_bytes()
    assert hashlib.sha256(data).hexdigest() == digest, name
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    w, h = struct.unpack(">II", data[16:24])
    assert w == h and w >= 384
    files.append((name, digest, data))

creds = Credentials.from_service_account_info(
    json.loads(os.environ["PLAY_SERVICE_ACCOUNT_JSON"]),
    scopes=["https://www.googleapis.com/auth/androidpublisher"],
)
session = AuthorizedSession(creds)
root = f"https://androidpublisher.googleapis.com/androidpublisher/v3/applications/{PACKAGE}/edits"
upload = f"https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/{PACKAGE}/edits"

def checked(method, url, label, **kwargs):
    response = session.request(method, url, timeout=90, **kwargs)
    if not response.ok:
        # No response payload or credentials printed.
        raise RuntimeError(f"{label} failed with HTTP {response.status_code}")
    return response.json() if response.content else {}

def begin():
    return checked("POST", root, "create edit", json={})["id"]

def images(edit, kind):
    result = checked("GET", f"{root}/{edit}/listings/{LOCALE}/{kind}", f"list {kind}")
    return [(x["id"], x.get("sha256", "")) for x in result.get("images", [])]

def remove_edit(edit):
    try:
        checked("DELETE", f"{root}/{edit}", "delete unused edit")
    except Exception:
        print("Unable to discard unused edit; no commit requested.")

edit = begin()
committed = False
try:
    phone = images(edit, "phoneScreenshots")
    old = images(edit, "wearScreenshots")
    print(f"Readback: phone={len(phone)}, wear={len(old)}, phone SHA256 present={sum(bool(x[1]) for x in phone)}, wear SHA256 present={sum(bool(x[1]) for x in old)}", flush=True)
    # Some Play responses omit the optional image digest; stable image IDs
    # still let us verify the untouched phone collection in the same edit.
    assert len(phone) == 4 and all(x[0] for x in phone), "Expected four existing phone ribbon images; stopping without commit."
    assert len(old) == 3, "Expected three existing Wear images; stopping without commit."
    print("Before: 4 phone screenshots; 3 old Wear screenshots.")
    # Only the Wear screenshot image collection is replaced in this private edit.
    checked("DELETE", f"{root}/{edit}/listings/{LOCALE}/wearScreenshots", "clear Wear images")
    new = []
    for name, digest, data in files:
        result = checked("POST", f"{upload}/{edit}/listings/{LOCALE}/wearScreenshots",
            f"upload {name}", params={"uploadType":"media"},
            headers={"Content-Type":"image/png"}, data=data)["image"]
        assert result.get("sha256", "").lower() == digest, "Upload hash mismatch"
        new.append((result["id"], result["sha256"]))
        print(f"Verified upload: {name}")
    assert images(edit, "phoneScreenshots") == phone, "Phone screenshots changed; do not commit"
    assert images(edit, "wearScreenshots") == new, "Wear screenshot sequence mismatch; do not commit"
    checked("POST", f"{root}/{edit}:validate", "validate Wear-only edit")
    checked("POST", f"{root}/{edit}:commit", "commit Wear-only edit")
    committed = True
    print("Successfully committed Wear-only en-US listing edit; app binary and tracks untouched.")
finally:
    if not committed:
        remove_edit(edit)

# Read back through an unused edit to confirm the committed asset collection.
# There are no writes to the listing on this read-back.
verification = begin()
try:
    assert images(verification, "phoneScreenshots") == phone
    assert [x[1].lower() for x in images(verification, "wearScreenshots")] == list(EXPECTED.values())
    print("Verified after commit: four unchanged phone images and two expected Wear screenshots.")
finally:
    remove_edit(verification)
