# Task 47: decode bounds for small images (PR #447, finding 10)

## Verification status

- **`flutter analyze`: not run. `flutter test`: not run.** Both commands need
  an approval this session does not have. There are no pass counts to report,
  and both must pass before merge.
- Checked by reading only: imports, constructor arguments, and existing tests
  that cast `image.image` to `AssetImage`. `git diff --check` is clean.
- The branch contains everything in the local `origin/main` ref (not fetched
  during this review).
- Not committed and no PR opened; that is left to the pipeline.

Suites to run first: `welcome_screen_test`, `image_decode_bounds_test`,
`coach_mascot_bandit_test`, `coach_mascot_idle_test`, `ios_surface_truth_test`,
`onboarding_flow3_capture_test`, `setup_loading_first_frame_test`,
`gem_store_test`.

## Approach

`lib/src/widgets/image_decode_bounds.dart` adds `imageDecodeExtent(dp)`, which
returns 3x the drawn size. Layout sizes and fits are unchanged. Art that is not
square is bounded on one axis so its aspect is kept. Where an asset is drawn at
several nearby sizes, the sites share one bound and so one cached copy.

Resampling differs slightly from drawing the full-size source, so output should
look the same but is not guaranteed pixel-identical. No before/after captures
were made.

## Sites bounded

Decoded sizes are calculated (width x height x 4 bytes), not measured.

| Site (under `lib/src/features/`) | Source | Drawn (dp) | Bound (px) | Decoded, before to after |
|---|---|---|---|---|
| `onboarding/welcome_screen.dart`, 3 avatars | 1024x1024 | 58 circle | 174x174 | 12 MiB to 0.35 MiB total |
| `auth/login_screen.dart`, Google logo | 1024x1024 | 20 | 66x66 | 4 MiB to 17 KiB |
| `settings/settings_screen.dart`, Google logo, 3 sites | 1024x1024 | 20-22 | 66x66 | shares the copy above |
| `onboarding/gems_onboarding_screen.dart`, cheering Bandit | 1467x1639 | 140 box | height 420 | 9.2 MiB to 0.6 MiB |
| `onboarding/profile_setup_screen.dart`, cheering Bandit | same | 110 box | height 420 | shares the copy above |
| `onboarding/post_onboarding_notification_card.dart`, cheering Bandit | same | 120 box | height 420 | shares the copy above |
| `home/chests_sheet.dart`, chest sprites | about 596x477 | 52 box | width 156 | 1.1 MiB to 76 KiB each |
| `connections/connections_screen.dart`, Health Connect logo | 192x192 | 28 | 84x84 | 144 KiB to 28 KiB |
| `heart/heart_screen.dart`, Health Connect logo | same | 24 | 84x84 | shares the copy above |
| `settings/connected_apps_tiles.dart`, AI app logos | 192x192 | 34 | 102x102 | 144 KiB to 41 KiB each |
| `tools/coach_mascot.dart`, avatar up to 36 dp | 256x256 | 20-36 | 108x108 | 256 KiB to 46 KiB per pose |
| `tools/coach_mascot.dart`, figure up to 96 dp | 438x512 | 54-96 | height 288 | 876 KiB to 277 KiB per pose |
| `onboarding/walkthrough/walkthrough_overlay.dart`, coach card | 438x512 | 48 wide | height 288 | shares the copy above |
| `settings/settings_screen.dart`, stored image preview | user file | dialog width | 3x screen width | depends on the file |

Already bounded before this task: the splash logo, `widgets/user_avatar.dart`,
and the avatar picker in `settings_screen.dart`.

## Same class, not fixed

These are drawn well below their source size but still decode in full.

1. **Gem Store cards** (`home/gem_store_screen.dart`, through
   `home/layered_bandit_view.dart`). This is probably the largest remaining
   case. Each card in the two-column grid stacks four or five full-frame
   layers; the documented reading frame is 832x992, about 3.1 MiB per layer.
   The hero preview above the grid uses the same assets at 250 dp and needs
   almost the full size. Tapping a card currently swaps the hero to a layer the
   card has already decoded. With a smaller card copy, the hero would have to
   decode again and could flash blank. A fix needs `gaplessPlayback` or a
   hero precache, plus a visual check.
2. **Tabs note logo** (`ic_tabs_note.png`, 512x512, 1 MiB). Unbounded at 28 dp
   in `auth/auth_top_logo_header.dart`, `onboarding/onboarding_header.dart` and
   `onboarding/welcome_screen.dart`; at 32 dp in
   `home/guided_migraine_flow.dart`; at 18 dp in
   `home/today_summary_card.dart`; and at 110 dp in
   `onboarding/setup_loading_screen.dart`. `_precacheOpeningLogo` in
   `main.dart` decodes the full-size copy at launch and these sites reuse it.
   Bounding them alone would add a second copy and lose the warm first paint.
   The precache is the thing to fix: it warms the unbounded image, while the
   splash requests a bounded one, so it does not warm the splash's own entry.
   That is a startup change, so it is left for a separate decision.
3. **Wrapped tile icons** (`wrapped/wrapped_card_view.dart`, 400x400, drawn at
   90 canvas units). Most share a copy with the 300-unit topic icons, and the
   screen precaches these exact providers. The tile-only `heart_tile` and
   `moon_tile` are about 0.6 MiB each.

## Left unbounded on purpose

- Drawn near or above source resolution at 3x: `bandit_premium_gate.dart`,
  the 150 dp walkthrough figure, and the Home Bandit poster and animations
  (282 dp slot, 832x992).
- Little to gain: gem icon (138x120, about 65 KiB, one shared copy) and health
  provider logos (144x144, drawn at 36-38 dp).
- `home/streak_share_card.dart` draws the cheering Bandit 724 px tall for a
  shared image.
- `tools/body_info_screen.dart` figure and zone masks (560x1120) are large
  panel art, and the base and masks must stay aligned.
- `tools/labs_ai_flow.dart` source pages can be zoomed 6x.

## Tests

- `welcome_screen_test.dart` pins all three avatars at 174x174, with the drawn
  size still 46x46 inside the ring and the fit still `cover`.
- `image_decode_bounds_test.dart` (new) pins the helper, the shared bounds,
  cheering Bandit on two of its three screens, the coach mascot sizes and the
  AI logos. The login, settings, Heart, connections, chest and walkthrough
  sites have no decode-bound test of their own.
- `test_helpers.dart` gains `imageAssetName`, which looks through
  `ResizeImage`. Three existing tests now use it, and the onboarding capture
  test precaches the bounded image.

No biometric or health-data logic was touched.
