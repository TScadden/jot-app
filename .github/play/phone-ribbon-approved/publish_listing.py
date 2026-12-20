"""Apply the founder-approved English store name and four phone ribbon images only."""
import hashlib
import json
import os
from pathlib import Path
import re
import struct

from google.auth.transport.requests import AuthorizedSession
from google.oauth2.service_account import Credentials

PACKAGE = "com.notel.notel"
LOCALE = "en-US"
TITLE = "Tabs - Health Notepad"
assert len(TITLE) <= 30
EXPECTED = {
    "Tabs-Play-Ribbon-Reordered-01.png": "766e6f3dd341a0a022cf5cbf0e2e7852f75789b341136ca971d35a8a9f36c3cc",
    "Tabs-Play-Ribbon-Reordered-02.png": "b907b6de4582a798595a3b4aec8f1b1fb5cf2ef2f769e807d1f012415f6f6f4e",
    "Tabs-Play-Ribbon-Reordered-03.png": "167ef7bf098d1411fea9d465aa63d826d816ce42cb3663c7a7ab372012a9afef",
    "Tabs-Play-Ribbon-Reordered-04.png": "56cd5be3e2bc67f9c446a30fa4b4e35e8a82dcce43aedf88f97012af441b4012",
}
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
TODAY_SHA = "5f4aaf20dd65b8c8f05fc89930298e2c9e2e5db9c29b809e2d3ca584b2f6fc6c"
files = []
for name, digest in EXPECTED.items():
    p = Path(".github/play/phone-ribbon-approved") / name
    data = p.read_bytes()
    assert hashlib.sha256(data).hexdigest() == digest, name
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    w,h=struct.unpack(">II",data[16:24])
    assert (w,h)==(1080,1920), (name,w,h)
    files.append((name,digest,data))
creds=Credentials.from_service_account_info(json.loads(os.environ["PLAY_SERVICE_ACCOUNT_JSON"]), scopes=["https://www.googleapis.com/auth/androidpublisher"])
session=AuthorizedSession(creds)
root=f"https://androidpublisher.googleapis.com/androidpublisher/v3/applications/{PACKAGE}/edits"
upload=f"https://androidpublisher.googleapis.com/upload/androidpublisher/v3/applications/{PACKAGE}/edits"

def checked(method,url,label,**kwargs):
    r=session.request(method,url,timeout=90,**kwargs)
    if not r.ok: raise RuntimeError(f"{label} failed with HTTP {r.status_code}")
    return r.json() if r.content else {}

def begin(): return checked("POST",root,"create edit",json={})["id"]
def images(edit,kind):
    result=checked("GET",f"{root}/{edit}/listings/{LOCALE}/{kind}",f"list {kind}")
    return [(x["id"],x.get("sha256","")) for x in result.get("images",[])]
def listing(edit):
    return checked("GET",f"{root}/{edit}/listings/{LOCALE}","read English listing")
def discard(edit):
    try:checked("DELETE",f"{root}/{edit}","delete unused edit")
    except Exception:print("Unable to discard unused edit; no additional commit requested.")

edit=begin(); committed=False
try:
    phone=images(edit,"phoneScreenshots")
    watch=images(edit,"wearScreenshots")
    before=listing(edit)
    normalized=re.sub(r"[^a-z0-9]","",before.get("title","").lower())
    print(f"Current English title: {before.get('title','')}")
    assert normalized in ("tabsainotepad","tabsaihealthnotepad","tabshealthnotepad"), "Unrecognized listing title; no write."
    assert phone==PHONE_BEFORE, "Phone image inventory changed since review; no write."
    assert len(watch)==1 and watch[0][1].lower()==TODAY_SHA, "Expected only accepted Today Wear screenshot; no write."
    expected_listing=dict(before,title=TITLE)
    checked("PATCH",f"{root}/{edit}/listings/{LOCALE}","patch approved title",json={"title":TITLE})
    assert listing(edit)==expected_listing, "Other listing fields changed; no commit."
    checked("DELETE",f"{root}/{edit}/listings/{LOCALE}/phoneScreenshots","clear old phone screenshots")
    new=[]
    for name,digest,data in files:
        result=checked("POST",f"{upload}/{edit}/listings/{LOCALE}/phoneScreenshots",f"upload {name}",params={"uploadType":"media"},headers={"Content-Type":"image/png"},data=data)["image"]
        assert result.get("sha256","").lower()==digest, "Upload hash mismatch"
        new.append((result["id"],result["sha256"]))
        print(f"Verified upload: {name}")
    assert images(edit,"phoneScreenshots")==new
    assert images(edit,"wearScreenshots")==watch
    assert listing(edit)==expected_listing
    checked("POST",f"{root}/{edit}:validate","validate phone listing edit")
    checked("POST",f"{root}/{edit}:commit","commit title and four phone screenshots")
    committed=True
    print("Successfully committed en-US title and four approved phone ribbon screenshots in order; Wear unchanged.")
finally:
    if not committed:discard(edit)

verification=begin()
try:
    assert listing(verification)==expected_listing
    assert [x[1].lower() for x in images(verification,"phoneScreenshots")]==list(EXPECTED.values())
    assert images(verification,"wearScreenshots")==watch
    print(f"Verified listing title: {TITLE}; exactly four approved phone screenshots; single Today Wear image unchanged.")
finally:discard(verification)
