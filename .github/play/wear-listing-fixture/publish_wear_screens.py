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
# Inventory independently read from the authorized Play API and visually
# reviewed. Preserve every phone asset, in order, regardless of artwork.
PHONE_BEFORE = [
    ("931039804754930587", "ae9372c2e312ba343f8c9831bebc96ccc0ef427f5f5fd4a86c08bb709e13e8cc"),
    ("8582563281793739063", "d2e790760a184b47780e0959f794437acf4bdb0713dec1314fe4a876624d3685"),
    ("4570529383176776400", "3d4bcea8f8707169bab00ac408feb7a40e05c59f946d89ceedff9df9bd5306f4"),
    ("9027001232209221605", "00f7c5014f209a2350c62b4bc4cb5b36a4440f441ab730e26215fa77f61b49df"),
    ("11974828985448124105", "5c9f6deb458174a946b659425c24fd4c64b8feec39f73bb47b51b2e2bf10ec95"),
    ("6206334168052170888", "89cdaf0846b55f4a7f5e429298086f30b8f7e634af8116976eedfa2cbf1759af"),
    ("4498290707166812149", "cb4321226fd822bfc724808fa31c93c54e416a159e1fa7990aafa9a0e30e6b3b"),
    ("16164292250158262955", "8de796c7d78d98f4e8b9be812ef076e3331c3a249238cba095503d5a69760743"),
]
WEAR_BEFORE = [
    ("13375278506244370108", "e784ca8dd038be31ea8167e3f2f90f2be5d0e641c459cc668f42ec8969b5098f"),
    ("4292616362249771137", "8b3710d7cf74b8df339c69572c10dd67604261fc3e955208fda291caa0204403"),
    ("5233162744433223362", "2d29f91756bed33af7fe0d8bd40f729237fb2c829a208a27d9cdfb5f19ec98b7"),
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
    assert phone == PHONE_BEFORE, "Phone image inventory changed since review; no commit."
    assert old == WEAR_BEFORE, "Wear image inventory changed since review; no commit."
    print("Before: exact eight existing phone and three existing Wear IDs/hashes/order verified.")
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
