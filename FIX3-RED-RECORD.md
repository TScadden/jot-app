# Battery fix3 B1a RED record

Tested head `2cfd3699a4bb8bb5988c95c6454f40cbd6092289` on Windows in Mountain Standard Time.

Run from `app/flutter`:

```powershell
flutter test test/energy_battery_isolation_test.dart
```

Flutter exited with code 1. Three tests failed and one passed.

| Test | Result | Observation |
| --- | --- | --- |
| h1 clear during in-flight persist cannot resurrect | RED | Foreground clear completed while the background write was held. After release, the cold store found the pending date's summary and the disk contained owner A's data. |
| h2 same-generation writes lose nothing | RED | Both mutations completed after overlapping on the same persisted generation. The cold store found D2 and was missing D1. D2's delayed full-blob write overwrote D1's update. |
| h3 empty-key-warmed writer cannot create after clear | RED | Both instances warmed with the battery key absent. After clear, the stale writer produced a summary and owner A data on disk. The current persist path treats a missing key and a loaded generation of zero as a first write at generation 1. |
| h4 rejected-session capture cannot rebind the old owner | Unexpected PASS | The background session loaded an existing owner A blob before clear. Both post-clear capture attempts left the cold store and disk free of A's data. On this head, the first attempt sees the missing key with a positive loaded generation and calls `_reset(null)`. The second attempt obtains a stamp with no owner and is rejected. The test was committed as run. |

## Battery fix3 B1b RED record

Tested head `52fe019406c155c163cb17b439adba44e756d7fc` with the B1b tests on Windows in Mountain Standard Time.

Run from `app/flutter`:

```powershell
flutter test test/energy_battery_isolation_test.dart
```

Flutter exited with code 1. Six tests failed and three passed. All four B1a outcomes matched the previous run.

| Test | Result | Observation |
| --- | --- | --- |
| h1 clear during in-flight persist cannot resurrect | RED | A late persist restored the cleared owner's summary and data. |
| h2 same-generation writes lose nothing | RED | The cold store found D2 and was missing D1 after the delayed full-blob write. |
| h3 empty-key-warmed writer cannot create after clear | RED | The stale writer created a summary and owner data after clear. |
| h4 rejected-session capture cannot rebind the old owner | Unexpected PASS (matches B1a) | Both post-clear captures left the cold store and disk free of the old owner's data. |
| h5 first finalization wins across instances | RED | The cold summary held set TWO's start of 90%, no hold, and B0 of 60. The merge picked the later computed summary over set ONE's 75%, overnight-HR hold, and B0 of 50. |
| h6 same-date late samples from two instances both survive | RED | The cold summary had zero high minutes, two peak minutes, and 4 EU from Y alone. The union should give two high minutes, six peak minutes, and 14 EU. The merge selected Y's summary and sample list. |
| h7a seed-then-walk serves the walked summary | RED | The walker had warmed before the seed landed. The merge excluded its live walk because the date had a closed aggregate on disk. The cold store served the 20-EU aggregate, with null starts from both `readSummary` and `morningStartFor`. |
| h7b walk-then-seed preserves the walked summary | Unexpected PASS | The stale seeder attempted to write a same-date aggregate with a later computation time. When both sides have closed summaries, the merge gives the walked summary priority over an aggregate. The cold store retained the 75% start and 2 EU. |
| h8 repeated capture preserves landed morning inputs | Unexpected PASS | The first finalized walk survived the stale repeat's live write. The identical morning score was present in the previous day's feature labels. The cold store served the 75% start, overnight-HR hold, 2 EU, and score 49 with three legs. |

The B1b assertions were kept as run.

## B2 rebase verification

Rebased `crew/energy-battery-fix3` from `47198c575963d6ba17695ec0a92327614a8d1f89` onto `origin/main` at `bbfe9445e1d4e8d9ac17f2afd88ae8c210d7e04a`. The Home conflicts preserved main's Daily Score pending and provisional display alongside the battery stack. The capture conflict preserved main's today-only partial-score path and post-capture sync, with battery processing after the score-write phase.

Ran the full isolation suite in Windows Mountain Standard Time with `TZ=America/Denver`, and with `TEMP` and `TMP` pointed at the repo's `tmp` directory. The first rebase run at `7a4822d68390d567842c4dd2f0c4c7477ab317fe` exited 1 with **6 RED / 3 PASS**. h1, h2, h3, h5, h6, and h7a failed. h4, h7b, and h8 passed.

After folding the removal of the duplicated capture-sync call into the conflict resolution, ran the full isolation suite again at `d25b6c24cea6388b6813ab74fd2161ded9c42d37`. The same six tests failed and the same three passed, with exit 1. The isolation test file and the battery store both match the B1 head. The h1 fixture issue and the reason B2 stopped are recorded in [FIX3-B2-RECORD.md](FIX3-B2-RECORD.md).
