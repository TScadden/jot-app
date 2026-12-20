# Universal onboarding release acceptance

No production or Wear publication. Google Play Internal and Closed devices are both Android; native iPhone verification is a separate deliverable and does not imply iOS distribution.

## Onboarding
- Fresh sign-up opens real authentication. Declining terms or backing out does not call registration, OAuth sign-up, or verification-email send. Existing login and legacy resume remain usable. Returning account/device paths must not get trapped behind sign-up.
- Verify only if required, keep profile editable, encourage 50–100 words without a hard cap/minimum, collect health and notifications only if granted, and keep Bandit consent independent.
- On either phone show the same source list and Skip. A listed unavailable pair explains the vendor restriction and offers the normal manual-log path. No native read or sensor value leaves device as proof, no addon channel posts health data.

## Read actual records on dedicated test devices
For each supported pairing, source must be visible in the OS health hub. Use non-personal test records where provisioned. Test initial import of at least one available metric, refresh, revoke, access partial/granted but empty, no consent, account switch, stale data, and multiple writers. Permission success is not success importing a record.
- Apple Health / Apple Watch on iPhone; Health Connect on Android.
- Oura through the platform hub on iPhone and Android.
- Fitbit through Google Health to Apple Health on iPhone; Pixel Watch/Fitbit through Google Health to Health Connect on Android. Pixel Watch cannot pair with iPhone.
- Garmin through Apple Health or Health Connect on Android 14+. Verify a foreground Garmin sync first.
- Supported Galaxy Watch through Samsung Health and Health Connect on Android. No iPhone import promise.

Do not infer vendor-only scores or metrics not exported by the vendor. Record the observed metric and date window and whether it is cached/fresh; do not record personal measurements. Synthetic CI validates app logic, not a vendor's write path.

## Follow the same imported metric through the app
- Home rings / Weekly Snapshot: actual metric and day appear, no blank-to-zero, and calorie categories are not interchanged without labeling.
- Battery: use its existing input/coverage requirements; missing components are not eligibility. Check a qualifying fixture and an incomplete fixture.
- Reports and Bandit: display and describe supported imported values using the correct units and HRV method (SDNN is not RMSSD); Bandit consumes only consented data. Check provider overlap for duplicate-count prevention without guessing observation identity.
- Before Play: verify full Flutter and Android identity/signature gates, check exact current track baselines and safe version codes. Preserve each track's separately authorized feature set. Record real-device checks and any remaining gaps before release. Confirm upload commits for both named phone tracks, no production/Wear.
