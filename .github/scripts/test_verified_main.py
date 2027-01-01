import copy
import unittest
from verified_main import REQUIRED_JOBS, WORKFLOW_ID, WORKFLOW_PATH, verified


class VerifiedMainTests(unittest.TestCase):
    def setUp(self):
        self.repo = "TScadden/jot-app"
        self.sha = "a" * 40
        self.run = {"id": 99, "workflow_id": WORKFLOW_ID, "path": WORKFLOW_PATH + "@refs/heads/main",
                    "head_sha": self.sha, "head_branch": "main", "event": "push",
                    "repository": {"full_name": self.repo}, "head_repository": {"full_name": self.repo},
                    "status": "completed", "conclusion": "success"}
        self.jobs = [{"name": name, "head_sha": self.sha, "run_id": 99,
                      "status": "completed", "conclusion": "success"} for name in REQUIRED_JOBS]

    def test_verified(self):
        self.assertTrue(verified(self.run, self.jobs, self.repo, self.sha))

    def test_wrong_provenance(self):
        for key, value in [("head_sha", "b" * 40), ("event", "pull_request"), ("head_branch", "other"),
                           ("workflow_id", 1), ("path", ".github/workflows/other.yml"),
                           ("head_repository", {"full_name": "Other/jot-app"}),
                           ("status", "in_progress"), ("conclusion", "failure")]:
            run = copy.deepcopy(self.run)
            run[key] = value
            with self.subTest(key=key):
                self.assertFalse(verified(run, self.jobs, self.repo, self.sha))

    def test_missing_shard_or_job(self):
        self.assertFalse(verified(self.run, self.jobs[:-1], self.repo, self.sha))

    def test_skipped_or_stale_job(self):
        for key, value in [("conclusion", "skipped"), ("head_sha", "b" * 40), ("run_id", 100)]:
            jobs = copy.deepcopy(self.jobs)
            jobs[0][key] = value
            with self.subTest(key=key):
                self.assertFalse(verified(self.run, jobs, self.repo, self.sha))

    def test_duplicate_job(self):
        jobs = self.jobs[:-1] + [self.jobs[0]]
        self.assertFalse(verified(self.run, jobs, self.repo, self.sha))


if __name__ == "__main__":
    unittest.main()
