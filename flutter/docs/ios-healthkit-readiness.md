# iOS and HealthKit readiness

This record does not enroll, sign, or publish Tabs. It separates source and
unsigned compilation from device and distribution readiness.

## Already present

- Production bundle ID `com.notel.notel`; Lab bundle ID
  `com.notel.notel.playground.flutter`.
- Runner source entitlements for HealthKit and its background delivery.
- Read-only HealthKit purpose string and no write purpose string.
- Native Swift bridge, shared Flutter service, separate Apple SDNN path, and
  synthetic bridge/availability/score/observer tests.
- Existing macOS unsigned compile workflow and branch-scoped no-upload proof.
  Passing compilation does not validate a real permission sheet, actual
  medical or fitness values, background delivery, or a signed archive.

## Authorized work after account setup is requested

1. Confirm the Apple Team and register each intended bundle ID. Configure the
   capabilities actually used (HealthKit/background delivery, push notifications
   and Sign in with Apple as applicable); use the matching signing profiles.
2. Confirm existing Firebase Apple app registrations and obtain the original
   iOS configuration files for production/Lab if missing. The repository
   currently ships only placement instructions, not those files. Do not copy
   Android or another flavor's configuration. Verify push/App Check/auth with
   the intended configuration and environment instead of bypassing them.
3. On a signed physical iPhone and test account, verify: supported health
   device status; share now, skip, revoke and reconnect; no-data/partial grants;
   repeat import without duplicates; correct Apple SDNN semantics; real data
   in the Tabs surfaces intended to use it; and same-account sign-out/sign-in,
   while a different account sees none of the first account's data.
4. Test observer/background delivery and notifications separately on physical
   hardware. An unsigned runner cannot establish these outcomes.
5. Verify private beta policy, disclosures, capabilities, signing and store
   copy; use TestFlight only when authorized. App Store distribution needs
   separate approval.

Quick Log speech recognition is Android-only today, so do not request or
advertise microphone dictation on iOS until that feature is implemented.
Android Play and Wear releases are independent and are not touched by
this iOS proof.
