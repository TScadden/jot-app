#!/usr/bin/env python3
"""Reuse only GitHub's successful exact-main Flutter verification, never PR/cache results."""
import argparse
import json
import os
import re
import time
from urllib.parse import urlencode
from urllib.request import Request, urlopen

WORKFLOW_ID = 454218539
WORKFLOW_PATH = ".github/workflows/flutter-pr-check.yml"
REQUIRED_JOBS = {
    "Detect relevant changes", "Flutter analyze + focused tests",
    "Verify all Flutter shard coverage", "Flutter PR check",
    *(f"Flutter test shard {i}" for i in range(4)),
}


def eligible(run, repo, sha):
    def full_name(name):
        return (run.get(name) or {}).get("full_name", "").lower()
    return (run.get("workflow_id") == WORKFLOW_ID
            and str(run.get("path", "")).split("@")[0] == WORKFLOW_PATH
            and run.get("head_sha") == sha and run.get("head_branch") == "main"
            and run.get("event") in {"push", "workflow_dispatch"}
            and full_name("repository") == repo.lower()
            and full_name("head_repository") == repo.lower())


def verified(run, jobs, repo, sha):
    if not eligible(run, repo, sha):
        return False
    if run.get("status") != "completed" or run.get("conclusion") != "success":
        return False
    if len(jobs) != len(REQUIRED_JOBS) or {j.get("name") for j in jobs} != REQUIRED_JOBS:
        return False
    return all(j.get("head_sha") == sha and j.get("run_id") == run["id"]
               and j.get("status") == "completed" and j.get("conclusion") == "success"
               for j in jobs)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--timeout-seconds", type=int, default=1800)
    args = parser.parse_args()
    sha = os.environ["GITHUB_SHA"]
    repo = os.environ["GITHUB_REPOSITORY"]
    if not re.fullmatch(r"[0-9a-f]{40}", sha) or not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo):
        raise SystemExit("invalid exact checkout identity")
    if os.environ.get("GITHUB_REF") != "refs/heads/main" or os.environ.get("GITHUB_EVENT_NAME") != "workflow_dispatch":
        raise SystemExit("release verification requires manual dispatch on main")
    token = os.environ["GITHUB_TOKEN"]
    base = f"https://api.github.com/repos/{repo}/actions"
    headers = {"Authorization": "Bearer " + token, "Accept": "application/vnd.github+json",
               "X-GitHub-Api-Version": "2022-11-28"}
    def get(path):
        with urlopen(Request(base + path, headers=headers), timeout=30) as response:
            return json.load(response)
    query = urlencode({"head_sha": sha, "branch": "main", "per_page": 100})
    end = time.monotonic() + args.timeout_seconds
    while True:
        response = get(f"/workflows/{WORKFLOW_ID}/runs?{query}")
        if response.get("total_count", 0) > len(response["workflow_runs"]):
            raise SystemExit("too many verification runs to inspect completely")
        runs = [r for r in response["workflow_runs"] if eligible(r, repo, sha)]
        for run in runs:
            if run.get("status") != "completed" or run.get("conclusion") != "success":
                continue
            result = get(f"/runs/{run['id']}/jobs?filter=latest&per_page=100")
            if result.get("total_count") != len(result["jobs"]):
                raise SystemExit("incomplete verification job response")
            if verified(run, result["jobs"], repo, sha):
                print(f"Verified main SHA {sha} in trusted workflow run {run['id']} (all four shards + coverage + analyzer + final gate).")
                with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
                    summary.write(f"Exact main verification: [run {run['id']}](https://github.com/{repo}/actions/runs/{run['id']}) for `{sha}`\n")
                return
        if time.monotonic() >= end:
            raise SystemExit("No successful exact-main verification with all required jobs. Release blocked; rerun the exact-main verification rather than bypassing it.")
        print("Waiting for the exact-main Flutter verification...", flush=True)
        time.sleep(30)


if __name__ == "__main__":
    main()
