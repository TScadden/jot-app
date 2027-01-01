"""Credential-free tests for the production-package release boundary."""
import os
import unittest
from unittest.mock import patch

import play_rollout


class PlayRolloutPolicyTest(unittest.TestCase):
    def test_only_explicit_closed_alpha_is_authorized(self):
        self.assertTrue(play_rollout.authorized_release(
            "com.notel.notel", ["alpha"], "true"))
        for package, tracks, approval in [
            ("com.notel.notel", ["internal"], "true"),
            ("com.notel.notel", ["production"], "true"),
            ("com.notel.notel", ["internal", "alpha"], "true"),
            ("com.notel.notel", ["custom-closed"], "true"),
            ("com.notel.notel", ["alpha"], None),
            ("com.notel.notel", ["alpha"], "false"),
            ("com.notel.notel.staging", ["alpha"], "true"),
            ("com.notel.notel.playground.flutter", ["alpha"], "true"),
        ]:
            with self.subTest(package=package, tracks=tracks, approved=approval):
                self.assertFalse(play_rollout.authorized_release(package, tracks, approval))

    def test_rejection_happens_before_credentials_or_api(self):
        for track, approval, package in [
            ("internal", "true", "com.notel.notel"),
            ("production", "true", "com.notel.notel"),
            ("alpha", "false", "com.notel.notel"),
            ("alpha", "true", "com.notel.notel.staging"),
        ]:
            with patch.dict(os.environ, {
                "PACKAGE_NAME": package, "VERSION_CODE": "123",
                "TRACKS": track, "PUBLISH_CLOSED_ALPHA": approval,
            }, clear=True):
                self.assertEqual(play_rollout.main(), 1)


if __name__ == "__main__":
    unittest.main()
