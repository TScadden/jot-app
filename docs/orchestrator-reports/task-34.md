# Tabs Flutter optimization proposal

28 December 2026 · jot-app main and orch/task-34 at 2ea96d77 · report only

**Start with Energy Battery and offline history.** The December Tools kill is incident context supplied by the team. I did not reproduce the kill or attribute it to a current call site. Four caches have moved to encrypted files, but several other paths still send growing collections through one secure-storage value. Shifting a large JSON string to disk alone leaves the cost of constructing it.

## Scope and verification

Paths are relative to flutter/. D/ means lib/src/data/ and F/ means lib/src/features/. Line numbers refer to the revision above. This static review covers writers, retention, requests and rendering. The estimates model the cited operations and require independent review. “Unbounded” means no aggregate limit found at that layer. Upstream limits, actual cardinality and device pressure remain unknown. Gains below are estimates of work avoided. Effort is approximate engineering time including tests. No device trace, production payload, server audit, AAB, signing, distribution or deployment was used.

- flutter analyze passed with **No issues found** in 46.7 s (prior worktree log with dependency resolution). The SDK was at /home/orchestrator/flutter-sdk/bin/flutter.
- `flutter test --no-pub -r expanded test/encrypted_file_cache*_test.dart` passed all 68 tests in the existing worktree test log (runner displayed 01:13). This was a targeted non-release run. I also reran `flutter analyze --no-pub` using the absolute SDK path. It reported no issues in 18.9 s (19.914 s wall).

## P0 · Remaining large writes and data integrity

### 1. Split secure-storage histories by owner and date

The following production writers encode the entire indicated collection. The first line references identify storage wiring, the rest identify the payload. No total byte budget was evident in these writers.

| Evidence | Exposure |
|---|---|
| D/weekly_automation.dart:315–326 and D/weekly_report.dart:534–542,564–580 | Weekly archive upsert reads all records, replaces one week, sorts and writes every week in one secure value. Partition by week and retain an ordered index. |
| D/energy_battery_store.dart:266–270,847–889,1095–1137 | One secure value contains daily and live maps, features, overrides and raw time/BPM pairs across dates. Merging a date can retain previous samples. Worker computation does not bound the final value. |
| D/offline_sync.dart:75–76,228–231,344–354,507–508 and D/tabs_backend.dart:865–869 | Pull completion starts snapshot saving. Entries, categories, profile, notes and habits share a blob. Profile copying also round-trips JSON. |
| D/run_store.dart:256–281,338,590–599 and D/workout_sync_store.dart:415,838,1109–1117 | Runs keyed by ID and workout links plus live summaries. Per-route and split limits on decoding do not limit run count. |
| D/water_store.dart:95,345–360,621–627,668–674,707–713,817 and D/migraine_attack_store.dart:250,510–518 | Water sorts and encodes retained entries and goals. Targeted removals and reminder pruning are distinct from a total history cap. Migraine writes the attack list and active ID. |
| D/knowledge_documents.dart:162,380–386,421–423,453 and F/tools/food_screen.dart:478–504,575–587,777,856,887 | Extracted texts and status sets share one record. Food writes every result including reasoning. Taking 20 keys for display leaves the writer unrestricted. |
| F/tools/tips_tricks_screen.dart:59,91–112, D/settings_store.dart:204,740, D/chest_service.dart:459,562 | Whole topics, answers, deleted counter IDs and known chest IDs. Verify real domain limits before sizing these migrations. |

Quick Log also needs a payload budget. D/quick_log_cache.dart:75,218–241,279,384–417 accepts the supplied categories and suggestions, compares rows by encoding both sides and saves both lists together, including free text. No local byte ceiling is visible here. Check upstream suggestion limits before assuming history-sized input. Use field equality and keep a bounded display cache separate from pending edits. For N equal rows reaching the comparator, this could avoid 2N JSON encodes even when no save follows. **Risk** medium if equality misses a field. **Effort** 1–2 days with round-trip tests.

Move raw samples and historical rows to encrypted partitions, keep only small manifests and credentials in secure storage, and load ranges. Separate regenerable text from irreplaceable user input. For legacy reads, migrate incrementally where possible and verify counts before switching. Test interrupted migration, account changes, low disk and oversized legacy single values, which may already be too large to read safely.

**Estimated gain** · A one-day edit could rewrite one day plus metadata instead of all retained days. For equally sized days the data portion falls toward 1/N. **Risk** high, especially data loss and cross-account reads. **Effort** 2–4 weeks for shared storage and first two stores, then 2–5 days per store.

### 2. Make pending writes durable per operation

D/log_entry_outbox.dart:132,621,642–654 includes records, watch receipts and quarantined rows. D/medication_change_event_outbox.dart:89,360–368, D/daily_score_sync.dart:368–386,691–699 and D/offline_sync.dart:75–76,228–231,764–772 serialize queues together. A sustained offline backlog can grow even if successful delivery usually drains it. Separately, D/offline_sync.dart:907,936–944,977–980 prunes the completion journal at 21 days.

The Wear queue has a different risk. android/wear/src/main/kotlin/com/notel/notel/WatchNoteDelivery.kt:24–37 saves one SharedPreferences value per note but loads and sorts the entire pending set. The phone inbox in plugins/wear_bridge/android/src/main/kotlin/com/notel/notel/playground/flutter/wear_bridge/WatchNoteInbox.kt:16–30 scans all values and keeps empty receipts per ID. Bound scan batches and compact receipts only after a safe replay horizon. android/wear/src/main/kotlin/com/notel/notel/WatchSummaryStore.kt:44 overwrites a single summary.

Use transactional encrypted rows with stable operation IDs. Separate receipts and quarantine, compact acknowledged operations under a replay policy and surface disk pressure. Never evict unsent changes to satisfy a cache quota.

**Estimated gain** · Appending N similarly sized pending items with a save after each could move from N(N+1)/2 serialized item instances to roughly N plus indexes. **Risk** high, duplicate or lost mutations and reordered acknowledgments. **Effort** 1–2 weeks.

### 3. Bound history serialization before encryption

| Encrypted file client | What still materializes |
|---|---|
| D/health_history_store.dart:910–946,2064–2098,2109–2121,2145–2150,3457–3470 | Copies days and spike lists, sorts and encodes all dates and score metadata. At 90 or more dates encoding already uses compute. The digest helper separately encodes its supplied rows. Even a range query sorts keys. |
| D/home_data_cache.dart:79–99,284–305,483 | Whole Home snapshot. Seven-day streak and counter freshness checks are age limits. |
| D/heart_data_cache.dart:40–60,204,318,328–340 | One selected date’s sample list on disk. The in-memory map holds multiple dates. |
| D/labs_offline_cache.dart:16–20,40–41,64–69,89–126 | Reads the entries together, re-encodes during eviction and writes one value. Limits are 32 entries and 512 KiB. Transient input can exceed them. If only the oversized inventory remains the save returns without writing. |

D/migration_bundle.dart:120–146,253,469–493 also adapts the large store. D/encrypted_file_cache.dart:189–200,988–1019,1136–1170 sets 256 KiB chunks, a 512 KiB isolate threshold and a **32 MiB per-value ceiling**. Chunking occurs after the caller has produced a string. The ceiling can reject writes and does not constrain the source map. Preserve owner and write fences when replacing history with date shards, incremental digests and a bounded recent index. Instrument rejected saves before rollout.

The cost can repeat inside a single capture. D/health_history_sync.dart:2574–2597 awaits a merge per clean spike day. D/health_history_store.dart:2855–2866 submits a snapshot even for identical nonempty inputs. For 31 such days this could mean 31 snapshot submissions, not necessarily 31 physical commits. Checkpoint a small day journal before marking coverage and compact in batches.

**Estimated gain** · A single changed month could avoid encoding other months and their events. Labs eviction could use cached byte counts and one final encode. **Risk** high, partial commits or stale background adoption. **Effort** 1–2 weeks for history, 1–2 days for Labs.

### 4. Address whole network documents and media too

F/tools/blood_pressure_tool_screen.dart:814,1176 limits a CSV preview/input path but posts the next manual log collection. F/tools/notes_screen.dart:538, F/tools/reminders_screen.dart:939 and F/tools/health_coach_screen.dart:4197,4290,4385,4468 send serialized lists for profile updates. F/wrapped/wrapped_viewer.dart:189–202 writes response bytes together. F/wrapped/wrapped_video_store.dart:85–105,137–158,166–180,250–257 supports owner/year files, byte and file saves and deletion. No aggregate quota is evident there.

F/tools/key_metrics_screen.dart:855–893,924–930 builds the entire all-time date list and CSV before platform handoff, including a whole temporary file write on iOS. Stream export rows through a bounded buffer. D/weekly_production.dart:287–294 writes each named PDF to app documents in one call. Distinct names can accumulate without a quota in this helper. Inventory and expose deletion of saved copies separately from temporary shares such as F/home/streak_share_card.dart:211 and F/badges/badge_share_card.dart:233. A streaming CSV could reduce output buffering to one block, leaving input maps resident. Budget another 2–4 days and test cancellation and user-owned file retention.

Use versioned row mutations with reconciliation. Stream large media to a checked temporary file with byte and free-space limits, then commit via the file path. Preserve intended offline access and explicit deletion.

**Estimated gain** · One edit could transfer a row plus revision. Streaming could avoid one video-sized response buffer. **Risk** high for conflicts, moderate for failed downloads. **Effort** 1–3 weeks with backend support, 2–4 days for media.

## P1 · Recurring work

### 5. Shorten the path to Home

lib/main.dart:176–179,195–255,292–348,368–414 reads identity, joins a bootstrap batch and precaches the logo before runApp. D/session_store.dart:143–147 reads secure storage. D/bootstrap_batch.dart:14–31 overlaps Firebase/App Check with warming. The warm group includes Home, Quick Log, offline data, journals, outboxes, workouts, coverage and runs, plus signed-in Heart and history. No explicit application database open appeared in this path. F/home/home_screen.dart:754–759,791–825 starts membership and Wrapped work and consumes cached Home and history state.

Measure the critical branch. Keep identity, consent, day boundary, visible settings and a compact Home seed ready. Lazy-load runs and Heart with shared futures. Gate consumers and background writers on owner-validated hydration. Defer secondary Home work until visible.

**Estimated gain** · Two fewer warm calls on eligible launches initially. Wall savings could be zero if another parallel branch dominates. **Risk** medium, stale first paint or premature writes. **Effort** 3–5 days.

### 6. Remove avoidable full pulls and stale token entries

D/tabs_backend.dart:236–253,262–267,318–331,394–408,806–834,847–884,907–923 uses a five-minute cache and in-flight sharing keyed by base URL, generation and token. GET /api/sync/pull has no cursor here. Epoch movement permits three reissues after the initial call. The caller can time out at 20 seconds while a generation-bound network request has a 120-second timeout. Successful completion caches under the current key. A rotation elsewhere can miss a prior token’s cached body or in-flight request. Expired entries fail freshness checks without removal in this lookup.

D/tabs_backend.dart:628–661,687,724–729 already single-flights refresh by generation, checks identity before one replay and supports retry holds including a 30-second fallback. D/foreground_log_retry.dart:18–19,54–85 doubles pending foreground retry delays from 15 seconds to two minutes. Keep these controls. Test rotation before, during and after a pull and count actual GETs. Reuse only across verified same-principal rotations with identical authorization scope, prune obsolete keys and preserve mutation fences. Move large response decoding (D/tabs_backend.dart:4226–4249) to a worker above a measured threshold and coalesce snapshot saves after acceptance.

**Estimated gain** · Up to one full GET and decode per avoided miss. Small responses may cost more to dispatch. **Risk** high, stale permissions or cross-session reuse. **Effort** 4–7 days.

### 7. Sync changed dates and track acknowledgments

D/daily_biometrics_sync.dart:138–154,187–188,447–450,590–627,644–654 reads all rows for ordinary runs, prioritizes newest, then groups up to 50 rows with a 900 KiB sizing budget. Repair selects specific rows. Successful sends trigger gap filling from D/tabs_backend.dart:3783–3793, a GET without a client date predicate. Failed bulk work can leave landed rows eligible for resend.

Add per-date dirty revisions, acknowledgments, tombstones and a server change cursor. Keep priority, periodic reconciliation and explicit repair. Log byte counts and status classes only.

**Estimated gain** · With 365 rows, successful priority and no byte splits, nine batch calls could become one for a single dirty day. Actual HTTP count depends on retries and fallback. **Risk** high, missed late corrections. **Effort** 2–3 weeks across client and server.

### 8. Bound Health Connect work without accepting zeros

D/health_history_sync.dart:1613–1639,2073–2123,2210–2217 uses the gap plus two days with a 31-day floor before scoping. Full resting HR and calories windows reach 180 days, sleep 90, spike windows 180 before completion and 31 after. A timed-out 180-day calories call can add six 31-day-or-smaller attempts. Spike counts and summaries share a walk window. These are candidate ranges, not a fixed number of native calls.

plugins/health_connect_bridge/android/src/main/kotlin/com/notel/notel/playground/flutter/health_connect_bridge/HealthConnectBridgePlugin.kt:1012–1038 uses six-hour slices for this HR reader, follows page tokens, accumulates records and checks a deadline and 200-page limit per chunk. Lines 1219–1239 show a separate 250-record page configuration. A normal 24-hour day through the six-hour path means four slices before pagination. Do not multiply this by all capture days without tracing which reader ran.

D/health_history_sync.dart:196,295,341,1400–1411 defines a 30-minute app-open interval, four-minute spike budget and six-minute ordinary pass deadline. The score path starts with the best-effort budget exhausted. These are scheduling controls, not measured runtimes or additive costs. Lines 2458–2469,2499–2510,2533–2543,2644–2659 record failed days but can salvage nonempty partial today samples as incomplete and persist clean day series for reuse. Include the repeated snapshot submissions in finding 3 when timing full passes.

**P0 correctness gate before optimization** · A zero read is failure. D/health_connect_service.dart:2909–2919 rejects nonpositive HR buckets. D/health_history_store.dart:300–312,343–354,375–393 filters several readings but explicitly admits zero spike counts and minutes over thresholds. These derived fields do not establish that raw zeros reach storage. The more direct retry risk is D/health_history_sync.dart:1554–1573,1681–1696. A clean scalar window can call markRead even when no sanitized value survives. The receivedData flag controls import time, while the read timestamp is supplied independently. D/health_history_store.dart:2862 even returns true for empty input. D/health_connect_service.dart:2849–2853 also distinguishes a clean empty HR transport result. An empty response and a numeric zero are distinct. Test a zero-only date inside a mixed window and require per-date valid evidence before advancing coverage. Whether a particular provider actually suppresses retries this way remains unverified. A derived count alone cannot prove a successful source read. Test zero-only, empty, partial-page, timeout and revoked-grant paths. Preserve last good data, leave failed days due and never stamp success from zero. Distinguish computed summaries from source readings in fixtures.

Use coverage and a short overlap for clean days, checkpoint partial pages safely, and schedule occasional deep reconciliation. Count attempted days, pages, rows and elapsed time by leg.

**Estimated gain** · A validated three-day overlap could skip 28 candidate days per otherwise 31-day leg. Aggregated reads may still require the same number of calls. **Risk** high, missed edits or false coverage. **Effort** 1–2 weeks including failure fixtures.

### 9. Limit resident histories and chart work

- F/quicklog/history_screen.dart:589–620,1317,1438,1550 uses lazy separated lists but copies and sorts saved history or parses and sorts all pull entries. Page from an indexed local view and merge pending rows once per revision.
- D/labs_api.dart:161–184 parses, sorts and re-encodes the returned list. F/tools/labs_screen.dart:40,76–94 keeps the selected snapshot. The disk limit in finding 3 does not limit network parsing. Page summaries and fetch detail on demand.
- D/heart_data_cache.dart:110,204,318,430 retains date lists until clearing, with no per-insert eviction evident. D/heart_day_series_store.dart:78,94–110,190–210,521–532,620,667–676 already targets four resident days with protected entries and a 180-day disk horizon. D/heart_day_detail_store.dart:207,215–235,511–530,653–666,701–710 writes day JSON and an index with retention. Apply similar eviction to the separate date map.
- F/heart/heart_screen.dart:3460–3475,3526–3529 draws every supplied sample and compares list, date and clock format for repaint. Cache immutable geometry by revision and width. Preserve extrema, gaps and raw values for inspection.

**Estimated gain** · First-page work could scale with page size. At 400 pixels, two extrema per column would yield roughly 800 vertices for a continuous series before gap markers. **Risk** medium, hidden spikes or inconsistent ordering. **Effort** 5–10 days plus API pagination.

### 10. Right-size decoded assets

F/onboarding/welcome_screen.dart:70–102,243–264 draws three avatars at 58 logical pixels without a decode width. File headers for assets/images/onboarding_avatar_{man,woman1,woman2}.png show 1024 × 1024 each. Set a density-aware decode target and verify clipping and sharpness.

**Estimated gain** · At four bytes per pixel and 3× density, three full decodes model at 12 MiB versus about 0.35 MiB at 174² each. Actual allocation and simultaneous residency are unmeasured. **Risk** low, softness. **Effort** half a day.

## P2 · Storage, background work and package size

### 11. Budget remaining snapshots and diagnostics

F/tools/run_vector_basemap.dart:143–155,174–195,270–284 limits an individual map pack to 2 MiB. D/lean_test_session.dart:1005,1122–1124 and D/labs_gate_verdict_store.dart:45,66–68 write session and verdict JSON through secure storage. D/patterns_cache_session.dart:113–115 writes generation and owner metadata. These differ from growing archives.

Additional whole-value review, with no inference that every snapshot grows indefinitely:

- Secure storage includes D/hc_coverage_store.dart:45,437–451,488–491 (pruned marks), D/spike_capture_timing_store.dart:109,159–174 (30 days), D/workout_zone_cache.dart:39,55,101–105 (200 entries), D/coach_chat_metadata_store.dart:10–19,126–129 (180 rows), D/coach_memory_store.dart:72–73,115,443,527 (40 facts, 200 characters each) and D/friend_notification_surfacer.dart:301–307 (trimmed IDs).
- Other snapshot writers to include in byte telemetry are D/onboarding_store.dart:99,304–353 (context, goals and conditions), D/settings_store.dart:204,496–506,806–835 (report metrics and intake JSON), D/badge_store.dart:139,419, D/cosmetics_service.dart:128,450, D/gem_service.dart:252,538, D/streak_store.dart:68,870, D/today_summary.dart:852,948, D/today_plan_store.dart:58,225, D/correlation_insight_store.dart:45,225, D/pattern_surface_store.dart:35,198, D/onboarding_sync_outbox.dart:186,463, D/bandit_preference_store.dart:27,141, F/tools/tools_screen.dart:238–246,271 and D/report_generation_journal.dart:582,609. D/crash_breadcrumb_store.dart:85–89,110–145 rewrites a JSON file.
- D/widget_sync.dart:47–65,177–194 uses named SharedPreferences keys through HomeWidget with individual boolean or string saves. There is no history array in this helper. Distinguish these overwrites from the per-ID Wear records in finding 2.
- plugins/wear_bridge/android/src/main/kotlin/com/notel/notel/playground/flutter/wear_bridge/WatchNoteInbox.kt:16–30 commits one SharedPreferences string per ID, scans all values and retains empty completion markers. No expiry appears here. Compact only after a safe redelivery horizon.
- lib/main.dart:391,2135 enables diagnostics and triggers on open. D/device_diagnostics_upload.dart:33–57,74–105 serializes sends, normally throttles for two minutes and exempts capture triggers. D/tabs_backend.dart:3664–3673 posts the snapshot as JSON without a local byte check there. D/health_connect_service.dart:1041–1043 has an unguarded debugPrint for probe counts. Release emission volume and upload bytes are unknown.

Measure encoded lengths without contents, set per-value budgets, coalesce superseded capture updates, preserve terminal failures and gate noisy probes. Escalate any growing snapshot to P0.

**Estimated gain** · A burst of K replaceable snapshots could collapse to one latest upload plus terminal events. Inbox scans could drop expired receipts. **Risk** medium, lost diagnostics or duplicate notes. **Effort** 3–5 days.

### 12. Narrow timer rebuilds and coordinate background jobs

F/home/today_summary_card.dart:445,485–492,1218 calls card setState and refreshes a notification every 30 seconds during an active attack. F/tools/lean_test_screen.dart:152–182 ticks screen state every second and cancels both timers on disposal. D/lean_test_session.dart:74 specifies 30-second sampling. Isolate elapsed labels, schedule phase boundaries and pause nonessential ticks offscreen.

D/daily_score_background.dart:121,204–208,858–862,901–902 requests 30-minute work with a capture skip check. D/weekly_report_background.dart:297,322–325 requests hourly work. Coordinate eligible reads without delaying time-sensitive reminders. D/location_service.dart:35–44 uses a one-shot ten-second limit. F/tools/push_up_view_screen.dart:265–292,374 subscribes to frames and has cancellation and disposal paths. Lines 414–430 also tick every 500 ms, check ownership every fourth eligible tick when free and request camera shutdown after 1.5 seconds of silence during active counting. Preserve these safety checks. Test hidden tabs and interrupted startup before alleging leaks.

**Estimated gain** · Up to 60 screen-level invalidations per idle Lean minute could become small label updates. Requested intervals imply 48 and 24 nominal daily opportunities, with actual OS execution unknown. **Risk** medium, stale timers and missed notifications. **Effort** 2–4 days.

### 13. Verify package drivers and dead-code candidates

Local du -ah assets showed about 25 MiB allocated, including 12 MiB images, 6.3 MiB Bandit store, 3.1 MiB fonts and 2 MiB body assets. pubspec.yaml:248–261,271–329,355–363 declares multiple font families, PDF fonts, images, animated WebP and body resources. Native integration candidates include bridges, Sentry, Firebase, video, camera and PDF rendering (pubspec.yaml:97–107,161–177,195–216). F/wrapped/wrapped_video_player.dart:4 and F/tools/push_up_camera_source.dart:5 import video and camera respectively. Check actual library contributions against an existing size report before changes.

pubspec.yaml:38 declares cupertino_icons. Searching lib and test for CupertinoIcons and cupertino_icons returned no matches. Verify indirect font and icon references before removal. Analyzer success does not prove feature reachability. No other dead feature or redundant native library is established here. Check asset pins at pubspec.yaml:291–295 and visual regressions before recompression.

**Estimated gain** · A hypothetical 25% reduction in the 12 MiB image directory is about 3 MiB of source footprint. AAB savings and dead-code savings remain unknown. **Risk** low for verified unused declarations, medium for fonts and native features. **Effort** 1–3 days for attribution and asset trials.

## Reviewer checks

For each finding, verify the producer, caller and retention policy at the cited revision. Record the maximum input observed, compare the same workload before and after, and flag any estimate whose assumptions fail. Count snapshot submissions separately from completed writes, and candidate date ranges separately from native pages. Never record health content or tokens in these measurements.

Flag as unsupported any assertion of a reproduced OOM, a guaranteed duplicate GET on rotation, a proven sensor leak, a measured battery saving, an observed release log rate or a specific AAB reduction. The evidence establishes possible work and retention at the cited layers. Check actual call counts, bytes and device traces before assigning production impact. The inventory covers inspected application paths and does not certify third-party plugin internals.

## Recommended sequencing

1. Record baseline peak memory, largest value by store, rejected saves, first frame and usable Home on small and multi-year synthetic accounts. Exercise Tools, offline queues, zero reads, process death and account switches first.
2. Ship owner-fenced partitioning for Energy Battery and offline snapshots first, then remaining histories, durable queues, encrypted history shards and large document/media paths. Require restart parity and no unsent loss before retiring legacy data.
3. Measure cold and warm launches, rotation races and full versus incremental passes. Roll out lazy hydration, scoped sync and Health Connect overlap independently with fallback reconciliation.
4. Compare frame times during scroll, zoom and active timers, disk growth and background wake counts. Finish package attribution using existing artifacts. Accept improvements only after matched before/after runs with unchanged data correctness.
