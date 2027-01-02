#!/usr/bin/env python3
"""Fail-closed verification for the separate red READ_STEPS-only archive."""
import argparse
import base64
import hashlib
import os
from pathlib import Path
import re
import xml.etree.ElementTree as ET
import zipfile

ROOT = Path(__file__).resolve().parents[2]
POLICY = ROOT / "flutter/android/app/src/staging/assets/tabs-staging-privacy.html"
POLICY_URL = "https://jottracker.com/tabs-staging-privacy.html"
ANDROID = "{http://schemas.android.com/apk/res/android}"
STAGE_PACKAGE = "com.notel.notel.staging"
STAGE_LABEL = "Tabs Staging"
NAMESPACE = "com.notel.notel.playground.flutter."
STEPS = "android.permission.health.READ_STEPS"
RATIONALE = "androidx.health.ACTION_SHOW_PERMISSIONS_RATIONALE"
USAGE = "android.intent.action.VIEW_PERMISSION_USAGE"
START_USAGE = "android.permission.START_VIEW_PERMISSION_USAGE"
PROD_CERTS = {
    "3E:6A:0B:3B:0B:95:DD:4D:09:34:C0:04:CA:A9:43:6D:E4:52:62:6F:1D:3A:B8:73:A0:39:FA:06:E3:BA:AD:CE",
    "8E:88:7B:9B:97:D0:B9:FA:2A:09:80:19:31:76:1B:7E:63:A7:0C:BC:5F:80:42:D0:D9:DC:CB:5E:13:5D:F1:3A",
}
FLAGS = (
    "PLAY_DECLARATION_CONFIRMED",
    "PROMPT_COPY_CONFIRMED",
    "LOCAL_PREVIEW_COPY_CONFIRMED",
    "PRIVACY_POLICY_CONFIRMED",
    "DELETION_RETENTION_CONFIRMED",
)
HOST = re.compile(r"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z](?:[a-z0-9-]{0,61}[a-z0-9])?$")
CERT = re.compile(r"^(?:[0-9A-F]{2}:){31}[0-9A-F]{2}$")
FORBIDDEN_PERMISSIONS = {
    "android.permission.READ_CALENDAR", "android.permission.WRITE_CALENDAR",
    "android.permission.BODY_SENSORS", "android.permission.BODY_SENSORS_BACKGROUND",
}
FORBIDDEN_COMPONENTS = (
    "WatchNoteListener", "WatchRefreshListener", "FirebaseInitProvider",
)
SECRET_NAMES = (
    "staging-upload.keystore", "google-services.json", "gradle.properties",
    ".env", "key.properties", "local.properties",
)


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def policy_digest(payload):
    return hashlib.sha256(payload).hexdigest()


def canonical_https_origin(host, url, fixture=False):
    return (isinstance(host, str) and len(host) <= 253 and bool(HOST.fullmatch(host))
            and host not in {"api.jottracker.com", "jottracker.com", "www.jottracker.com", "localhost"}
            and not host.endswith((".local", ".localhost", ".invalid", ".example", ".onion"))
            and (host == "staging.example.test" if fixture else not host.endswith(".test"))
            and url == "https://" + host)


def verify_config(env, policy):
    sha = env.get("GITHUB_SHA", "")
    require(env.get("GITHUB_REF") == "refs/heads/main"
            and env.get("GITHUB_EVENT_NAME") == "workflow_dispatch"
            and re.fullmatch("[0-9a-f]{40}", sha)
            and env.get("EXPECTED_MAIN_SHA") == sha
            and env.get("STAGING_HEALTH_REVIEWED_SHA") == sha,
            "Health archive requires exact manually reviewed main SHA")
    version = env.get("VERSION_CODE", "")
    require(re.fullmatch("[1-9][0-9]{0,9}", version) and int(version) <= 2100000000,
            "Explicit valid unused red version code required")
    require(canonical_https_origin(env.get("STAGING_HOST", ""), env.get("STAGING_URL", "")),
            "Exact dedicated real staging HTTPS origin required")
    cert = env.get("STAGING_CERT_SHA256", "")
    require(CERT.fullmatch(cert) and cert not in PROD_CERTS,
            "Separate approved staging fingerprint required")
    require(all(env.get("STAGING_HEALTH_" + flag) == "true" for flag in FLAGS),
            "Independent protected Play declaration, prompt, preview and policy review required")
    require(b"STAGING_RETENTION_DELETION_REVIEW_REQUIRED" not in policy,
            "Unresolved deletion/retention policy review blocks real archive")
    require(env.get("STAGING_HEALTH_POLICY_URL") == POLICY_URL
            and env.get("STAGING_HEALTH_POLICY_SHA256") == policy_digest(policy),
            "Protected policy URL and exact approved policy digest required")


def android_attr(node, key, default=""):
    return node.get(ANDROID + key, default)


def component_name(node):
    return android_attr(node, "name").split(".")[-1]


def actions(node):
    return {android_attr(x, "name") for x in node.findall("intent-filter/action")}


def categories(node):
    return {android_attr(x, "name") for x in node.findall("intent-filter/category")}


def resource_ids(resources, resource):
    # aapt2 dump resources: resource 0x... [package:]type/name
    return set(re.findall(r"resource\s+(0x[0-9a-fA-F]{8})\s+(?:[^\s:]+:)?" +
                          re.escape(resource) + r"(?:\s|$)", resources))


def has_icon(app, resources, attr):
    ids = resource_ids(resources, "mipmap/ic_staging_launcher")
    value = android_attr(app, attr)
    return bool(ids) and (value in {
        "@mipmap/ic_staging_launcher", "@com.notel.notel.staging:mipmap/ic_staging_launcher",
    } or value.lower().removeprefix("@ref/").removeprefix("@") in {i.lower() for i in ids})


def verify_manifest(xml, resources, origin, version):
    root = ET.fromstring(xml)
    require(root.tag == "manifest" and root.get("package") == STAGE_PACKAGE
            and android_attr(root, "versionCode") == str(version), "Wrong red package/version")
    perms = {android_attr(x, "name") for x in root
             if x.tag.startswith("uses-permission")}
    require({p for p in perms if p.startswith("android.permission.health.")} == {STEPS}
            and not (perms & FORBIDDEN_PERMISSIONS), "Health archive must be foreground READ_STEPS only")
    app = root.find("application")
    require(app is not None and android_attr(app, "label") == STAGE_LABEL
            and android_attr(app, "allowBackup") == "false"
            and android_attr(app, "fullBackupContent") == "false", "Wrong red label/backup policy")
    require(has_icon(app, resources, "icon") and has_icon(app, resources, "roundIcon")
            and "mipmap/ic_tabs_staging_matte_background" in resources
            and "mipmap/ic_tabs_staging_matte_foreground" in resources, "Red launcher resources missing")
    metadata = {android_attr(x, "name"): android_attr(x, "value") for x in app.findall("meta-data")}
    require(metadata.get("tabs_staging_health_prompt_candidate") == "true"
            and metadata.get("tabs_staging_health_local_preview_candidate") == "true"
            and metadata.get("tabs_staging_health_prompt_origin") == origin,
            "Exact preview candidate flags/origin required")
    for key in ("firebase_messaging_auto_init_enabled", "firebase_analytics_collection_enabled",
                "firebase_crashlytics_collection_enabled"):
        require(metadata.get(key) == "false", "Firebase must stay disabled")
    require(not any(any(bad in android_attr(x, "name") for bad in FORBIDDEN_COMPONENTS)
                    for x in app.iter()), "Wear/Firebase component is forbidden")
    # Only the red rationale and permission-usage alias may handle these
    # actions. Preserve the ordinary MainActivity launcher, never route
    # health system intents through Flutter or its session machinery.
    candidates = {component_name(x): x for x in app
                  if x.tag in {"activity", "activity-alias"}}
    main = candidates.get("MainActivity")
    rationale = candidates.get("StagingHealthRationaleActivity")
    alias = candidates.get("StagingHealthPermissionUsageActivity")
    require(main is not None and "android.intent.action.MAIN" in actions(main)
            and "android.intent.category.LAUNCHER" in categories(main)
            and RATIONALE not in actions(main) and USAGE not in actions(main), "Launcher/rationale routing mismatch")
    require(rationale is not None and android_attr(rationale, "exported") == "true"
            and actions(rationale) == {RATIONALE}
            and "android.intent.category.DEFAULT" in categories(rationale), "Missing red rationale Activity")
    require(alias is not None and android_attr(alias, "exported") == "true"
            and android_attr(alias, "permission") == START_USAGE
            and android_attr(alias, "targetActivity").split(".")[-1] == "StagingHealthRationaleActivity"
            and actions(alias) == {USAGE} and "android.intent.category.HEALTH_PERMISSIONS" in categories(alias),
            "Missing restricted Android 14+ rationale alias")
    for name, node in candidates.items():
        require((RATIONALE not in actions(node) or name == "StagingHealthRationaleActivity")
                and (USAGE not in actions(node) or name == "StagingHealthPermissionUsageActivity"),
                "Unexpected Health Connect rationale handler")


def secret_needles(env):
    password = env.get("STAGING_PASSWORD", "")
    key = env.get("STAGING_KEYSTORE", "")
    require(password and key, "Secret scan requires runner-only staging signing inputs")
    try:
        decoded = base64.b64decode(key, validate=True)
    except ValueError:
        raise ValueError("Invalid separate staging key material") from None
    require(decoded, "Empty staging key")
    return (password.encode(), key.encode(), decoded)


def verify_zip(path, policy, needles=()):
    # ZIP members, including decompressed resources, must not contain the
    # staged signing material. Scan without printing values or paths.
    with zipfile.ZipFile(path) as bundle:
        names = bundle.namelist()
        policy_names = [name for name in names if name in {
            "assets/tabs-staging-privacy.html", "base/assets/tabs-staging-privacy.html",
        }]
        require(len(policy_names) == 1 and bundle.read(policy_names[0]) == policy,
                "Bundled rationale is not identical to approved public policy")
        require(not any(Path(name).name.lower() in SECRET_NAMES or
                        Path(name).suffix.lower() in {".jks", ".keystore", ".p12", ".pfx", ".pem"}
                        for name in names), "Signing/config secret file in bundle")
        if needles:
            keep = max(map(len, needles)) - 1
            for entry in bundle.infolist():
                if entry.is_dir():
                    continue
                tail = b""
                with bundle.open(entry) as stream:
                    while chunk := stream.read(1024 * 1024):
                        data = tail + chunk
                        require(not any(n in data for n in needles),
                                "Signing secret matched packaged content")
                        tail = data[-keep:] if keep else b""


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("config")
    manifest = commands.add_parser("manifest")
    manifest.add_argument("--xml", required=True, type=Path)
    manifest.add_argument("--resources", required=True, type=Path)
    manifest.add_argument("--origin", required=True)
    manifest.add_argument("--version", required=True)
    packed = commands.add_parser("bundle")
    packed.add_argument("--file", required=True, type=Path)
    packed.add_argument("--scan-secrets", action="store_true")
    remote = commands.add_parser("policy-match")
    remote.add_argument("--download", required=True, type=Path)
    args = parser.parse_args()
    try:
        policy = POLICY.read_bytes()
        if args.command == "config":
            verify_config(os.environ, policy)
        elif args.command == "manifest":
            verify_manifest(args.xml.read_text(), args.resources.read_text(), args.origin, args.version)
        elif args.command == "bundle":
            verify_zip(args.file, policy, secret_needles(os.environ) if args.scan_secrets else ())
        elif args.command == "policy-match":
            require(args.download.read_bytes() == policy,
                    "Published policy differs from bundled rationale")
    except (ValueError, ET.ParseError, zipfile.BadZipFile, OSError):
        # No exception text that could contain secrets, host or paths.
        raise SystemExit("Staging Health archive verification failed closed.") from None
    print("Staging Health archive verification passed:", args.command)


if __name__ == "__main__":
    main()
