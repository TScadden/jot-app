# healthkit_bridge

Local Flutter plugin carrying the Tabs health MethodChannel bridge on
iOS (`com.notel.notel.playground.flutter/health_connect`). It is the
iOS-only counterpart to `health_connect_bridge` (Android), modeled on
that plugin's structure: the app talks to both bridges through the one
Dart `HealthConnectService`
(`flutter/lib/src/data/health_connect_service.dart`) on the fixed
channel name, and each plugin's generated registrant serves that
channel on its own platform only. This plugin declares **only** the
iOS platform in its pubspec, so it never registers on Android and the
Android path stays byte-identical.

## Payload-contract rule

The Swift side must return the **same map payloads** the Kotlin
`HealthConnectBridgePlugin` returns for each method — same method
names, same argument shapes, same result shapes, same error
vocabulary — so the existing Dart parsers in `HealthConnectService`
are reused verbatim on both platforms. Never invent an iOS-only
payload shape; if a HealthKit type has no Android analogue (for
example SDNN vs RMSSD), that is a separate, deliberately typed series
decided in its own chunk, never a silent remapping onto the Android
shape.

## Current implementation

- Availability uses `HKHealthStore.isHealthDataAvailable()`. The Apple
  authorization sheet requests health **reads only**, with no write types.
  Successful completion does not prove that any metric was shared.
- Native reads cover heart/resting heart rate, steps, calories, sleep,
  exercise/workouts, blood pressure, oxygen saturation, respiratory rate,
  height/weight, and heart-rate variability. Apple HRV is SDNN; it is not
  reported as Android RMSSD. The same Flutter services normalize provider
  results into Tabs' existing health paths.
- Dart reports usable data only when it sees real samples. Apple does not
  reveal individual read authorizations; no permission list is synthesized.
  A provider check that returns nothing is not proof of a grant or denial.
- Background observer/delta delivery is implemented with the source
  entitlement, bounded Dart handling and owner-scoped app ingestion. The
  delivery setting records Tabs' request, not proof of system delivery.
  Check scheduling, permission changes and owner isolation on physical iOS.
- Android-only channel methods remain unimplemented on iOS.

See [iOS readiness and device verification](../../docs/ios-healthkit-readiness.md)
for what can be validated before signing.

The app's iOS build is Swift Package Manager based (no Podfile;
`FlutterGeneratedPluginSwiftPackage`), so the SPM manifest at
`ios/healthkit_bridge/Package.swift` is the build definition the
tooling consumes. The sibling `ios/healthkit_bridge.podspec` is kept
alongside it, matching the dual SPM + CocoaPods layout the current
Flutter plugin template generates, for CocoaPods consumers.
