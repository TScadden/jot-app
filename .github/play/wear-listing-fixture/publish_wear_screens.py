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
}
# These are the exact four approved reordered phone ribbon files already
# delivered/published. Play reports eight phone assets; preserve ALL eight.
PHONE_RIBBON = [
    "766e6f3dd341a0a022cf5cbf0e2e7852f75789b341136ca971d35a8a9f36c3cc",
    "b907b6de4582a798595a3b4aec8f1b1fb5cf2ef2f769e807d1f012415f6f6f4e",
    "167ef7bf098d1411fea9d465aa63d826d816ce42cb3663c7a7ab372012a9afef",
    "56cd5be3e2bc67f9c446a30fa4b4e35e8a82dcce43aedf88f97012af441b4012",
]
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
    assert len(phone) == 8 and all(x[0] and x[1] for x in phone), "Unexpected phone asset inventory; stopping without commit."
    assert [x[1].lower() for x in phone if x[1].lower() in PHONE_RIBBON] == PHONE_RIBBON, "Approved phone ribbon inventory/order not confirmed; stop without commit."
    assert len(old) == 3, "Expected three existing Wear images; stopping without commit."
    print("Before: 8 phone screenshots, approved four ribbon hashes/order verified; 3 old Wear screenshots.")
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
    print("Verified after commit: eight unchanged phone images and only the approved Today Wear screenshot.")
finally:
    remove_edit(verification)
