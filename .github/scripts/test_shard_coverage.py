import json
from pathlib import Path
import unittest
from tempfile import TemporaryDirectory
from shard_coverage import assign_suites, expected_suites, report, verify


class CoverageTests(unittest.TestCase):
    def setUp(self):
        self.sha = "a" * 40
        self.paths = {f"test/file_{i}_test.dart" for i in range(4)}
        self.reports = [
            {"sha": self.sha, "shard": i, "suites": [f"test/file_{i}_test.dart"],
             "completed": 2, "skipped": 1}
            for i in range(4)
        ]

    def test_complete(self):
        self.assertEqual(verify(self.reports, self.paths, self.sha), (8, 4))

    def test_missing_shard(self):
        with self.assertRaises(ValueError):
            verify(self.reports[:-1], self.paths, self.sha)

    def test_overlap_or_omission(self):
        self.reports[1]["suites"] = self.reports[0]["suites"]
        with self.assertRaises(ValueError):
            verify(self.reports, self.paths, self.sha)

    def test_wrong_commit(self):
        self.reports[2]["sha"] = "b" * 40
        with self.assertRaises(ValueError):
            verify(self.reports, self.paths, self.sha)

    def test_absolute_and_batched_machine_paths(self):
        root = Path("/tmp/flutter").resolve()
        stream = json.dumps([{"type": "suite", "suite": {"path": str(root / "test/example_test.dart")}},
                             {"type": "testDone", "skipped": False}])
        self.assertEqual(report(stream, root, 0, self.sha)["suites"], ["test/example_test.dart"])

    def test_partition_keeps_complete_suites_disjoint(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            directory = root / "test" / "nested"
            directory.mkdir(parents=True)
            for i in range(19):
                (directory / f"suite_{i}_test.dart").write_text("x" * (i + 1))
            (directory / "not_test_helper.dart").write_text("helper")
            plan = assign_suites(root)
            self.assertEqual(plan, assign_suites(root))
            self.assertTrue(all(plan))
            self.assertEqual(len({p for shard in plan for p in shard}), 19)
            self.assertEqual(sum(len(shard) for shard in plan), 19)
            self.assertEqual(set().union(*map(set, plan)), expected_suites(root))

    def test_empty_machine_stream(self):
        with self.assertRaises(ValueError):
            report("{}", Path("/tmp/flutter"), 0, self.sha)


if __name__ == "__main__":
    unittest.main()
