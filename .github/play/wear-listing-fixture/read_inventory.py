"""Read only the existing phone/Wear images and preserve their order for review."""
import json, os, pathlib
from urllib.parse import urlparse
import requests
from google.auth.transport.requests import AuthorizedSession
from google.oauth2.service_account import Credentials
creds = Credentials.from_service_account_info(json.loads(os.environ["PLAY_SERVICE_ACCOUNT_JSON"]), scopes=["https://www.googleapis.com/auth/androidpublisher"])
s=AuthorizedSession(creds)
root="https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.notel.notel/edits"
r=s.post(root,json={},timeout=60); r.raise_for_status(); edit=r.json()["id"]
out=pathlib.Path("inventory"); out.mkdir(exist_ok=True)
try:
    summary={}
    for kind in ("phoneScreenshots","wearScreenshots"):
        r=s.get(f"{root}/{edit}/listings/en-US/{kind}",timeout=60);r.raise_for_status()
        result=r.json().get("images",[])
        summary[kind]=[]
        for i,item in enumerate(result):
            meta={k:item.get(k) for k in ("id","sha256","sha1")}
            summary[kind].append(meta)
            url=item.get("url","")
            host=urlparse(url).hostname or ""
            if urlparse(url).scheme=="https" and (host.endswith(".googleusercontent.com") or host.endswith(".google.com") or host=="googleusercontent.com" or host=="google.com"):
                try:
                    # No service-account credentials sent to image hosts.
                    p=requests.get(url,timeout=30,allow_redirects=False)
                    if p.ok and p.headers.get("content-type","").startswith("image/"):
                        (out/f"{kind}-{i+1:02}.img").write_bytes(p.content)
                except requests.RequestException: pass
        print(kind,json.dumps(summary[kind]))
    (out/"inventory.json").write_text(json.dumps(summary,indent=2))
finally:
    r=s.delete(f"{root}/{edit}",timeout=60);r.raise_for_status()
print("Read-only inventory complete, unused edit discarded.")
