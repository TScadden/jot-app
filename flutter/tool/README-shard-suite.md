# Local Flutter suite sharding

Run from the repository root with Python 3.9 or later and Flutter on `PATH`.
Use a fresh output directory for each run. The path is relative to your
current directory.

```powershell
$env:TZ = "America/Denver"
python flutter/tool/shard_suite.py --out-dir evidence/full --shards 4
```

```sh
TZ=America/Denver python3 flutter/tool/shard_suite.py --out-dir evidence/full --shards 4
```

The runner passes through the caller's environment, including `TZ`, `TEMP`
and `TMP`. On Windows, Dart's local-time behavior also depends on the host's
configured time zone.

## Partition and execution

The runner finds every `*_test.dart` recursively under `flutter/test`. It
sorts package-relative paths lexicographically using forward slashes and
deals them round-robin to shards 1 through N. The default is four shards.
Choose between one shard and the number of files.

Each shard gets a temporary copy of the Flutter package so concurrent
invocations have separate asset bundles, compiler caches and package
metadata. Each worker runs `flutter pub get` and then
`flutter test --machine --no-pub --concurrency=1 <its files>`. Dependency
resolution has a separate log so the raw machine stream stays parseable.
One tester slot per shard limits contention on a shared host. The runner
launches at most N Flutter commands concurrently. It allows 9,000 seconds
(150 minutes) per shard, including setup. Override with
`--timeout-seconds SECONDS`. On timeout the runner terminates the process
tree and records the timeout as a reconciliation failure.

Specify distinct package-relative paths after `--files` for an explicit
subset. Omit that option for gate runs.

```sh
python3 flutter/tool/shard_suite.py --shards 2 --out-dir evidence/subset \
  --files test/app_check_test.dart test/weather_cache_test.dart
```

## Reconciliation

Keep `run.json` and the raw `shard-<i>.json` files together. The receipt
records the file assignment, working directories, process exits and
runner failures. Each shard also has dependency and stderr logs. To replay
the merge, use the same count and subset flags on the same checkout and OS.

```sh
python3 flutter/tool/shard_suite.py merge --out-dir evidence/full --shards 4
```

- The receipt must match the freshly enumerated plan. Missing or extra shard
  reports, invalid JSON or event records, and missing or nonterminal
  `done` events fail reconciliation. Each stream needs exactly one terminal
  `done` with a boolean `success`. Arrays of events and Flutter's
  `test.startedProcess` notices are supported.
- Suites are counted by normalized package-relative path. Every enumerated
  file must occur exactly once on its assigned shard. Each suite must have
  completed test events, and each `testStart` must match one `testDone`.
- Every `testDone` contributes one count to `success`, `failure` or
  `error` according to its `result`, including hidden loader and lifecycle
  events. `skipped` counts the reporter's independent boolean flag, so it
  can overlap with the result totals. The runner prints per-shard subtotals
  and one merged tally, and writes the per-file counts to `tally.json`
  when reconciliation succeeds.
- A completed Flutter process must report exit 0 with `done.success=true`
  or exit 1 with `done.success=false`. The latter is a reported test result.
  A timeout, launch failure, or exit/report mismatch fails reconciliation.
  Overall `done.success` is true only when every shard reports true.

Exit 0 means all reconciled shards passed. Exit 1 means the complete run
reported test failures. Exit 2 means the summary starts with
`RECONCILIATION FAILED` and gives the reason before any coverage information.

TEMP CI remains the suite of record. This runner is for local fallback
and re-proof runs.
