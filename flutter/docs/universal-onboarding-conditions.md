# Optional conditions in Tabs Lab

In the Android Lab universal account flow, choose tracking goals, then optionally
add diagnosed or suspected conditions, then tell Bandit about yourself. The
screen neither diagnoses nor checks reported conditions. It does not request
medication data, call an AI model, or contact a vendor during search.

- Search matches condition labels and familiar alternative names; it works
  offline and allows a custom name. It shows a short list by default, limits
  search results, and only builds visible rows. Selecting a search result makes
  a draft; Continue saves it to the same profile list that Settings reads.
- Skip leaves existing conditions alone. No condition is preselected for a new
  account. Existing local profile entries are retained in the selection if the
  same account returns. The existing owner-fenced onboarding outbox may sync
  confirmed selections at completion, and its existing conflict policy leaves
  non-empty, differing server profile values intact. Explicit later edits can
  be made from the profile.
- External condition names and aliases come from the U.S. National Library of
  Medicine's MedlinePlus.gov Health Topics, in addition to the existing Tabs
  condition labels. The in-app search footer credits MedlinePlus.gov. No
  summaries, images, diagnoses or treatment guidance are bundled.

To reproduce the UI screenshots in a development checkout, run from `flutter/`:

```sh
ONBOARDING_CAPTURE_OUT="$PWD/build/onboarding-preview" flutter test \
  --dart-define=TABS_UNIVERSAL_ONBOARDING=true \
  test/universal_onboarding_actual_capture_test.dart
```

The capture harness drives the real AppFlow with a synthetic account, fake
verification and disconnected health source. It does not prove live provider
authorization, account provisioning, or billing. No Play upload runs here.
