#!/usr/bin/env python3
"""Complete-file Flutter shard coverage verification; no hand-maintained test allowlist."""
import argparse
from collections import Counter
import json
import os
from pathlib import Path
from urllib.parse import unquote, urlparse

SHARDS = 4


def expected_suites(root):
    # Matches Flutter's recursive test/ discovery of *_test.dart files.
    return {p.relative_to(root).as_posix()
            for p in (root / "test").rglob("*_test.dart") if p.is_file()}


def assign_suites(root):
    # Flutter's native shard flags partition test CASES, not just files.
    # Several Tabs widget suites share setup/teardown across cases; splitting
    # these cases changes the test environment. Partition complete FILES.
    # Greedy byte-size weighting balances large files without a maintained
    # allowlist or historical run dependency. All runners compute the
    # deterministic same plan from the exact checkout.
    expected = expected_suites(root)
    if len(expected) < SHARDS:
        raise ValueError("not enough complete suites to shard")
    groups = [[] for _ in range(SHARDS)]
    weights = [0] * SHARDS
    for path in sorted(expected, key=lambda p: (-(root / p).stat().st_size, p)):
        if "\n" in path or "\r" in path:
            raise ValueError("invalid test path")
        shard = min(range(SHARDS), key=lambda i: (weights[i], i))
        groups[shard].append(path)
        weights[shard] += max(1, (root / path).stat().st_size)
    if set().union(*map(set, groups)) != expected or sum(map(len, groups)) != len(expected):
        raise ValueError("invalid shard partition")
    return [sorted(group) for group in groups]


def suite_path(raw, root):
    if not isinstance(raw, str) or not raw.endswith("_test.dart"):
        return None
    if raw.startswith("file:"):
        raw = unquote(urlparse(raw).path)
    path = Path(raw)
    if not path.is_absolute():
        path = root / path
    return path.resolve().relative_to(root.resolve()).as_posix()


def report(stream, root, shard, sha):
    paths = set()
    count = skipped = 0
    for line in stream.splitlines():
        try:
            events = json.loads(line)
        except json.JSONDecodeError:
            # baseline_gate.py independently validates the machine stream.
            continue
        if isinstance(events, dict):
            events = [events]
        for ev in events:
            if ev.get("type") == "suite":
                path = suite_path(ev["suite"].get("path"), root)
                if path:
                    paths.add(path)
            elif ev.get("type") == "testDone":
                count += 1
                skipped += bool(ev.get("skipped"))
    if not paths or not count:
        raise ValueError("empty shard")
    return {"sha": sha, "shard": shard, "suites": sorted(paths),
            "completed": count, "skipped": skipped}


def verify(reports, expected, sha):
    if not expected or len(reports) != SHARDS:
        raise ValueError("missing expected files or shard reports")
    if {r["shard"] for r in reports} != set(range(SHARDS)):
        raise ValueError("wrong or duplicate shard index")
    if any(r["sha"] != sha or r["completed"] <= 0 or
           not 0 <= r["skipped"] <= r["completed"] or not r["suites"]
           for r in reports):
        raise ValueError("stale or empty shard report")
    counts = Counter(p for r in reports for p in r["suites"])
    missing = sorted(expected - counts.keys())
    extra = sorted(counts.keys() - expected)
    duplicates = sorted(p for p, n in counts.items() if n != 1)
    if missing or extra or duplicates:
        raise ValueError(f"coverage mismatch: missing={missing}, extra={extra}, duplicate={duplicates}")
    return sum(r["completed"] for r in reports), sum(r["skipped"] for r in reports)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path("flutter"))
    sub = parser.add_subparsers(dest="mode", required=True)
    plan = sub.add_parser("plan")
    plan.add_argument("--shard", type=int, required=True, choices=range(SHARDS))
    make = sub.add_parser("report")
    make.add_argument("--shard", type=int, required=True, choices=range(SHARDS))
    make.add_argument("--stream", type=Path, required=True)
    make.add_argument("--output", type=Path, required=True)
    check = sub.add_parser("verify")
    check.add_argument("--reports", type=Path, required=True)
    args = parser.parse_args()
    sha = os.environ["GITHUB_SHA"]
    root = args.root.resolve()
    if args.mode == "plan":
        print("\n".join(assign_suites(root)[args.shard]))
    elif args.mode == "report":
        data = report(args.stream.read_text(), root, args.shard, sha)
        args.output.write_text(json.dumps(data, sort_keys=True))
        print(f"Shard {args.shard}: {len(data['suites'])} suites, {data['completed']} completed")
    else:
        reports = [json.loads(p.read_text()) for p in sorted(args.reports.glob("shard-*.json"))]
        expected = expected_suites(root)
        completed, skipped = verify(reports, expected, sha)
        print(f"Verified exact coverage: {len(expected)} suites, {completed} completed, {skipped} skipped; all four shards passed")


if __name__ == "__main__":
    main()
