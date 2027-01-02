import base64
import tempfile
import unittest
from pathlib import Path
import zipfile

from verify_staging_health_archive import (
    POLICY_URL, PROD_CERTS, FLAGS, verify_config, verify_manifest, verify_zip,
    policy_digest, secret_needles,
)

POLICY = b"<main>synthetic policy</main>"
SHA = "a" * 40
CERT = ":".join(["AA"] * 32)
ORIGIN = "https://staging.example.net"
RESOURCES = ("resource 0x7f010001 com.notel.notel.staging:mipmap/ic_staging_launcher\n"
             "resource 0x7f010002 mipmap/ic_tabs_staging_matte_background\n"
             "resource 0x7f010003 mipmap/ic_tabs_staging_matte_foreground\n")
XML = '''<manifest xmlns:android="http://schemas.android.com/apk/res/android"
package="com.notel.notel.staging" android:versionCode="42">
<uses-permission android:name="android.permission.health.READ_STEPS"/>
<uses-permission android:name="android.permission.INTERNET"/>
<application android:label="Tabs Staging" android:allowBackup="false" android:fullBackupContent="false"
android:icon="@mipmap/ic_staging_launcher" android:roundIcon="@0x7f010001">
<meta-data android:name="tabs_staging_health_prompt_candidate" android:value="true"/>
<meta-data android:name="tabs_staging_health_local_preview_candidate" android:value="true"/>
<meta-data android:name="tabs_staging_health_prompt_origin" android:value="https://staging.example.net"/>
<meta-data android:name="firebase_messaging_auto_init_enabled" android:value="false"/>
<meta-data android:name="firebase_analytics_collection_enabled" android:value="false"/>
<meta-data android:name="firebase_crashlytics_collection_enabled" android:value="false"/>
<activity android:name=".MainActivity"><intent-filter><action android:name="android.intent.action.MAIN"/>
<category android:name="android.intent.category.LAUNCHER"/></intent-filter></activity>
<activity android:name=".StagingHealthRationaleActivity" android:exported="true">
<intent-filter><action android:name="androidx.health.ACTION_SHOW_PERMISSIONS_RATIONALE"/>
<category android:name="android.intent.category.DEFAULT"/></intent-filter></activity>
<activity-alias android:name=".StagingHealthPermissionUsageActivity" android:exported="true"
android:targetActivity=".StagingHealthRationaleActivity" android:permission="android.permission.START_VIEW_PERMISSION_USAGE">
<intent-filter><action android:name="android.intent.action.VIEW_PERMISSION_USAGE"/>
<category android:name="android.intent.category.HEALTH_PERMISSIONS"/></intent-filter></activity-alias>
</application></manifest>'''


def config():
    return {
        "GITHUB_SHA": SHA, "EXPECTED_MAIN_SHA": SHA, "STAGING_HEALTH_REVIEWED_SHA": SHA,
        "GITHUB_REF": "refs/heads/main", "GITHUB_EVENT_NAME": "workflow_dispatch",
        "VERSION_CODE": "42", "STAGING_HOST": "staging.example.net", "STAGING_URL": ORIGIN,
        "STAGING_CERT_SHA256": CERT, "STAGING_HEALTH_POLICY_URL": POLICY_URL,
        "STAGING_HEALTH_POLICY_SHA256": policy_digest(POLICY),
        **{"STAGING_HEALTH_" + flag: "true" for flag in FLAGS},
    }


class ArchiveGateTests(unittest.TestCase):
    def test_config_fail_closed(self):
        verify_config(config(), POLICY)
        pending = POLICY + b'STAGING_RETENTION_DELETION_REVIEW_REQUIRED'
        with self.assertRaises(ValueError):
            verify_config({**config(), 'STAGING_HEALTH_POLICY_SHA256': policy_digest(pending)}, pending)
        cases = [
            {"GITHUB_REF": "refs/heads/feature"},
            {"GITHUB_EVENT_NAME": "push"},
            {"EXPECTED_MAIN_SHA": "b" * 40},
            {"STAGING_HEALTH_REVIEWED_SHA": ""},
            {"VERSION_CODE": "01"}, {"VERSION_CODE": "2100000001"},
            {"STAGING_HOST": "api.jottracker.com", "STAGING_URL": "https://api.jottracker.com"},
            {"STAGING_HOST": "staging.example.test", "STAGING_URL": "https://staging.example.test"},
            {"STAGING_URL": ORIGIN + "/"}, {"STAGING_URL": "http://staging.example.net"},
            {"STAGING_CERT_SHA256": "not a fingerprint"},
            *({"STAGING_CERT_SHA256": cert} for cert in PROD_CERTS),
            {"STAGING_HEALTH_POLICY_URL": POLICY_URL + "?other"},
            {"STAGING_HEALTH_POLICY_SHA256": "0" * 64},
            *({"STAGING_HEALTH_" + flag: v} for flag in FLAGS for v in ("", "false")),
        ]
        for overrides in cases:
            with self.subTest(overrides=overrides), self.assertRaises(ValueError):
                verify_config({**config(), **overrides}, POLICY)

    def test_manifest_exact_steps_and_rationale(self):
        verify_manifest(XML, RESOURCES, ORIGIN, 42)
        for permission in ("android.permission.health.READ_HEART_RATE",
                           "android.permission.health.WRITE_STEPS",
                           "android.permission.health.READ_HEALTH_DATA_HISTORY",
                           "android.permission.health.READ_HEALTH_DATA_IN_BACKGROUND",
                           "android.permission.READ_CALENDAR",
                           "android.permission.BODY_SENSORS"):
            bad = XML.replace("<application", f'<uses-permission-sdk-23 android:name="{permission}"/><application')
            with self.subTest(permission=permission), self.assertRaises(ValueError):
                verify_manifest(bad, RESOURCES, ORIGIN, 42)
        for old, new in [
            ("com.notel.notel.staging", "com.notel.notel"),
            ("Tabs Staging", "Tabs"),
            ("@mipmap/ic_staging_launcher", "@mipmap/ic_launcher"),
            ("android:versionCode=\"42\"", "android:versionCode=\"43\""),
            ("android:allowBackup=\"false\"", "android:allowBackup=\"true\""),
            ("android.permission.health.READ_STEPS", "android.permission.INTERNET"),
            ('tabs_staging_health_local_preview_candidate" android:value="true"', 'tabs_staging_health_local_preview_candidate" android:value="false"'),
            (ORIGIN, "https://api.jottracker.com"),
            ("android.permission.START_VIEW_PERMISSION_USAGE", "android.permission.INTERNET"),
            ("android:targetActivity=\".StagingHealthRationaleActivity\"", "android:targetActivity=\".MainActivity\""),
            ("<application", "<application"), # separate injected-component tests below
        ]:
            if old == new:
                continue
            with self.subTest(old=old), self.assertRaises(ValueError):
                verify_manifest(XML.replace(old, new), RESOURCES, ORIGIN, 42)
        for node in (
            '<provider android:name="com.google.firebase.provider.FirebaseInitProvider"/>',
            '<service android:name=".WatchNoteListener"/>',
            '<activity android:name=".Other"><intent-filter><action android:name="androidx.health.ACTION_SHOW_PERMISSIONS_RATIONALE"/></intent-filter></activity>',
        ):
            with self.assertRaises(ValueError):
                verify_manifest(XML.replace("</application>", node + "</application>"), RESOURCES, ORIGIN, 42)
        with self.assertRaises(ValueError):
            verify_manifest(XML, RESOURCES.replace("mipmap/ic_tabs_staging_matte_background", "mipmap/purple"), ORIGIN, 42)

    def test_policy_bundle_and_signing_secrets(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "synthetic.apk"
            env = {"STAGING_PASSWORD": "synthetic-secret-boundary",
                   "STAGING_KEYSTORE": base64.b64encode(b"fictional keystore bytes").decode()}
            needles = secret_needles(env)
            for filename in ("assets/tabs-staging-privacy.html", "base/assets/tabs-staging-privacy.html"):
                with zipfile.ZipFile(path, "w") as bundle:
                    bundle.writestr(filename, POLICY)
                    bundle.writestr("lib/fake.so", b"ordinary bytes")
                verify_zip(path, POLICY, needles)
            for name, data in [
                ("assets/gradle.properties", b"bad"),
                ("assets/embedded.jks", b"bad"),
                ("lib/fake.so", b"x" * (1024 * 1024 - 5) + needles[0]),
                ("lib/fake.so", needles[2]),
                ("lib/fake.so", needles[1]),
                ("base/assets/tabs-staging-privacy.html", b"duplicate"),
            ]:
                with zipfile.ZipFile(path, "w") as bundle:
                    bundle.writestr("assets/tabs-staging-privacy.html", POLICY)
                    bundle.writestr(name, data)
                with self.assertRaises(ValueError):
                    verify_zip(path, POLICY, needles)
            with zipfile.ZipFile(path, "w") as bundle:
                bundle.writestr("assets/tabs-staging-privacy.html", b"not approved")
            with self.assertRaises(ValueError):
                verify_zip(path, POLICY, needles)


if __name__ == "__main__":
    unittest.main()
