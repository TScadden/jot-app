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
