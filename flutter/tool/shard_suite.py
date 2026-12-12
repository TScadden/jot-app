#!/usr/bin/env python3
"""Run the Tabs Flutter test suite in parallel and reconcile its machine reports."""

import argparse
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time


PACKAGE = Path(__file__).resolve().parents[1]
RESULTS = ("success", "failure", "error")
FIELDS = ("testDone", *RESULTS, "skipped")
TIMEOUT = 150 * 60


class ReconciliationError(Exception):
    """The evidence does not establish a complete run."""


@dataclass
class Report:
    suites: Counter
    per_file: dict
    counts: Counter
    success: bool


def read_report(path, cwd):
    """Account for every testDone, including the reporter's hidden events."""
    suites = {}
    tests = {}
    finished = set()
    per_file = {}
    counts = Counter()
    coverage = Counter()
    started = False
    success = None

    with path.open(encoding="utf-8") as stream:
        for line_number, line in enumerate(stream, 1):
            if not line.strip():
                continue
            try:
                batch = json.loads(line)
                events = batch if isinstance(batch, list) else [batch]
                for event in events:
                    if not isinstance(event, dict):
                        raise ValueError("expected a machine event object")
                    if success is not None:
                        raise ValueError("event after terminal done")
                    kind = event.get("type")
                    if kind is None and event.get("event") == "test.startedProcess":
                        continue
                    if not isinstance(kind, str):
                        raise ValueError("missing event type")
                    if not started:
                        if kind != "start":
                            raise ValueError("expected a start event")
                        started = True
                    elif kind == "start":
                        raise ValueError("duplicate start event")

                    if kind == "suite":
                        suite = event["suite"]
                        suite_id = suite["id"]
                        if type(suite_id) is not int or suite_id in suites:
                            raise ValueError("invalid or duplicate suite ID")
                        suite_path = (cwd / suite["path"]).resolve()
                        name = suite_path.relative_to(cwd).as_posix()
                        suites[suite_id] = name
                        coverage[name] += 1
                    elif kind == "testStart":
                        test = event["test"]
                        test_id = test["id"]
                        if type(test_id) is not int or test_id in tests:
                            raise ValueError("invalid or duplicate test ID")
                        tests[test_id] = suites[test["suiteID"]]
                    elif kind == "testDone":
                        test_id = event["testID"]
                        result = event["result"]
                        skipped = event["skipped"]
                        if (type(test_id) is not int or test_id in finished
                                or result not in RESULTS or type(skipped) is not bool):
                            raise ValueError("invalid or duplicate testDone")
                        file_counts = per_file.setdefault(tests[test_id], Counter())
                        for tally in (counts, file_counts):
                            tally["testDone"] += 1
                            tally[result] += 1
                            tally["skipped"] += skipped
                        finished.add(test_id)
                    elif kind == "done":
                        success = event["success"]
                        if type(success) is not bool:
                            raise ValueError("terminal done.success must be true or false")
            except (KeyError, TypeError, ValueError) as error:
                raise ReconciliationError(f"{path.name} line {line_number}: {error}") from error

    if success is None:
        raise ReconciliationError(f"{path.name}: missing terminal done event")
    if tests.keys() != finished or coverage.keys() != per_file.keys() or not finished:
        raise ReconciliationError(f"{path.name}: incomplete per-file testDone accounting")
    if success and (counts["failure"] or counts["error"]):
        raise ReconciliationError(f"{path.name}: done.success contradicts testDone results")
    return Report(coverage, per_file, counts, success)


def stop_process(process):
    if os.name == "nt":
        # Flutter's batch launcher owns a Dart process and its tester children.
        killed = subprocess.run(
            ["taskkill", "/PID", str(process.pid), "/T", "/F"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False,
        )
        if killed.returncode and process.poll() is None:
            process.kill()
    else:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    process.wait()


def run_flutter(command, cwd, stdout, stderr, deadline):
    with subprocess.Popen(
        command, cwd=cwd, stdout=stdout, stderr=stderr,
        start_new_session=os.name != "nt",
    ) as process:
        try:
            return process.wait(timeout=max(0, deadline - time.monotonic()))
        except BaseException:
            stop_process(process)
            raise


def run_shard(index, files, out_dir, work_dir, flutter, timeout):
    prefix = f"shard-{index}"
    cwd = work_dir / prefix / "tree" / "flutter"
    status = {"cwd": str(cwd), "returncode": None, "problem": None}
    deadline = time.monotonic() + timeout

    def ignore(directory, names):
        generated = {".git", ".dart_tool", ".gradle", ".flutter-plugins-dependencies", "build"}
        return [name for name in names
                if name in generated or Path(directory, name) == out_dir]

    try:
        shutil.copytree(PACKAGE, cwd, ignore=ignore)
        with (out_dir / f"{prefix}.pub.log").open("wb") as pub_log:
            pub_exit = run_flutter([flutter, "pub", "get"], cwd, pub_log, subprocess.STDOUT, deadline)
        if pub_exit:
            raise ReconciliationError(f"flutter pub get exited {pub_exit} (see {prefix}.pub.log)")
        with (out_dir / f"{prefix}.json").open("wb") as report, \
             (out_dir / f"{prefix}.stderr.log").open("wb") as stderr:
            command = [flutter, "test", "--machine", "--no-pub", "--concurrency=1", *files]
            status["returncode"] = run_flutter(command, cwd, report, stderr, deadline)
    except subprocess.TimeoutExpired:
        status["problem"] = f"timed out after {timeout:g} seconds"
    except (OSError, ReconciliationError) as error:
        status["problem"] = str(error)
    return status


def run_shards(partitions, out_dir, timeout):
    flutter = shutil.which("flutter")
    if flutter is None:
        raise ReconciliationError("flutter is missing from PATH")
    out_dir.mkdir(parents=True, exist_ok=True)
    if any(out_dir.iterdir()):
        raise ReconciliationError(f"run requires an empty output directory: {out_dir}")
    receipt = out_dir / "run.json"
    # Exclusive creation reserves the directory and leaves an incomplete receipt on interruption.
    with receipt.open("x", encoding="utf-8") as stream:
        with tempfile.TemporaryDirectory(prefix="work-", dir=out_dir) as work, \
             ThreadPoolExecutor(max_workers=len(partitions)) as pool:
            tasks = [
                pool.submit(run_shard, index, files, out_dir, Path(work), flutter, timeout)
                for index, files in enumerate(partitions, 1)
            ]
            statuses = [task.result() for task in tasks]
        json.dump({"partitions": partitions, "statuses": statuses}, stream, indent=2)
        stream.write("\n")


def describe_mismatch(expected, observed):
    issues = []
    for label, paths in (("missing", expected.keys() - observed.keys()),
                         ("unexpected", observed.keys() - expected.keys()),
                         ("duplicated", {name for name, count in observed.items() if count > 1})):
        if paths:
            issues.append(f"{label} ({len(paths)}): {', '.join(sorted(paths))}")
    return "; ".join(issues)


def describe_tally(label, counts, success):
    fields = " ".join(f"{name}={counts[name]}" for name in FIELDS)
    print(f"{label} {fields} done.success={str(success).lower()}")


def merge(partitions, out_dir):
    receipt = json.loads((out_dir / "run.json").read_text(encoding="utf-8"))
    if receipt["partitions"] != partitions or len(receipt["statuses"]) != len(partitions):
        raise ReconciliationError("run.json does not match the enumerated shard plan")
    expected = Counter(file for files in partitions for file in files)
    reports = []
    observed = Counter()
    issues = []
    names = {f"shard-{index}.json" for index in range(1, len(partitions) + 1)}
    extra = {path.name for path in out_dir.glob("shard-*.json")} - names
    if extra:
        issues.append(f"unexpected shard reports: {', '.join(sorted(extra))}")
    for index, (files, status) in enumerate(zip(partitions, receipt["statuses"]), 1):
        prefix = f"shard-{index}"
        try:
            if status["problem"] is not None:
                raise ReconciliationError(status["problem"])
            report = read_report(out_dir / f"{prefix}.json", Path(status["cwd"]))
            observed.update(report.suites)
            if type(status["returncode"]) is not int or status["returncode"] != int(not report.success):
                raise ReconciliationError(
                    f"process exit {status['returncode']} disagrees with done.success={report.success}"
                )
            if report.suites != Counter(files):
                raise ReconciliationError(describe_mismatch(Counter(files), report.suites))
            reports.append(report)
        except (OSError, UnicodeError, ReconciliationError) as error:
            issues.append(f"{prefix}: {error}")

    if observed != expected:
        issues.append(f"whole-suite coverage: {describe_mismatch(expected, observed)}")
    coverage = f"File coverage: {len(observed)}/{len(expected)} (executed/enumerated)"
    if issues:
        print(f"RECONCILIATION FAILED: {issues[0]}")
        for issue in issues[1:]:
            print(issue)
        print(coverage)
        return 2

    total = Counter()
    per_file = {}
    for report in reports:
        total.update(report.counts)
        per_file.update(report.per_file)
    success = all(report.success for report in reports)
    with (out_dir / "tally.json").open("w", encoding="utf-8") as stream:
        json.dump({**{name: total[name] for name in FIELDS},
                   "done.success": success,
                   "files": {file: {name: counts[name] for name in FIELDS}
                             for file, counts in sorted(per_file.items())}},
                  stream, indent=2)
        stream.write("\n")
    print("RECONCILED" if success else "TESTS FAILED (reconciled)")
    print(coverage)
    for index, report in enumerate(reports, 1):
        describe_tally(f"shard-{index}", report.counts, report.success)
    describe_tally("MERGED", total, success)
    return int(not success)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", nargs="?", choices=("run", "merge"), default="run")
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--shards", type=int, default=4)
    parser.add_argument("--timeout-seconds", type=int, default=TIMEOUT)
    parser.add_argument("--files", nargs="+", metavar="TEST", help="explicit subset, relative to flutter/")
    args = parser.parse_args()
    out_dir = args.out_dir.resolve()
    files = sorted(path.relative_to(PACKAGE).as_posix()
                   for path in (PACKAGE / "test").rglob("*_test.dart") if path.is_file())
    try:
        if args.files:
            selected = [(PACKAGE / file).resolve().relative_to(PACKAGE).as_posix()
                        for file in args.files]
            if len(set(selected)) != len(selected) or set(selected) - set(files):
                raise ReconciliationError("--files must name distinct enumerated test files")
            files = sorted(selected)
        if not 1 <= args.shards <= len(files):
            raise ReconciliationError("--shards must be between 1 and the enumerated file count")
        if args.timeout_seconds <= 0:
            raise ReconciliationError("--timeout-seconds must be positive")
        if out_dir == PACKAGE / "test" or PACKAGE / "test" in out_dir.parents:
            raise ReconciliationError("choose an output directory outside flutter/test")
        partitions = [files[index::args.shards] for index in range(args.shards)]
        if args.mode == "run":
            run_shards(partitions, out_dir, args.timeout_seconds)
        return merge(partitions, out_dir)
    except (OSError, KeyError, TypeError, ValueError, ReconciliationError) as error:
        print(f"RECONCILIATION FAILED: {error}")
        print(f"Enumerated test files: {len(files)}")
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
