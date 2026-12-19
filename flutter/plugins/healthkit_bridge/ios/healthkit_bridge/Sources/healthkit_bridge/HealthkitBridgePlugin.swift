import Flutter
import UIKit

#if canImport(HealthKit)
import HealthKit
#endif

/// HealthKit bridge plugin (iOS counterpart to the Android
/// `health_connect_bridge` plugin).
///
/// Seam: this plugin registers a FlutterMethodChannel with EXACTLY
/// the same name the Android bridge serves —
/// `com.notel.notel.playground.flutter/health_connect`
/// (`HealthConnectService.channelName` in Dart) — so the single Dart
/// `HealthConnectService` drives both platforms and its existing
/// payload parsers are reused verbatim. This plugin declares only
/// iOS in its pubspec, so it never registers on Android, and the
/// Android plugin never registers on iOS.
///
/// Payload contract (binding): every read returns the SAME map
/// shapes / keys / types the Kotlin `HealthConnectBridgePlugin`
/// returns, so the Dart parsers in `health_connect_service.dart`
/// work unchanged. Mapping rules (design doc
/// `app-store-healthkit-wiring-design-2026-11-11.md` §4 + founder
/// rules):
/// - HR bpm ≤ 0 dropped (a biometric 0 is always a failed read);
///   samples distinct by time, sorted ascending.
/// - Steps: null when no points, never 0.
/// - Calories: active energy primary; total (active + basal) is the
///   fallback only when active is absent for the day; kcal ≤ 0
///   dropped.
/// - Resting HR: one value per local day; a day with no resting
///   record stays absent — NO heart-rate-average fallback is
///   synthesized on iOS (design §4).
/// - Local-day boundaries are the device's local timezone, matching
///   the Kotlin bridge's day semantics.
/// - HRV: iOS has no RMSSD. SDNN points travel ONLY through the
///   separate `readHrvSdnnSamples` series (design §5) — never
///   through the RMSSD-shaped `readHrvSamples` / `readHrvRmssd`
///   methods, which stay unimplemented on iOS.
///
/// Honest-surface rules: HealthKit does not disclose read-permission
/// denial, so `getGrantedPermissions` is NOT fabricated — it stays
/// unimplemented (the Dart side records the grant layer as unknown;
/// truth on iOS is carried by the honest availability model in
/// Dart, `probeIosAvailability`: requested + real-read evidence,
/// never an authorization status).
/// `requestPermissions` (chunk 6) runs the read-only authorization
/// request in context over `healthReadTypes` — read types only, no
/// write types, ever. `cancelRequest` stays unimplemented: HealthKit
/// has no API to cancel an in-flight authorization request, so
/// there is no honest analogue (the Dart timeout path tolerates
/// the resulting MissingPluginException).
public class HealthkitBridgePlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.notel.notel.playground.flutter/health_connect",
      binaryMessenger: registrar.messenger())
    let instance = HealthkitBridgePlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
    #if canImport(HealthKit)
    instance.backgroundChannel = channel
    // Delivery survives termination, but the observer queries do not.
    if UserDefaults.standard.bool(forKey: backgroundEnabledKey) {
      instance.registerBackgroundObservers()
    }
    #endif
  }

  #if canImport(HealthKit)
  private let store = HKHealthStore()
  private static let backgroundEnabledKey = "healthkit.bgDelivery.enabled"
  private var backgroundChannel: FlutterMethodChannel?
  private var backgroundObservers: [String: HKObserverQuery] = [:]
  private var pendingUpdates: [String: [() -> Void]] = [:]
  private var backgroundOperations: [(@escaping () -> Void) -> Void] = []

  /// Quantity identifiers are already HealthKit raw values. The other
  /// read types use the bridge's stable names in both storage and payloads.
  private static func typeKey(for type: HKObjectType) -> String {
    switch type.identifier {
    case HKCategoryTypeIdentifier.sleepAnalysis.rawValue: return "sleepAnalysis"
    case HKObjectType.workoutType().identifier: return "workout"
    case HKCorrelationTypeIdentifier.bloodPressure.rawValue: return "bloodPressure"
    default: return type.identifier
    }
  }

  private static func anchorKey(for typeKey: String) -> String {
    "healthkit.bgDelivery.anchor.\(typeKey)"
  }

  // All observer and delivery state is main-thread confined. Serialize
  // start/stop through their HealthKit replies so a late enable cannot
  // undo a subsequent disable, and repeated starts share one observer set.
  private func enqueueBackgroundOperation(
    _ operation: @escaping (@escaping () -> Void) -> Void
  ) {
    backgroundOperations.append(operation)
    if backgroundOperations.count == 1 { runBackgroundOperation() }
  }

  private func runBackgroundOperation() {
    guard let operation = backgroundOperations.first else { return }
    operation {
      self.backgroundOperations.removeFirst()
      self.runBackgroundOperation()
    }
  }

  private func startBackgroundDelivery(result: @escaping FlutterResult) {
    enqueueBackgroundOperation { finish in
      let group = DispatchGroup()
      var successes: [String: Bool] = [:]
      for type in Self.healthReadTypes {
        let key = Self.typeKey(for: type)
        group.enter()
        self.store.enableBackgroundDelivery(for: type, frequency: key == "workout" ? .immediate : .hourly) {
          success, error in
          DispatchQueue.main.async {
            successes[key] = success && error == nil
            group.leave()
          }
        }
      }
      // This flag records the app's request, even when some types fail.
      UserDefaults.standard.set(true, forKey: Self.backgroundEnabledKey)
      group.notify(queue: .main) {
        self.registerBackgroundObservers()
        result(["enabled": true, "types": successes])
        finish()
      }
    }
  }

  private func registerBackgroundObservers() {
    guard backgroundObservers.isEmpty, HKHealthStore.isHealthDataAvailable() else { return }
    for case let type as HKSampleType in Self.healthReadTypes {
      let key = Self.typeKey(for: type)
      let observer = HKObserverQuery(sampleType: type, predicate: nil) {
        [weak self] query, completion, error in
        DispatchQueue.main.async {
          // HealthKit stops delivery after repeated missed completions.
          // Each callback must be acknowledged exactly once, even on error
          // or after stop has invalidated this observer.
          guard let self = self, self.backgroundObservers[key] === query else {
            completion()
            return
          }
          guard error == nil else {
            self.sendBackgroundUpdate(key: key, samples: [])
            completion()
            return
          }
          if self.pendingUpdates[key] != nil {
            self.pendingUpdates[key]?.append(completion)
          } else {
            self.pendingUpdates[key] = []
            self.readBackgroundDelta(type: type, observer: query, completions: [completion])
          }
        }
      }
      backgroundObservers[key] = observer
      store.execute(observer)
    }
  }

  private func readBackgroundDelta(
    type: HKSampleType, observer: HKObserverQuery, completions: [() -> Void]
  ) {
    let key = Self.typeKey(for: type)
    let anchorKey = Self.anchorKey(for: key)
    let anchor = UserDefaults.standard.data(forKey: anchorKey).flatMap {
      try? NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: $0)
    }
    // Only one anchored read per type can advance the cursor at a time.
    // Wakes received during it are answered by the next read.
    let delta = HKAnchoredObjectQuery(
      type: type, predicate: nil, anchor: anchor, limit: HKObjectQueryNoLimit
    ) { [weak self] _, samples, _, newAnchor, error in
      DispatchQueue.main.async {
        guard let self = self, self.backgroundObservers[key] === observer else {
          completions.forEach { $0() }
          return
        }
        if error == nil, let newAnchor = newAnchor,
           let data = try? NSKeyedArchiver.archivedData(withRootObject: newAnchor, requiringSecureCoding: true) {
          UserDefaults.standard.set(data, forKey: anchorKey)
        }
        self.sendBackgroundUpdate(key: key, samples: error == nil ? (samples ?? []) : [])
        completions.forEach { $0() }
        let pending = self.pendingUpdates.removeValue(forKey: key) ?? []
        if !pending.isEmpty {
          self.pendingUpdates[key] = []
          self.readBackgroundDelta(type: type, observer: observer, completions: pending)
        }
      }
    }
    store.execute(delta)
  }

  private func sendBackgroundUpdate(key: String, samples: [HKSample]) {
    let latestEndMs = samples.map(\.endDate).max().map {
      Int($0.timeIntervalSince1970 * 1000)
    }
    // The event is a wake hint. Acknowledge HealthKit after dispatching
    // it, without waiting for Dart or for the app's refresh to finish.
    backgroundChannel?.invokeMethod("onBackgroundHealthUpdate", arguments: [
      "type": key, "newSampleCount": samples.count, "latestEndMs": latestEndMs.map { $0 as Any } ?? NSNull(),
    ])
  }

  private func stopBackgroundDelivery(result: @escaping FlutterResult) {
    enqueueBackgroundOperation { finish in
      self.store.disableAllBackgroundDelivery { _, _ in
        DispatchQueue.main.async {
          for observer in self.backgroundObservers.values { self.store.stop(observer) }
          self.backgroundObservers.removeAll()
          // An in-flight read acknowledges its own callbacks and checks
          // observer identity before writing. A stopped cursor stays clear.
          for pending in self.pendingUpdates.values { pending.forEach { $0() } }
          self.pendingUpdates.removeAll()
          UserDefaults.standard.removeObject(forKey: Self.backgroundEnabledKey)
          for type in Self.healthReadTypes {
            UserDefaults.standard.removeObject(forKey: Self.anchorKey(for: Self.typeKey(for: type)))
          }
          result(["enabled": false])
          finish()
        }
      }
    }
  }

  private func getEarliestAuthorizedSampleDate(result: @escaping FlutterResult) {
    let unsupported: [String: Any] = ["supported": false, "earliestByType": [String: Int]()]
    // This API ships in the iOS 27 SDK (Xcode 27 / Swift 6.4).
    // Keep the bridge buildable against older Xcode toolchains, too.
    #if compiler(>=6.4)
    guard #available(iOS 27.0, *) else {
      result(unsupported)
      return
    }
    store.getEarliestAuthorizedSampleDate(for: Self.healthReadTypes) { dates, error in
      DispatchQueue.main.async {
        guard error == nil, let dates = dates else {
          result(unsupported)
          return
        }
        // HealthKit omits types with either full or denied read access.
        // A returned date marks a limited window. Earlier data is unknown.
        var earliestByType: [String: Int] = [:]
        for (type, date) in dates {
          earliestByType[Self.typeKey(for: type)] = Int(date.timeIntervalSince1970 * 1000)
        }
        result(["supported": true, "earliestByType": earliestByType])
      }
    }
    #else
    result(unsupported)
    #endif
  }

  /// The read-only HealthKit type set this bridge reads (and the
  /// set a later chunk's authorization request will ask for).
  /// Read-only by design: no share/write types are ever included,
  /// and the app ships no NSHealthUpdateUsageDescription.
  static var healthReadTypes: Set<HKObjectType> {
    var types: Set<HKObjectType> = [
      HKObjectType.quantityType(forIdentifier: .heartRate)!,
      HKObjectType.quantityType(forIdentifier: .restingHeartRate)!,
      HKObjectType.quantityType(forIdentifier: .stepCount)!,
      HKObjectType.quantityType(forIdentifier: .activeEnergyBurned)!,
      HKObjectType.quantityType(forIdentifier: .basalEnergyBurned)!,
      HKObjectType.quantityType(forIdentifier: .respiratoryRate)!,
      HKObjectType.quantityType(forIdentifier: .oxygenSaturation)!,
      HKObjectType.quantityType(forIdentifier: .bodyMass)!,
      HKObjectType.quantityType(forIdentifier: .height)!,
      HKObjectType.quantityType(forIdentifier: .heartRateVariabilitySDNN)!,
      HKObjectType.categoryType(forIdentifier: .sleepAnalysis)!,
      HKObjectType.workoutType(),
    ]
    if let bp = HKObjectType.correlationType(forIdentifier: .bloodPressure) {
      types.insert(bp)
    }
    // Apple Push Phase 1: the Wrapped year distance total
    // (readWrappedYearAggregates) sums these four distance types.
    if let walkRun = HKObjectType.quantityType(forIdentifier: .distanceWalkingRunning) {
      types.insert(walkRun)
    }
    if let cycling = HKObjectType.quantityType(forIdentifier: .distanceCycling) {
      types.insert(cycling)
    }
    if let swimming = HKObjectType.quantityType(forIdentifier: .distanceSwimming) {
      types.insert(swimming)
    }
    if let wheelchair = HKObjectType.quantityType(forIdentifier: .distanceWheelchair) {
      types.insert(wheelchair)
    }
    return types
  }
  #endif

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isAvailable":
      #if canImport(HealthKit)
        result(HKHealthStore.isHealthDataAvailable())
      #else
        result(false)
      #endif
    #if canImport(HealthKit)
    case "probeReadAccess":
      probeReadAccess(result: result)
    case "readRecentTrackerEvidence":
      let arguments = call.arguments as? [String: Any]
      readRecentTrackerEvidence(source: arguments?["source"] as? String, result: result)
    case "requestPermissions":
      requestPermissions(result: result)
    case "startBackgroundDelivery":
      startBackgroundDelivery(result: result)
    case "stopBackgroundDelivery":
      stopBackgroundDelivery(result: result)
    case "getBackgroundDeliveryStatus":
      // HealthKit exposes no system enablement query. As with read
      // availability, report only what this app can establish itself.
      result(["enabled": UserDefaults.standard.bool(forKey: Self.backgroundEnabledKey)])
    case "getEarliestAuthorizedSampleDate":
      getEarliestAuthorizedSampleDate(result: result)
    case "readHeartRateSamples":
      readHeartRateSamples(dateStr: argDateStr(call), result: result)
    case "readRestingHeartRate":
      readRestingHeartRate(dateStr: argDateStr(call), result: result)
    case "readRestingHrHistory":
      readRestingHrHistory(days: argDays(call, defaultDays: 7, maxDays: 180), result: result)
    case "readSteps":
      readSteps(dateStr: argDateStr(call), result: result)
    case "readStepsHistory":
      readStepsHistory(days: argDays(call, defaultDays: 30, maxDays: 400), result: result)
    case "readActiveCalories":
      readActiveCalories(dateStr: argDateStr(call), result: result)
    case "readCaloriesHistory":
      readCaloriesHistory(days: argDays(call, defaultDays: 7, maxDays: 180), result: result)
    case "readTotalCaloriesHistory":
      readTotalCaloriesHistory(days: argDays(call, defaultDays: 30, maxDays: 400), result: result)
    case "readBloodPressure":
      readBloodPressure(days: argDays(call, defaultDays: 7, maxDays: 180), result: result)
    case "readRespiratoryRate":
      readRespiratoryRate(dateStr: argDateStr(call), result: result)
    case "readOxygenSaturation":
      readOxygenSaturation(dateStr: argDateStr(call), result: result)
    case "readLatestWeightKg":
      readLatestWeightKg(result: result)
    case "readLatestHeightCm":
      readLatestHeightCm(result: result)
    case "readHrvSdnnSamples":
      readHrvSdnnSamples(days: argDays(call, defaultDays: 30, maxDays: 3650), result: result)
    case "readSpikeCounts":
      readSpikeCounts(days: argDays(call, defaultDays: 30, maxDays: 365), result: result)
    case "readHrSamples":
      readHrSamples(days: argDays(call, defaultDays: 30, maxDays: 365), result: result)
    case "readHrSamplesRange":
      readHrSamplesRange(startMs: argEpochMs(call, key: "startMs"),
                         endMs: argEpochMs(call, key: "endMs"), result: result)
    case "readHrMinuteAggregates":
      readHrMinuteAggregates(startMs: argEpochMs(call, key: "startMs"),
                             endMs: argEpochMs(call, key: "endMs"), result: result)
    case "readExerciseSessions":
      readExerciseSessions(days: argDays(call, defaultDays: 30, maxDays: 400), result: result)
    case "readExerciseSessionsRich":
      readExerciseSessionsRich(days: argDays(call, defaultDays: 30, maxDays: 400), result: result)
    case "readWrappedYearAggregates":
      readWrappedYearAggregates(year: argYear(call), result: result)
    case "readSleepMinutes":
      readSleepMinutes(dateStr: argDateStr(call), result: result)
    case "readSleepStages":
      readSleepStages(dateStr: argDateStr(call), result: result)
    case "readSleepHistory":
      readSleepHistory(days: argDays(call, defaultDays: 30, maxDays: 3650), result: result)
    #endif
    default:
      // Everything else stays honestly unimplemented on iOS:
      // - getGrantedPermissions: HealthKit never discloses read
      //   grants/denials; a fabricated list would lie to the Dart
      //   availability layer. (The honest model is chunk 5's
      //   `probeIosAvailability` in Dart.)
      // - cancelRequest: HealthKit has no API to cancel an
      //   in-flight authorization request — no honest analogue
      //   exists, so this stays unimplemented by design.
      // - readHrvSamples / readHrvRmssd: RMSSD-shaped methods; iOS
      //   HRV is SDNN only and travels via readHrvSdnnSamples.
      // - openHealthConnectSettings, exportCsvFile,
      //   savePdfToDownloads, startRefreshKeepAlive,
      //   stopRefreshKeepAlive, takePendingScoreTap: Android-only
      //   surfaces with no true HealthKit analogue.
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Argument + date helpers

  private func argDateStr(_ call: FlutterMethodCall) -> String? {
    (call.arguments as? [String: Any])?["dateStr"] as? String
  }

  private func argDays(_ call: FlutterMethodCall, defaultDays: Int, maxDays: Int) -> Int {
    let raw = ((call.arguments as? [String: Any])?["days"] as? NSNumber)?.intValue ?? defaultDays
    return min(max(raw, 1), maxDays)
  }

  /// Epoch-ms argument (the Dart side sends Int64 epoch bounds
  /// for the range reads); nil when absent or not a number.
  private func argEpochMs(_ call: FlutterMethodCall, key: String) -> Int64? {
    ((call.arguments as? [String: Any])?[key] as? NSNumber)?.int64Value
  }

  /// Calendar-year argument for readWrappedYearAggregates; the
  /// current local year when absent, clamped to 2000...2100.
  private func argYear(_ call: FlutterMethodCall) -> Int {
    let raw = ((call.arguments as? [String: Any])?["year"] as? NSNumber)?.intValue
      ?? Calendar.current.component(.year, from: Date())
    return min(max(raw, 2000), 2100)
  }

  #if canImport(HealthKit)

  private var calendar: Calendar { Calendar.current }

  private var dayFormatter: DateFormatter {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone.current
    f.dateFormat = "yyyy-MM-dd"
    return f
  }

  /// Kotlin `localDateOf`: "today"/blank/unparseable → today, else
  /// the parsed local date.
  private func localDate(of dateStr: String?) -> Date {
    let today = calendar.startOfDay(for: Date())
    guard let s = dateStr, !s.isEmpty, s != "today" else { return today }
    if let parsed = dayFormatter.date(from: s) {
      return calendar.startOfDay(for: parsed)
    }
    return today
  }

  /// Kotlin `dayRange`: [local start of day, next local start).
  private func dayRange(of dateStr: String?) -> (start: Date, end: Date) {
    let start = localDate(of: dateStr)
    let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
    return (start, end)
  }

  /// Kotlin history window: [tomorrowStart − days, tomorrowStart).
  private func historyWindow(days: Int) -> (start: Date, end: Date) {
    let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))
      ?? Date()
    let start = calendar.date(byAdding: .day, value: -days, to: end) ?? end
    return (start, end)
  }

  private func dateString(of date: Date) -> String { dayFormatter.string(from: date) }

  private func epochMs(_ date: Date) -> Int64 { Int64(date.timeIntervalSince1970 * 1000) }

  /// Kotlin error contract: a stable code, a fixed message, and the
  /// exception CLASS only in details (never health values).
  private func fail(_ result: @escaping FlutterResult, code: String, message: String, error: Error?) {
    result(FlutterError(
      code: code,
      message: message,
      details: error.map { String(describing: type(of: $0)) }))
  }

  // MARK: - Query plumbing

  private func querySamples(
    type: HKSampleType,
    start: Date,
    end: Date,
    strictStart: Bool = true,
    ascending: Bool = true,
    limit: Int = HKObjectQueryNoLimit,
    completion: @escaping ([HKSample]?, Error?) -> Void
  ) {
    let predicate = HKQuery.predicateForSamples(
      withStart: start, end: end,
      options: strictStart ? [.strictStartDate] : [])
    let sort = NSSortDescriptor(key: HKSampleSortIdentifierStartDate, ascending: ascending)
    let query = HKSampleQuery(
      sampleType: type, predicate: predicate, limit: limit,
      sortDescriptors: [sort]
    ) { _, samples, error in
      completion(samples, error)
    }
    store.execute(query)
  }

  private func queryStatisticsSum(
    type: HKQuantityType,
    unit: HKUnit,
    start: Date,
    end: Date,
    completion: @escaping (Double?, Error?) -> Void
  ) {
    let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [.strictStartDate])
    let query = HKStatisticsQuery(
      quantityType: type, quantitySamplePredicate: predicate,
      options: [.cumulativeSum]
    ) { _, statistics, error in
      if let error = error {
        completion(nil, error)
      } else {
        completion(statistics?.sumQuantity()?.doubleValue(for: unit), nil)
      }
    }
    store.execute(query)
  }

  /// Per-local-day cumulative sums over [start, end) via a day
  /// statistics collection anchored at the window start (a local
  /// midnight). Every bucket in the window is reported, with a nil
  /// value for days with no samples — callers shape the payload.
  private func queryDailySums(
    type: HKQuantityType,
    unit: HKUnit,
    start: Date,
    end: Date,
    completion: @escaping ([(dayStart: Date, value: Double?)]?, Error?) -> Void
  ) {
    let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [.strictStartDate])
    var interval = DateComponents()
    interval.day = 1
    let query = HKStatisticsCollectionQuery(
      quantityType: type, quantitySamplePredicate: predicate,
      options: [.cumulativeSum], anchorDate: start, intervalComponents: interval)
    query.initialResultsHandler = { _, collection, error in
      if let error = error {
        completion(nil, error)
        return
      }
      guard let collection = collection else {
        completion([], nil)
        return
      }
      var out: [(dayStart: Date, value: Double?)] = []
      collection.enumerateStatistics(from: start, to: end) { statistics, _ in
        out.append((dayStart: statistics.startDate,
                    value: statistics.sumQuantity()?.doubleValue(for: unit)))
      }
      completion(out, nil)
    }
    store.execute(query)
  }

  /// Discrete statistics buckets over [start, end) via a statistics
  /// collection anchored at the window start (the queryDailySums
  /// pattern, generalized to any interval). DST rule: buckets are
  /// Calendar-anchored (anchorDate + intervalComponents), never
  /// fixed-second offsets from an epoch, so a repeated wall hour
  /// (fall-back) yields distinct buckets and a skipped wall hour
  /// (spring-forward) fabricates none. Every bucket HealthKit
  /// enumerates is reported; callers apply the zero rule.
  private func queryStatisticsCollection(
    type: HKQuantityType,
    options: HKStatisticsOptions,
    start: Date,
    end: Date,
    interval: DateComponents,
    completion: @escaping ([HKStatistics]?, Error?) -> Void
  ) {
    let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [.strictStartDate])
    let query = HKStatisticsCollectionQuery(
      quantityType: type, quantitySamplePredicate: predicate,
      options: options, anchorDate: start, intervalComponents: interval)
    query.initialResultsHandler = { _, collection, error in
      if let error = error {
        completion(nil, error)
        return
      }
      guard let collection = collection else {
        completion([], nil)
        return
      }
      var out: [HKStatistics] = []
      collection.enumerateStatistics(from: start, to: end) { statistics, _ in
        out.append(statistics)
      }
      completion(out, nil)
    }
    store.execute(query)
  }

  /// The exception CLASS name only (the fail() details rule) — used
  /// where an error travels inside a payload (`partialError`)
  /// rather than as a FlutterError.
  private func errorClass(_ error: Error) -> String {
    String(describing: type(of: error))
  }

  /// HKErrorCode.errorNoData (raw 11): an HKStatisticsQuery over a
  /// predicate with no samples answers this error rather than an
  /// empty statistic. It is absence, not a failed read.
  private func isNoDataError(_ error: Error) -> Bool {
    let ns = error as NSError
    return ns.domain == HKErrorDomain && ns.code == 11
  }

  private func quantitySamples(
    identifier: HKQuantityTypeIdentifier,
    start: Date,
    end: Date,
    ascending: Bool = true,
    limit: Int = HKObjectQueryNoLimit,
    completion: @escaping ([HKQuantitySample]?, Error?) -> Void
  ) {
    guard let type = HKQuantityType.quantityType(forIdentifier: identifier) else {
      completion(nil, nil)
      return
    }
    querySamples(type: type, start: start, end: end, ascending: ascending, limit: limit) { samples, error in
      completion(samples as? [HKQuantitySample], error)
    }
  }

  /// Latest quantity sample in a window (Kotlin `bestRecord` has a
  /// package-priority tier HealthKit cannot see; recency is the
  /// honest iOS analogue). Samples with value ≤ 0 are failed reads
  /// and never win.
  private func latestQuantity(
    identifier: HKQuantityTypeIdentifier,
    unit: HKUnit,
    start: Date,
    end: Date,
    completion: @escaping (Double?, Error?) -> Void
  ) {
    quantitySamples(identifier: identifier, start: start, end: end, ascending: false) { samples, error in
      if let error = error {
        completion(nil, error)
        return
      }
      let best = (samples ?? []).first { $0.quantity.doubleValue(for: unit) > 0 }
      completion(best?.quantity.doubleValue(for: unit), nil)
    }
  }

  // MARK: - Interval math (ports of the Kotlin merge/subtract rules)

  private func mergeIntervals(_ intervals: [(start: Date, end: Date)]) -> [(start: Date, end: Date)] {
    let cleaned = intervals.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
    var out: [(start: Date, end: Date)] = []
    for iv in cleaned {
      if let last = out.last, iv.start <= last.end {
        if iv.end > last.end {
          out[out.count - 1] = (start: last.start, end: iv.end)
        }
      } else {
        out.append(iv)
      }
    }
    return out
  }

  /// Kotlin `subtractAwake`: the session interval minus its merged,
  /// clamped awake intervals.
  private func subtractAwake(
    sessionStart: Date, sessionEnd: Date, awake: [(start: Date, end: Date)]
  ) -> [(start: Date, end: Date)] {
    guard sessionEnd > sessionStart else { return [] }
    let clamped = mergeIntervals(awake)
      .map { (start: max($0.start, sessionStart), end: min($0.end, sessionEnd)) }
      .filter { $0.end > $0.start }
    if clamped.isEmpty { return [(start: sessionStart, end: sessionEnd)] }
    var pieces: [(start: Date, end: Date)] = []
    var cursor = sessionStart
    for iv in clamped {
      if iv.start > cursor { pieces.append((start: cursor, end: iv.start)) }
      if iv.end > cursor { cursor = iv.end }
    }
    if cursor < sessionEnd { pieces.append((start: cursor, end: sessionEnd)) }
    return pieces
  }

  private func mergedMinutes(_ intervals: [(start: Date, end: Date)]) -> Int {
    // Kotlin per-stage rule: each merged interval contributes its
    // whole minutes (truncated per interval).
    mergeIntervals(intervals).reduce(0) { $0 + Int($1.end.timeIntervalSince($1.start) / 60) }
  }

  // MARK: - probeReadAccess

  /// One tiny real read — a SAMPLE query for today's step records,
  /// limit 1, results discarded. Chunk 5 (Vera's chunk-2 note): the
  /// probe is an `HKSampleQuery`, the closer analogue of the Kotlin
  /// probe's deliberate record-path read, rather than a statistics
  /// query. Semantics are unchanged: success means THIS read path
  /// worked; it is not proof every read works. No health values
  /// cross the channel (success is a boolean; failure carries the
  /// error class only). HealthKit never throws for a read denial
  /// (denied types read as no data), so this probe can never
  /// fabricate a grant verdict.
  // Read only the sources of visible samples, without retrieving measurements.
  // HealthKit intentionally makes read denial indistinguishable from absence.
  private func readRecentTrackerEvidence(source: String?, result: @escaping FlutterResult) {
    guard HKHealthStore.isHealthDataAvailable() else {
      result("unverified")
      return
    }
    let bundleId: String?
    switch source {
    case "phone": bundleId = nil
    case "oura": bundleId = "com.ouraring.oura"
    case "googleHealth": bundleId = "com.fitbit.FitbitMobile"
    case "garmin": bundleId = "com.garmin.connect.mobile"
    default:
      result("unverified")
      return
    }
    let end = Date()
    let start = end.addingTimeInterval(-7 * 86_400)
    let predicate = HKQuery.predicateForSamples(withStart: start, end: end)
    let ids: [HKQuantityTypeIdentifier] = [
      .stepCount, .heartRate, .restingHeartRate, .activeEnergyBurned,
      .heartRateVariabilitySDNN
    ]
    var types: [HKSampleType] = ids.compactMap {
      HKQuantityType.quantityType(forIdentifier: $0)
    }.map { $0 as HKSampleType }
    if let sleep = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis) {
      types.append(sleep)
    }
    let group = DispatchGroup()
    var detected = false
    var failed = false
    for type in types {
      group.enter()
      let query = HKSourceQuery(sampleType: type, samplePredicate: predicate) { _, sources, error in
        DispatchQueue.main.async {
          if error != nil { failed = true }
          if sources?.contains(where: { bundleId == nil || $0.bundleIdentifier == bundleId }) == true {
            detected = true
          }
          group.leave()
        }
      }
      store.execute(query)
    }
    group.notify(queue: .main) {
      result(detected ? "detected" : failed ? "unverified" : "noData")
    }
  }

  private func probeReadAccess(result: @escaping FlutterResult) {
    guard let steps = HKQuantityType.quantityType(forIdentifier: .stepCount) else {
      fail(result, code: "PROBE_READ_FAILED", message: "Probe read failed.", error: nil)
      return
    }
    let (start, end) = dayRange(of: "today")
    querySamples(type: steps, start: start, end: end, limit: 1) { _, error in
      if let error = error {
        self.fail(result, code: "PROBE_READ_FAILED", message: "Probe read failed.", error: error)
      } else {
        result(true)
      }
    }
  }

  // MARK: - Authorization (chunk 6)

  /// The read-only authorization request, in context:
  /// `requestAuthorization(toShare: EMPTY, read: healthReadTypes)`
  /// — no share/write types are ever requested (the app ships no
  /// NSHealthUpdateUsageDescription, by design).
  ///
  /// The completion maps to the Dart contract the Android
  /// `requestPermissions` honors, translated honestly: Android
  /// answers with the granted-permission list, but HealthKit
  /// discloses no grant list, so success answers a Bool (the
  /// completion's success flag) and failure answers a FlutterError
  /// with a stable code and the error CLASS only in details —
  /// never health values. A completed sheet where the user shared
  /// nothing still completes with success: that is indistinguishable
  /// from an empty Health app, and the Dart availability model
  /// (requested + real-read evidence) carries that truth.
  ///
  /// There is deliberately no pending-request tracking here: the
  /// timeout/supersede discipline lives in the Dart layer (the same
  /// layer that owns it on Android), and HealthKit coalesces
  /// repeat requests for already-determined types without
  /// re-presenting the sheet.
  private func requestPermissions(result: @escaping FlutterResult) {
    guard HKHealthStore.isHealthDataAvailable() else {
      fail(result, code: "HEALTHKIT_UNAVAILABLE",
           message: "Health data is not available on this device.", error: nil)
      return
    }
    store.requestAuthorization(
      toShare: Set<HKSampleType>(), read: Self.healthReadTypes
    ) { success, error in
      if let error = error {
        self.fail(result, code: "AUTHORIZATION_FAILED",
                  message: "Authorization request failed.", error: error)
      } else {
        result(success)
      }
    }
  }

  // MARK: - Heart rate

  /// Dart shape: [{t: epochMs, bpm}] — bpm ≤ 0 dropped, distinct by
  /// time, sorted ascending (Kotlin contract).
  private func readHeartRateSamples(dateStr: String?, result: @escaping FlutterResult) {
    let (start, end) = dayRange(of: dateStr)
    quantitySamples(identifier: .heartRate, start: start, end: end) { samples, error in
      if let error = error {
        self.fail(result, code: "HR_SAMPLES_READ_FAILED",
                  message: "Could not read heart rate samples.", error: error)
        return
      }
      let unit = HKUnit.count().unitDivided(by: .minute())
      var seen = Set<Int64>()
      var out: [[String: Any]] = []
      for sample in samples ?? [] {
        let bpm = Int(sample.quantity.doubleValue(for: unit).rounded())
        if bpm <= 0 { continue }
        let t = self.epochMs(sample.startDate)
        if seen.insert(t).inserted {
          out.append(["t": t, "bpm": bpm])
        }
      }
      out.sort { ($0["t"] as? Int64 ?? 0) < ($1["t"] as? Int64 ?? 0) }
      result(out)
    }
  }

  // MARK: - Resting heart rate

  /// Latest resting HR sample of the day; null when none.
  private func readRestingHeartRate(dateStr: String?, result: @escaping FlutterResult) {
    let (start, end) = dayRange(of: dateStr)
    latestQuantity(identifier: .restingHeartRate,
                   unit: HKUnit.count().unitDivided(by: .minute()),
                   start: start, end: end) { value, error in
      if let error = error {
        self.fail(result, code: "RHR_READ_FAILED",
                  message: "Could not read resting heart rate.", error: error)
      } else {
        result(value.map { Int($0.rounded()) })
      }
    }
  }

  /// Dart shape: [{date: "YYYY-MM-DD", bpm}] — one value per local
  /// day (the day's earliest resting record, mirroring the Kotlin
  /// record path). NO average fallback: a day with no resting
  /// record stays absent (design §4).
  private func readRestingHrHistory(days: Int, result: @escaping FlutterResult) {
    let (start, end) = historyWindow(days: days)
    quantitySamples(identifier: .restingHeartRate, start: start, end: end) { samples, error in
      if let error = error {
        self.fail(result, code: "RHR_HISTORY_READ_FAILED",
                  message: "Could not read resting heart rate history.", error: error)
        return
      }
      let unit = HKUnit.count().unitDivided(by: .minute())
      var bpmByDate: [String: Int] = [:]
      for sample in samples ?? [] {
        let bpm = Int(sample.quantity.doubleValue(for: unit).rounded())
        if bpm <= 0 { continue }
        let date = self.dateString(of: sample.startDate)
        if bpmByDate[date] == nil { bpmByDate[date] = bpm }
      }
      let out: [[String: Any]] = bpmByDate.keys.sorted().map { date in
        ["date": date, "bpm": bpmByDate[date]!]
      }
      result(out)
    }
  }

  // MARK: - Steps

  /// Day step total; null when no data (never 0).
  private func readSteps(dateStr: String?, result: @escaping FlutterResult) {
    guard let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else {
      fail(result, code: "STEPS_READ_FAILED", message: "Could not read steps.", error: nil)
      return
    }
    let (start, end) = dayRange(of: dateStr)
    queryStatisticsSum(type: type, unit: .count(), start: start, end: end) { value, error in
      if let error = error {
        self.fail(result, code: "STEPS_READ_FAILED", message: "Could not read steps.", error: error)
      } else {
        result(value.map { Int($0.rounded()) })
      }
    }
  }

  /// Dart shape: [{date, count}] for every day in the window; days
  /// with no data carry 0 and Dart applies the founder zero rule
  /// (Kotlin contract).
  private func readStepsHistory(days: Int, result: @escaping FlutterResult) {
    guard let type = HKQuantityType.quantityType(forIdentifier: .stepCount) else {
      fail(result, code: "STEPS_HISTORY_READ_FAILED", message: "Could not read step history.", error: nil)
      return
    }
    let (start, end) = historyWindow(days: days)
    queryDailySums(type: type, unit: .count(), start: start, end: end) { buckets, error in
      if let error = error {
        self.fail(result, code: "STEPS_HISTORY_READ_FAILED",
                  message: "Could not read step history.", error: error)
        return
      }
      let out: [[String: Any]] = (buckets ?? []).map { bucket in
        ["date": self.dateString(of: bucket.dayStart),
         "count": Int((bucket.value ?? 0).rounded())]
      }
      result(out)
    }
  }

  // MARK: - Energy (calories)

  /// `active ?: total` for one day (design §4 iOS analogue): active
  /// energy is primary; total = active + basal is the fallback only
  /// when active is absent. Null when neither exists; kcal ≤ 0
  /// dropped.
  private func readActiveCalories(dateStr: String?, result: @escaping FlutterResult) {
    guard let activeType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
          let basalType = HKQuantityType.quantityType(forIdentifier: .basalEnergyBurned) else {
      fail(result, code: "CALORIES_READ_FAILED", message: "Could not read active calories.", error: nil)
      return
    }
    let (start, end) = dayRange(of: dateStr)
    queryStatisticsSum(type: activeType, unit: .kilocalorie(), start: start, end: end) { active, error in
      if let error = error {
        self.fail(result, code: "CALORIES_READ_FAILED",
                  message: "Could not read active calories.", error: error)
        return
      }
      self.queryStatisticsSum(type: basalType, unit: .kilocalorie(), start: start, end: end) { basal, error2 in
        if let error2 = error2 {
          self.fail(result, code: "CALORIES_READ_FAILED",
                    message: "Could not read active calories.", error: error2)
          return
        }
        if let active = active, active > 0 {
          result(Int(active.rounded()))
          return
        }
        let total = (active ?? 0) + (basal ?? 0)
        if (active != nil || basal != nil), total > 0 {
          result(Int(total.rounded()))
        } else {
          result(nil)
        }
      }
    }
  }

  /// Dart shape: [{date, kcal}] — per day `active ?: total`, 0 when
  /// both absent (Kotlin contract; Dart treats 0 as missing).
  private func readCaloriesHistory(days: Int, result: @escaping FlutterResult) {
    guard let activeType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
          let basalType = HKQuantityType.quantityType(forIdentifier: .basalEnergyBurned) else {
      fail(result, code: "CALORIES_HISTORY_READ_FAILED", message: "Could not read calorie history.", error: nil)
      return
    }
    let (start, end) = historyWindow(days: days)
    queryDailySums(type: activeType, unit: .kilocalorie(), start: start, end: end) { activeBuckets, error in
      if let error = error {
        self.fail(result, code: "CALORIES_HISTORY_READ_FAILED",
                  message: "Could not read calorie history.", error: error)
        return
      }
      self.queryDailySums(type: basalType, unit: .kilocalorie(), start: start, end: end) { basalBuckets, error2 in
        if let error2 = error2 {
          self.fail(result, code: "CALORIES_HISTORY_READ_FAILED",
                    message: "Could not read calorie history.", error: error2)
          return
        }
        var basalByDate: [String: Double] = [:]
        for bucket in basalBuckets ?? [] {
          basalByDate[self.dateString(of: bucket.dayStart)] = bucket.value ?? 0
        }
        let out: [[String: Any]] = (activeBuckets ?? []).map { bucket in
          let date = self.dateString(of: bucket.dayStart)
          let active = bucket.value
          let total = (active ?? 0) + (basalByDate[date] ?? 0)
          let kcal: Int
          if let active = active, active > 0 {
            kcal = Int(active.rounded())
          } else if active != nil || basalByDate[date] != nil {
            kcal = total > 0 ? Int(total.rounded()) : 0
          } else {
            kcal = 0
          }
          return ["date": date, "kcal": kcal]
        }
        result(out)
      }
    }
  }

  /// Dart shape: [{date, kcal}] — per-day TOTAL (active + basal)
  /// only, the badges ladder figure (Kotlin contract).
  private func readTotalCaloriesHistory(days: Int, result: @escaping FlutterResult) {
    guard let activeType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned),
          let basalType = HKQuantityType.quantityType(forIdentifier: .basalEnergyBurned) else {
      fail(result, code: "TOTAL_CALORIES_HISTORY_READ_FAILED", message: "Could not read total calorie history.", error: nil)
      return
    }
    let (start, end) = historyWindow(days: days)
    queryDailySums(type: activeType, unit: .kilocalorie(), start: start, end: end) { activeBuckets, error in
      if let error = error {
        self.fail(result, code: "TOTAL_CALORIES_HISTORY_READ_FAILED",
                  message: "Could not read total calorie history.", error: error)
        return
      }
      self.queryDailySums(type: basalType, unit: .kilocalorie(), start: start, end: end) { basalBuckets, error2 in
        if let error2 = error2 {
          self.fail(result, code: "TOTAL_CALORIES_HISTORY_READ_FAILED",
                    message: "Could not read total calorie history.", error: error2)
          return
        }
        var basalByDate: [String: Double] = [:]
        for bucket in basalBuckets ?? [] {
          basalByDate[self.dateString(of: bucket.dayStart)] = bucket.value ?? 0
        }
        let out: [[String: Any]] = (activeBuckets ?? []).map { bucket in
          let date = self.dateString(of: bucket.dayStart)
          let total = (bucket.value ?? 0) + (basalByDate[date] ?? 0)
          return ["date": date, "kcal": total > 0 ? Int(total.rounded()) : 0]
        }
        result(out)
      }
    }
  }

  // MARK: - Blood pressure

  /// HealthKit stores BP as correlations of systolic + diastolic
  /// quantity samples. Dart shape: [{t: epochMs, sys, dia}] sorted
  /// descending by t (Kotlin contract). Pairs with a ≤ 0 component
  /// are failed reads and dropped.
  private func readBloodPressure(days: Int, result: @escaping FlutterResult) {
    guard let bpType = HKCorrelationType.correlationType(forIdentifier: .bloodPressure),
          let sysType = HKQuantityType.quantityType(forIdentifier: .bloodPressureSystolic),
          let diaType = HKQuantityType.quantityType(forIdentifier: .bloodPressureDiastolic) else {
      fail(result, code: "BP_READ_FAILED", message: "Could not read blood pressure records.", error: nil)
      return
    }
    let end = Date()
    let start = end.addingTimeInterval(-Double(days) * 86400)
    let predicate = HKQuery.predicateForSamples(withStart: start, end: end, options: [.strictStartDate])
    let query = HKCorrelationQuery(
      type: bpType, predicate: predicate, samplePredicates: nil
    ) { _, correlations, error in
      if let error = error {
        self.fail(result, code: "BP_READ_FAILED",
                  message: "Could not read blood pressure records.", error: error)
        return
      }
      let unit = HKUnit.millimeterOfMercury()
      var out: [[String: Any]] = []
      for correlation in correlations ?? [] {
        guard
          let sysSample = correlation.objects(for: sysType).first as? HKQuantitySample,
          let diaSample = correlation.objects(for: diaType).first as? HKQuantitySample
        else { continue }
        let sys = Int(sysSample.quantity.doubleValue(for: unit).rounded())
        let dia = Int(diaSample.quantity.doubleValue(for: unit).rounded())
        if sys <= 0 || dia <= 0 { continue }
        out.append(["t": self.epochMs(correlation.startDate), "sys": sys, "dia": dia])
      }
      out.sort { ($0["t"] as? Int64 ?? 0) > ($1["t"] as? Int64 ?? 0) }
      result(out)
    }
    store.execute(query)
  }

  // MARK: - Respiratory rate / oxygen saturation

  /// Latest reading in the 30 days ending on [dateStr] (Kotlin
  /// lookback rule); null when none.
  private func readRespiratoryRate(dateStr: String?, result: @escaping FlutterResult) {
    let (startOfDay, endOfDay) = dayRange(of: dateStr)
    let start = startOfDay.addingTimeInterval(-30 * 86400)
    latestQuantity(identifier: .respiratoryRate,
                   unit: HKUnit.count().unitDivided(by: .minute()),
                   start: start, end: endOfDay) { value, error in
      if let error = error {
        self.fail(result, code: "RESPIRATORY_READ_FAILED",
                  message: "Could not read respiratory rate.", error: error)
      } else {
        result(value)
      }
    }
  }

  /// Same 30-day lookback. HealthKit stores saturation as a
  /// fraction (0–1); the bridge returns percent, matching the
  /// Kotlin bridge's scaled value.
  private func readOxygenSaturation(dateStr: String?, result: @escaping FlutterResult) {
    let (startOfDay, endOfDay) = dayRange(of: dateStr)
    let start = startOfDay.addingTimeInterval(-30 * 86400)
    latestQuantity(identifier: .oxygenSaturation, unit: .percent(),
                   start: start, end: endOfDay) { value, error in
      if let error = error {
        self.fail(result, code: "OXYGEN_READ_FAILED",
                  message: "Could not read oxygen saturation.", error: error)
      } else {
        result(value.map { $0 * 100.0 })
      }
    }
  }

  // MARK: - Weight / height

  /// Latest body-mass sample in the last 90 days, kilograms; null
  /// when none.
  private func readLatestWeightKg(result: @escaping FlutterResult) {
    let (startOfDay, endOfDay) = dayRange(of: "today")
    let start = startOfDay.addingTimeInterval(-90 * 86400)
    latestQuantity(identifier: .bodyMass, unit: .gramUnit(with: .kilo),
                   start: start, end: endOfDay) { value, error in
      if let error = error {
        self.fail(result, code: "WEIGHT_READ_FAILED",
                  message: "Could not read weight records.", error: error)
      } else {
        result(value)
      }
    }
  }

  /// Latest height sample in the last 365 days, centimetres; null
  /// when none.
  private func readLatestHeightCm(result: @escaping FlutterResult) {
    let end = Date()
    let start = end.addingTimeInterval(-365 * 86400)
    latestQuantity(identifier: .height, unit: .meter(),
                   start: start, end: end) { value, error in
      if let error = error {
        self.fail(result, code: "HEIGHT_READ_FAILED",
                  message: "Could not read height records.", error: error)
      } else {
        result(value.map { $0 * 100.0 })
      }
    }
  }

  // MARK: - HRV (SDNN only — design §5)

  /// SDNN samples over the history window. This is the design §5
  /// separate series: its own method name and its own payload
  /// ([{t: epochMs, ms}]) — deliberately NOT the RMSSD payload
  /// (which carries a `tier` key and feeds `attributeDailyHrv`).
  /// SDNN values are never returned through `readHrvSamples` or
  /// `readHrvRmssd`; those stay unimplemented on iOS. No conversion
  /// between SDNN and RMSSD exists or is invented here.
  private func readHrvSdnnSamples(days: Int, result: @escaping FlutterResult) {
    let (start, end) = historyWindow(days: days)
    quantitySamples(identifier: .heartRateVariabilitySDNN, start: start, end: end) { samples, error in
      if let error = error {
        self.fail(result, code: "HRV_SDNN_READ_FAILED",
                  message: "Could not read heart rate variability (SDNN) samples.", error: error)
        return
      }
      var out: [[String: Any]] = []
      for sample in samples ?? [] {
        let ms = sample.quantity.doubleValue(for: .second()) * 1000.0
        if ms <= 0 { continue }
        out.append(["t": self.epochMs(sample.startDate), "ms": ms])
      }
      out.sort { ($0["t"] as? Int64 ?? 0) < ($1["t"] as? Int64 ?? 0) }
      result(out)
    }
  }

  // MARK: - Spike counts

  /// The Kotlin spike rule computed over HealthKit HR samples —
  /// an honest analogue (pure arithmetic over the same samples,
  /// not an HC-specific aggregation): a spike event starts at the
  /// first sample ≥ 100 bpm and absorbs subsequent ≥ 100 samples
  /// within 5 minutes of the previous one. Zero-bpm samples are
  /// dropped first. Only days with at least one usable sample
  /// appear; a day's count may be 0 (real).
  /// Dart shape: [{date, count}] sorted ascending.
  private func readSpikeCounts(days: Int, result: @escaping FlutterResult) {
    let (start, end) = historyWindow(days: days)
    quantitySamples(identifier: .heartRate, start: start, end: end) { samples, error in
      if let error = error {
        self.fail(result, code: "SPIKE_COUNTS_READ_FAILED",
                  message: "Could not read heart rate spikes.", error: error)
        return
      }
      let unit = HKUnit.count().unitDivided(by: .minute())
      var byDay: [String: [(t: Int64, bpm: Int)]] = [:]
      for sample in samples ?? [] {
        let bpm = Int(sample.quantity.doubleValue(for: unit).rounded())
        if bpm <= 0 { continue }
        let date = self.dateString(of: sample.startDate)
        byDay[date, default: []].append((t: self.epochMs(sample.startDate), bpm: bpm))
      }
      var out: [[String: Any]] = []
      for date in byDay.keys.sorted() {
        let daySamples = (byDay[date] ?? []).sorted { $0.t < $1.t }
        var count = 0
        var inEvent = false
        var eventEndMs: Int64 = 0
        for s in daySamples where s.bpm >= 100 {
          if !inEvent || s.t > eventEndMs {
            count += 1
            inEvent = true
          }
          eventEndMs = s.t + 300_000
        }
        out.append(["date": date, "count": count])
      }
      result(out)
    }
  }

  /// Raw intraday HR samples over the history window (MCP
  /// spike-data package, Nov 23, 2026 — the range companion to
  /// readSpikeCounts, mirroring readHeartRateSamples' discipline:
  /// bpm ≤ 0 dropped, distinct by time, sorted ascending). All
  /// reduction lives in Dart (computeDailyHrSpikeSummary), so the
  /// summary and the spike count walk the same sample set.
  /// Dart shape: [{t: epochMs, bpm}] sorted ascending.
  private func readHrSamples(days: Int, result: @escaping FlutterResult) {
    let (start, end) = historyWindow(days: days)
    quantitySamples(identifier: .heartRate, start: start, end: end) { samples, error in
      if let error = error {
        self.fail(result, code: "HR_SAMPLES_READ_FAILED",
                  message: "Could not read heart rate samples.", error: error)
        return
      }
      let unit = HKUnit.count().unitDivided(by: .minute())
      var seen = Set<Int64>()
      var out: [[String: Any]] = []
      for sample in samples ?? [] {
        let bpm = Int(sample.quantity.doubleValue(for: unit).rounded())
        if bpm <= 0 { continue }
        let t = self.epochMs(sample.startDate)
        if seen.insert(t).inserted {
          out.append(["t": t, "bpm": bpm])
        }
      }
      out.sort { ($0["t"] as? Int64 ?? 0) < ($1["t"] as? Int64 ?? 0) }
      result(out)
    }
  }

  /// Raw intraday HR samples over an EXPLICIT epoch-ms range
  /// [startMs, endMs) (MCP HR-spike fix, Nov 23, 2026): the
  /// range-capable sibling of readHrSamples, with the identical
  /// shaping discipline (bpm ≤ 0 dropped, distinct by time,
  /// sorted ascending; all reduction in Dart). Chunking the
  /// window is the Dart leg's job (7-day chunks, each its own
  /// bounded read), so a failure here fails exactly that chunk
  /// with HR_SAMPLES_READ_FAILED.
  /// Dart shape: [{t: epochMs, bpm}] sorted ascending.
  private func readHrSamplesRange(startMs: Int64?, endMs: Int64?, result: @escaping FlutterResult) {
    guard let startMs = startMs, let endMs = endMs, endMs > startMs else {
      result(FlutterError(code: "HR_SAMPLES_READ_FAILED",
                          message: "Could not read heart rate samples.",
                          details: "invalid range"))
      return
    }
    let start = Date(timeIntervalSince1970: Double(startMs) / 1000.0)
    let end = Date(timeIntervalSince1970: Double(endMs) / 1000.0)
    quantitySamples(identifier: .heartRate, start: start, end: end) { samples, error in
      if let error = error {
        self.fail(result, code: "HR_SAMPLES_READ_FAILED",
                  message: "Could not read heart rate samples.", error: error)
        return
      }
      let unit = HKUnit.count().unitDivided(by: .minute())
      var seen = Set<Int64>()
      var out: [[String: Any]] = []
      for sample in samples ?? [] {
        let bpm = Int(sample.quantity.doubleValue(for: unit).rounded())
        if bpm <= 0 { continue }
        let t = self.epochMs(sample.startDate)
        if seen.insert(t).inserted {
          out.append(["t": t, "bpm": bpm])
        }
      }
      out.sort { ($0["t"] as? Int64 ?? 0) < ($1["t"] as? Int64 ?? 0) }
      result(out)
    }
  }

  /// Heart Instant Load (Apple Push Phase 1) — the query-layer
  /// 1-minute aggregate read over an explicit epoch-ms range
  /// [startMs, endMs): the iOS analogue of the Kotlin
  /// `aggregateGroupByDuration` (BPM_AVG / BPM_MIN / BPM_MAX per
  /// minute). One HKStatisticsCollectionQuery with discrete
  /// average/minimum/maximum, anchored at the window start with a
  /// 1-minute Calendar interval — Calendar-anchored buckets, NEVER
  /// fixed 60 s epoch offsets (DST rule: the repeated fall-back
  /// hour yields distinct buckets; the skipped spring-forward hour
  /// fabricates none). CHART-ONLY on the Dart side (HrMinuteBucket).
  /// Biometric zero rule: a bucket ships only when avg, min and max
  /// all exist and are > 0.
  /// Dart shape: [{t: epochMs bucket start, avg: Double, min: Int,
  /// max: Int}] sorted ascending (bare list, Kotlin contract).
  /// Invalid range → HR_AGGREGATES_READ_FAILED / "invalid range"
  /// (the readHrSamplesRange guard); query failure → same code,
  /// error class in details.
  private func readHrMinuteAggregates(startMs: Int64?, endMs: Int64?, result: @escaping FlutterResult) {
    guard let startMs = startMs, let endMs = endMs, endMs > startMs else {
      result(FlutterError(code: "HR_AGGREGATES_READ_FAILED",
                          message: "Could not read heart rate aggregates.",
                          details: "invalid range"))
      return
    }
    guard let type = HKQuantityType.quantityType(forIdentifier: .heartRate) else {
      fail(result, code: "HR_AGGREGATES_READ_FAILED",
           message: "Could not read heart rate aggregates.", error: nil)
      return
    }
    let start = Date(timeIntervalSince1970: Double(startMs) / 1000.0)
    let end = Date(timeIntervalSince1970: Double(endMs) / 1000.0)
    let unit = HKUnit.count().unitDivided(by: .minute())
    let options: HKStatisticsOptions = [.discreteAverage, .discreteMin, .discreteMax]
    queryStatisticsCollection(
      type: type, options: options, start: start, end: end,
      interval: DateComponents(minute: 1)
    ) { stats, error in
      if let error = error {
        self.fail(result, code: "HR_AGGREGATES_READ_FAILED",
                  message: "Could not read heart rate aggregates.", error: error)
        return
      }
      var out: [[String: Any]] = []
      for statistics in stats ?? [] {
        guard
          let avg = statistics.averageQuantity()?.doubleValue(for: unit),
          let minBpm = statistics.minimumQuantity()?.doubleValue(for: unit),
          let maxBpm = statistics.maximumQuantity()?.doubleValue(for: unit),
          avg > 0, minBpm > 0, maxBpm > 0
        else { continue }
        let minInt = Int(minBpm.rounded())
        let maxInt = Int(maxBpm.rounded())
        if minInt <= 0 || maxInt <= 0 { continue }
        out.append(["t": self.epochMs(statistics.startDate),
                    "avg": avg, "min": minInt, "max": maxInt])
      }
      out.sort { ($0["t"] as? Int64 ?? 0) < ($1["t"] as? Int64 ?? 0) }
      result(out)
    }
  }

  // MARK: - Exercise sessions

  /// Dart shape: [{startMs, endMs}] sorted ascending (Kotlin
  /// contract; day attribution happens in Dart).
  private func readExerciseSessions(days: Int, result: @escaping FlutterResult) {
    let (start, end) = historyWindow(days: days)
    querySamples(type: HKObjectType.workoutType(), start: start, end: end) { samples, error in
      if let error = error {
        self.fail(result, code: "EXERCISE_SESSIONS_READ_FAILED",
                  message: "Could not read exercise sessions.", error: error)
        return
      }
      var out: [[String: Any]] = []
      for sample in samples ?? [] {
        out.append(["startMs": self.epochMs(sample.startDate),
                    "endMs": self.epochMs(sample.endDate)])
      }
      out.sort { ($0["startMs"] as? Int64 ?? 0) < ($1["startMs"] as? Int64 ?? 0) }
      result(out)
    }
  }

  /// One quantity sample reduced to epoch-ms bounds + value, for
  /// the per-session enrichment bucketing below.
  private struct TimedValue {
    let startMs: Int64
    let endMs: Int64
    let value: Double
  }

  private func timedValues(_ samples: [HKQuantitySample]?, unit: HKUnit) -> [TimedValue] {
    (samples ?? [])
      .map { TimedValue(startMs: epochMs($0.startDate), endMs: epochMs($0.endDate),
                        value: $0.quantity.doubleValue(for: unit)) }
      .sorted { $0.startMs < $1.startMs }
  }

  /// First index whose startMs >= key (values sorted by startMs).
  private func lowerBound(_ values: [TimedValue], _ key: Int64) -> Int {
    var lo = 0
    var hi = values.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if values[mid].startMs < key { lo = mid + 1 } else { hi = mid }
    }
    return lo
  }

  /// Sum of the FULL value of every sample whose [start, end)
  /// interval intersects [startMs, endMs) (Kotlin
  /// computeEnrichmentFromRecords energy rule); nil when no sample
  /// intersects. `maxDurMs` is the longest sample duration, which
  /// bounds how far before startMs an intersecting sample can start.
  private func intersectingSum(
    _ values: [TimedValue], maxDurMs: Int64, startMs: Int64, endMs: Int64
  ) -> Double? {
    let lo = lowerBound(values, startMs - maxDurMs)
    let hi = lowerBound(values, endMs)
    var sum = 0.0
    var any = false
    if lo < hi {
      for i in lo..<hi where values[i].endMs > startMs {
        sum += values[i].value
        any = true
      }
    }
    return any ? sum : nil
  }

  /// HKWorkoutActivityType → Health Connect EXERCISE_TYPE_* int
  /// (the Dart label table kWorkoutExerciseTypeLabels). Unmapped →
  /// 0 (OTHER_WORKOUT, Dart label 'Workout') — always safe.
  /// HealthKit has no ice-skating case (skatingSports stays 0), and
  /// underwaterDiving (iOS 17+, above this plugin's iOS 15 floor) is
  /// deliberately not referenced. Swimming splits on the workout's
  /// HKMetadataKeySwimmingLocationType metadata (HKWorkout carries
  /// no swimmingLocationType property; only the configuration does).
  private func healthConnectExerciseType(_ type: HKWorkoutActivityType, workout: HKWorkout) -> Int {
    switch type {
    case .running: return 56
    case .walking: return 79
    case .cycling: return 8
    case .swimming:
      let location = (workout.metadata?[HKMetadataKeySwimmingLocationType] as? NSNumber)?.intValue
      return location == HKWorkoutSwimmingLocationType.openWater.rawValue ? 73 : 74
    case .functionalStrengthTraining: return 70
    case .traditionalStrengthTraining: return 70
    case .yoga: return 83
    case .hiking: return 37
    case .rowing: return 53
    case .elliptical: return 25
    case .stairClimbing: return 68
    case .stairs: return 68
    case .stepTraining: return 69
    case .tennis: return 76
    case .basketball: return 5
    case .soccer: return 64
    case .americanFootball: return 28
    case .australianFootball: return 29
    case .baseball: return 4
    case .softball: return 65
    case .volleyball: return 78
    case .hockey: return 38
    case .crossCountrySkiing: return 61
    case .downhillSkiing: return 61
    case .snowboarding: return 62
    case .boxing: return 11
    case .kickboxing: return 44
    case .martialArts: return 44
    case .wrestling: return 44
    case .dance: return 16
    case .cardioDance: return 16
    case .pilates: return 48
    case .barre: return 48
    case .coreTraining: return 13
    case .flexibility: return 71
    case .highIntensityIntervalTraining: return 36
    case .mixedMetabolicCardioTraining: return 36
    case .badminton: return 2
    case .tableTennis: return 75
    case .squash: return 66
    case .racquetball: return 50
    case .cricket: return 14
    case .golf: return 32
    case .sailing: return 58
    case .paddleSports: return 46
    case .climbing: return 51
    case .fencing: return 27
    case .gymnastics: return 34
    case .handball: return 35
    case .rugby: return 55
    case .wheelchairWalkPace: return 82
    case .wheelchairRunPace: return 82
    case .handCycling: return 82
    // equestrianSports, crossTraining, mindAndBody, skatingSports
    // and everything else: OTHER_WORKOUT.
    default: return 0
    }
  }

  /// Workout sync (Apple Push Phase 1) — the RICH exercise-session
  /// read, the iOS sibling of the Kotlin `readExerciseSessionsRich`
  /// (NATIVE.md §5). Window = historyWindow(days:) (the
  /// readExerciseSessions window). Dart shape: a bare list sorted
  /// ascending by start, each item carrying ALL 17 keys (NSNull =
  /// absent): startMs, endMs, exerciseType, title, notes, hcId,
  /// clientRecordId, clientRecordVersion, dataOrigin,
  /// lastModifiedMs, recordingMethod, startZoneOffsetSec,
  /// endZoneOffsetSec, kcalActive, kcalTotal, hrAvg, hrMax.
  /// HealthKit has no title / notes / client-record identity /
  /// last-modified stamp / recording method / zone offsets → null
  /// (WorkoutSession.tryParse defaults the ints to 0; lastModifiedMs
  /// is deliberately NOT substituted with endDate). hcId = the
  /// workout UUID; dataOrigin = the source bundle identifier.
  ///
  /// Enrichment (Kotlin computeEnrichmentFromRecords parity), read
  /// ONCE over the sessions span [min start, max end):
  /// - hrAvg/hrMax: HR samples with start in [startMs, endMs),
  ///   bpm rounded, bpm ≤ 0 dropped first; ≤ 0 or none → null.
  /// - kcalActive: full energy of every active-energy sample that
  ///   INTERSECTS the window, rounded once; ≤ 0 → null. When no
  ///   active sample intersects, the workout's own active energy
  ///   (statistics(for:) on iOS 16+, else totalEnergyBurned) is
  ///   the fallback.
  /// - kcalTotal: intersecting active + basal, present when either
  ///   leg has an intersecting sample; null when both energy legs
  ///   are empty (a workout-fallback kcalActive carries no basal
  ///   evidence) and null when either energy READ failed (a total
  ///   missing one leg would be mislabeled).
  /// Failure isolation: each enrichment read degrades independently
  /// to nulls; any enrichment failure turns the result into the
  /// envelope {items, partialError: <first failure's class>} (leg
  /// order HR, active, basal). The session read itself failing is
  /// EXERCISE_SESSIONS_RICH_READ_FAILED, never the envelope.
  private func readExerciseSessionsRich(days: Int, result: @escaping FlutterResult) {
    let (start, end) = historyWindow(days: days)
    querySamples(type: HKObjectType.workoutType(), start: start, end: end) { samples, error in
      if let error = error {
        self.fail(result, code: "EXERCISE_SESSIONS_RICH_READ_FAILED",
                  message: "Could not read exercise sessions.", error: error)
        return
      }
      let workouts = ((samples as? [HKWorkout]) ?? []).sorted { $0.startDate < $1.startDate }
      if workouts.isEmpty {
        result([] as [[String: Any]])
        return
      }
      let spanStart = workouts.map { $0.startDate }.min() ?? start
      let spanEnd = workouts.map { $0.endDate }.max() ?? end
      self.enrichWorkouts(workouts, spanStart: spanStart, spanEnd: spanEnd, result: result)
    }
  }

  private func enrichWorkouts(
    _ workouts: [HKWorkout], spanStart: Date, spanEnd: Date,
    result: @escaping FlutterResult
  ) {
    let lock = DispatchQueue(label: "healthkit_bridge.exercise_rich")
    let group = DispatchGroup()
    var hr: [TimedValue] = []
    var active: [TimedValue] = []
    var basal: [TimedValue] = []
    // Leg order: 0 = HR, 1 = active energy, 2 = basal energy.
    var legErrors: [Int: String] = [:]
    let bpmUnit = HKUnit.count().unitDivided(by: .minute())

    group.enter()
    quantitySamples(identifier: .heartRate, start: spanStart, end: spanEnd) { samples, error in
      if let error = error {
        lock.sync { legErrors[0] = self.errorClass(error) }
      } else {
        let values = self.timedValues(samples, unit: bpmUnit)
        lock.sync { hr = values }
      }
      group.leave()
    }

    let energyLegs: [(index: Int, identifier: HKQuantityTypeIdentifier)] = [
      (1, .activeEnergyBurned), (2, .basalEnergyBurned),
    ]
    for leg in energyLegs {
      guard let type = HKQuantityType.quantityType(forIdentifier: leg.identifier) else { continue }
      group.enter()
      // Not strict-start: a sample that began before the span but
      // overlaps it still intersects a session window.
      querySamples(type: type, start: spanStart, end: spanEnd, strictStart: false) { samples, error in
        if let error = error {
          lock.sync { legErrors[leg.index] = self.errorClass(error) }
        } else {
          let values = self.timedValues(samples as? [HKQuantitySample], unit: .kilocalorie())
          lock.sync {
            if leg.index == 1 { active = values } else { basal = values }
          }
        }
        group.leave()
      }
    }

    group.notify(queue: DispatchQueue.main) {
      let activeFailed = legErrors[1] != nil
      let basalFailed = legErrors[2] != nil
      let activeMaxDur = active.map { $0.endMs - $0.startMs }.max() ?? 0
      let basalMaxDur = basal.map { $0.endMs - $0.startMs }.max() ?? 0
      let activeType = HKQuantityType.quantityType(forIdentifier: .activeEnergyBurned)

      // Sample-derived enrichment per UNIQUE session window.
      struct WindowEnrichment {
        let hrAvg: Int?
        let hrMax: Int?
        let activeSum: Double?
        let basalSum: Double?
      }
      var cache: [String: WindowEnrichment] = [:]

      func nullable(_ v: Int?) -> Any {
        if let v = v { return v }
        return NSNull()
      }

      var items: [[String: Any]] = []
      for workout in workouts {
        let s = self.epochMs(workout.startDate)
        let e = self.epochMs(workout.endDate)
        let key = "\(s)-\(e)"
        let w: WindowEnrichment
        if let cached = cache[key] {
          w = cached
        } else {
          let lo = self.lowerBound(hr, s)
          let hi = self.lowerBound(hr, e)
          var bpms: [Int] = []
          if lo < hi {
            for i in lo..<hi {
              let bpm = Int(hr[i].value.rounded())
              if bpm > 0 { bpms.append(bpm) }
            }
          }
          var hrAvg: Int? = nil
          var hrMax: Int? = nil
          if !bpms.isEmpty {
            let mean = Int((Double(bpms.reduce(0, +)) / Double(bpms.count)).rounded())
            hrAvg = mean > 0 ? mean : nil
            let mx = bpms.max() ?? 0
            hrMax = mx > 0 ? mx : nil
          }
          w = WindowEnrichment(
            hrAvg: hrAvg, hrMax: hrMax,
            activeSum: self.intersectingSum(active, maxDurMs: activeMaxDur, startMs: s, endMs: e),
            basalSum: self.intersectingSum(basal, maxDurMs: basalMaxDur, startMs: s, endMs: e))
          cache[key] = w
        }

        var kcalActive: Int? = nil
        if let a = w.activeSum {
          let r = Int(a.rounded())
          kcalActive = r > 0 ? r : nil
        } else {
          // No intersecting active sample: the workout's own energy.
          var fallback: Double? = nil
          if #available(iOS 16.0, *), let activeType = activeType {
            fallback = workout.statistics(for: activeType)?.sumQuantity()?.doubleValue(for: .kilocalorie())
          }
          if fallback == nil {
            fallback = workout.totalEnergyBurned?.doubleValue(for: .kilocalorie())
          }
          if let f = fallback, f > 0 {
            let r = Int(f.rounded())
            kcalActive = r > 0 ? r : nil
          }
        }

        var kcalTotal: Int? = nil
        if !activeFailed && !basalFailed && (w.activeSum != nil || w.basalSum != nil) {
          let r = Int(((w.activeSum ?? 0) + (w.basalSum ?? 0)).rounded())
          kcalTotal = r > 0 ? r : nil
        }

        items.append([
          "startMs": s,
          "endMs": e,
          "exerciseType": self.healthConnectExerciseType(workout.workoutActivityType, workout: workout),
          "title": NSNull(),
          "notes": NSNull(),
          "hcId": workout.uuid.uuidString,
          "clientRecordId": NSNull(),
          "clientRecordVersion": NSNull(),
          "dataOrigin": workout.sourceRevision.source.bundleIdentifier,
          "lastModifiedMs": NSNull(),
          "recordingMethod": NSNull(),
          "startZoneOffsetSec": NSNull(),
          "endZoneOffsetSec": NSNull(),
          "kcalActive": nullable(kcalActive),
          "kcalTotal": nullable(kcalTotal),
          "hrAvg": nullable(w.hrAvg),
          "hrMax": nullable(w.hrMax),
        ])
      }
      items.sort { ($0["startMs"] as? Int64 ?? 0) < ($1["startMs"] as? Int64 ?? 0) }

      if let firstLeg = legErrors.keys.sorted().first, let partial = legErrors[firstLeg] {
        result(["items": items, "partialError": partial] as [String: Any])
      } else {
        result(items)
      }
    }
  }

  // MARK: - Wrapped year aggregates (Apple Push Phase 1)

  /// Stage minutes under the sum-then-truncate rule: the RAW stage
  /// intervals' milliseconds are summed first and truncated to whole
  /// minutes ONCE per stage total (unlike mergedMinutes, which
  /// truncates per merged interval).
  private func stageMinutesSummed(_ intervals: [(start: Date, end: Date)]) -> Int {
    let totalMs = intervals.reduce(0.0) { acc, iv in
      let ms = iv.end.timeIntervalSince(iv.start) * 1000
      return ms > 0 ? acc + ms : acc
    }
    return Int(totalMs / 60000)
  }

  /// Wrapped device aggregates for one calendar year — the iOS
  /// sibling of the Kotlin `readWrappedYearAggregates`, parsed by
  /// Dart `HealthConnectWrappedSource.readYear`. Window = [Jan 1
  /// local start-of-day, next Jan 1 local start-of-day).
  /// Dart shape (ALL FIVE keys always present):
  /// {sleepSessions: [{startMs, endMs, remMinutes, deepMinutes,
  ///   awakeCount, asleepMinutes}],
  ///  exerciseSessions: [{startMs, endMs}],
  ///  distanceMeters: Int | null,
  ///  hourlyHr: [{hourStartMs, maxBpm}],
  ///  partialError: String | null}.
  /// Each section is failure-isolated: a failed section ships empty
  /// (distance: null) and partialError carries the FIRST failed
  /// section's error class (section order sleep, exercise, distance,
  /// hourlyHr); the others still ship. This method NEVER answers a
  /// FlutterError — the Dart sync is failure-silent around it.
  /// - Sleep: clusters (clusterSleep) over a query widened one day
  ///   back, kept when they overlap the window; REM/deep/awake
  ///   minutes sum-then-truncate; awakeCount = number of awake
  ///   segments; asleep = whole span minutes − awake minutes.
  ///   Pre-iOS 16 stage-less sessions yield rem/deep 0 naturally.
  /// - Distance: cumulative sums of walking/running + cycling +
  ///   swimming + wheelchair (meters); null when the total is ≤ 0.
  /// - Heart: hourly discrete-max buckets, Calendar-anchored at the
  ///   window start (the DST rule of queryStatisticsCollection);
  ///   a bucket ships only when its max exists and is > 0.
  private func readWrappedYearAggregates(year: Int, result: @escaping FlutterResult) {
    var comps = DateComponents()
    comps.year = year
    comps.month = 1
    comps.day = 1
    var nextComps = DateComponents()
    nextComps.year = year + 1
    nextComps.month = 1
    nextComps.day = 1
    guard let jan1 = calendar.date(from: comps),
          let nextJan1 = calendar.date(from: nextComps) else {
      result([
        "sleepSessions": [] as [[String: Any]],
        "exerciseSessions": [] as [[String: Any]],
        "distanceMeters": NSNull(),
        "hourlyHr": [] as [[String: Any]],
        "partialError": "InvalidWindow",
      ] as [String: Any])
      return
    }
    let windowStart = calendar.startOfDay(for: jan1)
    let windowEnd = calendar.startOfDay(for: nextJan1)

    let lock = DispatchQueue(label: "healthkit_bridge.wrapped_year")
    let group = DispatchGroup()
    var sleepOut: [[String: Any]] = []
    var exerciseOut: [[String: Any]] = []
    var distanceTotal = 0.0
    var hourlyOut: [[String: Any]] = []
    // Section order: 0 = sleep, 1 = exercise, 2 = distance, 3 = hourlyHr.
    var sectionErrors: [Int: String] = [:]
    let recordError: (Int, Error) -> Void = { section, error in
      let name = self.errorClass(error)
      lock.sync {
        if sectionErrors[section] == nil { sectionErrors[section] = name }
      }
    }

    // Sleep sessions.
    group.enter()
    sleepSamples(start: windowStart.addingTimeInterval(-86400), end: windowEnd) { samples, error in
      defer { group.leave() }
      if let error = error {
        recordError(0, error)
        return
      }
      let clusters = self.clusterSleep(samples ?? []).filter {
        $0.end > windowStart && $0.start < windowEnd
      }
      var rows: [[String: Any]] = []
      for cluster in clusters {
        let awakeIntervals = self.stageIntervals(cluster, stages: [.awake])
        let awakeMinutes = self.stageMinutesSummed(awakeIntervals)
        let spanMinutes = Int(cluster.end.timeIntervalSince(cluster.start) / 60)
        rows.append([
          "startMs": self.epochMs(cluster.start),
          "endMs": self.epochMs(cluster.end),
          "remMinutes": self.stageMinutesSummed(self.stageIntervals(cluster, stages: [.rem])),
          "deepMinutes": self.stageMinutesSummed(self.stageIntervals(cluster, stages: [.deep])),
          "awakeCount": awakeIntervals.count,
          "asleepMinutes": max(0, spanMinutes - awakeMinutes),
        ])
      }
      rows.sort { ($0["startMs"] as? Int64 ?? 0) < ($1["startMs"] as? Int64 ?? 0) }
      lock.sync { sleepOut = rows }
    }

    // Exercise sessions.
    group.enter()
    querySamples(type: HKObjectType.workoutType(), start: windowStart, end: windowEnd) { samples, error in
      defer { group.leave() }
      if let error = error {
        recordError(1, error)
        return
      }
      var rows: [[String: Any]] = []
      for sample in samples ?? [] {
        rows.append(["startMs": self.epochMs(sample.startDate),
                     "endMs": self.epochMs(sample.endDate)])
      }
      rows.sort { ($0["startMs"] as? Int64 ?? 0) < ($1["startMs"] as? Int64 ?? 0) }
      lock.sync { exerciseOut = rows }
    }

    // Distance (four cumulative sums; any query error fails the
    // whole section — a partial total would understate).
    let distanceIdentifiers: [HKQuantityTypeIdentifier] = [
      .distanceWalkingRunning, .distanceCycling, .distanceSwimming, .distanceWheelchair,
    ]
    for identifier in distanceIdentifiers {
      guard let type = HKQuantityType.quantityType(forIdentifier: identifier) else { continue }
      group.enter()
      queryStatisticsSum(type: type, unit: .meter(), start: windowStart, end: windowEnd) { value, error in
        defer { group.leave() }
        if let error = error {
          // No samples of this type is absence, not a failure.
          if !self.isNoDataError(error) { recordError(2, error) }
          return
        }
        if let value = value {
          lock.sync { distanceTotal += value }
        }
      }
    }

    // Hourly heart-rate max buckets.
    if let hrType = HKQuantityType.quantityType(forIdentifier: .heartRate) {
      group.enter()
      let unit = HKUnit.count().unitDivided(by: .minute())
      queryStatisticsCollection(
        type: hrType, options: [.discreteMax], start: windowStart, end: windowEnd,
        interval: DateComponents(hour: 1)
      ) { stats, error in
        defer { group.leave() }
        if let error = error {
          recordError(3, error)
          return
        }
        var rows: [[String: Any]] = []
        for statistics in stats ?? [] {
          guard let maxBpm = statistics.maximumQuantity()?.doubleValue(for: unit),
                maxBpm > 0 else { continue }
          let maxInt = Int(maxBpm.rounded())
          if maxInt <= 0 { continue }
          rows.append(["hourStartMs": self.epochMs(statistics.startDate), "maxBpm": maxInt])
        }
        rows.sort { ($0["hourStartMs"] as? Int64 ?? 0) < ($1["hourStartMs"] as? Int64 ?? 0) }
        lock.sync { hourlyOut = rows }
      }
    }

    group.notify(queue: DispatchQueue.main) {
      let distanceFailed = sectionErrors[2] != nil
      let distance: Any
      if !distanceFailed && distanceTotal > 0 {
        distance = Int(distanceTotal.rounded())
      } else {
        distance = NSNull()
      }
      let partial: Any
      if let firstSection = sectionErrors.keys.sorted().first,
         let name = sectionErrors[firstSection] {
        partial = name
      } else {
        partial = NSNull()
      }
      result([
        "sleepSessions": sleepOut,
        "exerciseSessions": exerciseOut,
        "distanceMeters": distance,
        "hourlyHr": hourlyOut,
        "partialError": partial,
      ] as [String: Any])
    }
  }

  // MARK: - Sleep (chunk 3)

  private enum SleepStage {
    case inBed, asleepUnspecified, awake, core, deep, rem, other
  }

  /// Stage classification with the design §4 mapping:
  /// asleepCore → light (core), asleepDeep → deep, asleepREM → REM,
  /// awake → awake. The stage cases exist only on iOS 16+; on
  /// iOS 15 every sample is inBed / asleepUnspecified / awake,
  /// which is exactly the pre-iOS 16 stage-less shape.
  private func sleepStage(of sample: HKCategorySample) -> SleepStage {
    if #available(iOS 16.0, *) {
      switch HKCategoryValueSleepAnalysis(rawValue: sample.value) {
      case .some(.inBed): return .inBed
      case .some(.asleepUnspecified): return .asleepUnspecified
      case .some(.awake): return .awake
      case .some(.asleepCore): return .core
      case .some(.asleepDeep): return .deep
      case .some(.asleepREM): return .rem
      default: return .other
      }
    }
    switch sample.value {
    case HKCategoryValueSleepAnalysis.inBed.rawValue: return .inBed
    // Raw value 1 is `asleep` (renamed `asleepUnspecified` in
    // iOS 16; the named case is iOS 16+ in current SDKs, so the
    // pre-16 branch compares the raw value directly).
    case 1: return .asleepUnspecified
    case HKCategoryValueSleepAnalysis.awake.rawValue: return .awake
    default: return .other
    }
  }

  private struct SleepCluster {
    var start: Date
    var end: Date
    var samples: [HKCategorySample]
  }

  /// HealthKit has no session object: a session is a contiguous
  /// cluster of sleep samples (a new cluster starts when the gap
  /// from the previous sample's end exceeds 90 minutes). The
  /// cluster span is the in-bed/asleep span; its date is the
  /// wake/end date (design §4).
  private func clusterSleep(_ samples: [HKCategorySample]) -> [SleepCluster] {
    let sorted = samples.sorted { $0.startDate < $1.startDate }
    var clusters: [SleepCluster] = []
    for sample in sorted {
      if let last = clusters.last,
         sample.startDate.timeIntervalSince(last.end) <= 90 * 60 {
        clusters[clusters.count - 1].end = max(last.end, sample.endDate)
        clusters[clusters.count - 1].samples.append(sample)
      } else {
        clusters.append(SleepCluster(start: sample.startDate, end: sample.endDate, samples: [sample]))
      }
    }
    return clusters
  }

  private func stageIntervals(
    _ cluster: SleepCluster, stages: [SleepStage]
  ) -> [(start: Date, end: Date)] {
    cluster.samples
      .filter { stages.contains(sleepStage(of: $0)) }
      .map { (start: $0.startDate, end: $0.endDate) }
  }

  private func sleepSamples(
    start: Date, end: Date,
    completion: @escaping ([HKCategorySample]?, Error?) -> Void
  ) {
    guard let type = HKCategoryType.categoryType(forIdentifier: .sleepAnalysis) else {
      completion(nil, nil)
      return
    }
    querySamples(type: type, start: start, end: end) { samples, error in
      completion(samples as? [HKCategorySample], error)
    }
  }

  /// Raw sessions over the history window, shipped faithfully for
  /// Dart's `summarizeSleepSessions` — the exact Kotlin payload:
  /// {date: wake/end local date, startMs, endMs, awake: [[startMs,
  /// endMs], ...], deep: [[startMs, endMs], ...]}, stage intervals
  /// raw (unmerged, unclamped). Pre-iOS 16 stage-less sessions map
  /// with EMPTY awake/deep lists — totals still compute in Dart.
  /// (The bridge payload carries awake + deep only, exactly like
  /// Kotlin; the core/REM stage detail crosses via readSleepStages.)
  private func readSleepHistory(days: Int, result: @escaping FlutterResult) {
    let (start, end) = historyWindow(days: days)
    // Widen the query by a day so a session that started the prior
    // evening is whole; clusters ending at/before the window start
    // are dropped below.
    let queryStart = start.addingTimeInterval(-86400)
    sleepSamples(start: queryStart, end: end) { samples, error in
      if let error = error {
        self.fail(result, code: "SLEEP_HISTORY_READ_FAILED",
                  message: "Could not read sleep history.", error: error)
        return
      }
      let clusters = self.clusterSleep(samples ?? []).filter { $0.end > start }
      var out: [[String: Any]] = []
      for cluster in clusters {
        let awake: [[Int64]] = self.stageIntervals(cluster, stages: [.awake])
          .map { [self.epochMs($0.start), self.epochMs($0.end)] }
        let deep: [[Int64]] = self.stageIntervals(cluster, stages: [.deep])
          .map { [self.epochMs($0.start), self.epochMs($0.end)] }
        out.append([
          "date": self.dateString(of: cluster.end),
          "startMs": self.epochMs(cluster.start),
          "endMs": self.epochMs(cluster.end),
          "awake": awake,
          "deep": deep,
        ])
      }
      out.sort {
        let d0 = $0["date"] as? String ?? ""
        let d1 = $1["date"] as? String ?? ""
        if d0 != d1 { return d0 < d1 }
        return ($0["startMs"] as? Int64 ?? 0) < ($1["startMs"] as? Int64 ?? 0)
      }
      result(out)
    }
  }

  /// Single-day sleep minutes under the founder's summed-bouts
  /// rule (Kotlin contract): sessions attributed by wake date;
  /// asleep = session minus merged awake, unioned across the
  /// night's sessions; total whole minutes computed once from
  /// milliseconds. Null when no session ends that day.
  private func readSleepMinutes(dateStr: String?, result: @escaping FlutterResult) {
    let requested = localDate(of: dateStr)
    let (startOfDay, endOfDay) = dayRange(of: dateStr)
    let queryStart = startOfDay.addingTimeInterval(-86400)
    sleepSamples(start: queryStart, end: endOfDay) { samples, error in
      if let error = error {
        self.fail(result, code: "SLEEP_READ_FAILED",
                  message: "Could not read sleep session.", error: error)
        return
      }
      let requestedStr = self.dateString(of: requested)
      let candidates = self.clusterSleep(samples ?? [])
        .filter { self.dateString(of: $0.end) == requestedStr }
      if candidates.isEmpty {
        result(nil)
        return
      }
      var asleepPieces: [(start: Date, end: Date)] = []
      for cluster in candidates {
        asleepPieces += self.subtractAwake(
          sessionStart: cluster.start, sessionEnd: cluster.end,
          awake: self.stageIntervals(cluster, stages: [.awake]))
      }
      let totalMs = self.mergeIntervals(asleepPieces)
        .reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) * 1000 }
      result(Int(totalMs / 60000))
    }
  }

  /// Per-stage breakdown for the Sleep Profile screen. Dart shape:
  /// {minutesAsleep, deepMinutes, lightMinutes, remMinutes,
  /// efficiency} — the longest session ending in the Kotlin window
  /// (startOfDay, endOfDay + 12h) wins. Stage minutes come from
  /// merged stage intervals: asleepCore → light, asleepDeep →
  /// deep, asleepREM → rem; efficiency = asleep ÷ in-bed × 100.
  ///
  /// Stage-less sessions (pre-iOS 16: inBed/asleep only, no
  /// core/deep/REM samples): the three stage keys are OMITTED, so
  /// the Dart parser yields null stage fields — never 0-as-data
  /// (design §4) — while minutesAsleep and efficiency still
  /// compute. A stage key is likewise omitted when that stage has
  /// no intervals in a staged session.
  private func readSleepStages(dateStr: String?, result: @escaping FlutterResult) {
    let (startOfDay, endOfDay) = dayRange(of: dateStr)
    let windowEnd = endOfDay.addingTimeInterval(12 * 3600)
    let queryStart = startOfDay.addingTimeInterval(-86400)
    sleepSamples(start: queryStart, end: windowEnd) { samples, error in
      if let error = error {
        self.fail(result, code: "SLEEP_STAGES_READ_FAILED",
                  message: "Could not read sleep stages.", error: error)
        return
      }
      let candidates = self.clusterSleep(samples ?? []).filter {
        $0.end > startOfDay && $0.end < windowEnd
      }
      guard let session = candidates.max(by: {
        $0.end.timeIntervalSince($0.start) < $1.end.timeIntervalSince($1.start)
      }) else {
        result(nil)
        return
      }
      let awakeMinutes = self.mergedMinutes(self.stageIntervals(session, stages: [.awake]))
      let timeInBed = Int(session.end.timeIntervalSince(session.start) / 60)
      let totalAsleep = timeInBed - awakeMinutes
      let efficiency = timeInBed > 0 ? Int(Double(totalAsleep) / Double(timeInBed) * 100) : 0
      var out: [String: Any] = [
        "minutesAsleep": totalAsleep,
        "efficiency": efficiency,
      ]
      let deep = self.stageIntervals(session, stages: [.deep])
      if !deep.isEmpty { out["deepMinutes"] = self.mergedMinutes(deep) }
      let light = self.stageIntervals(session, stages: [.core])
      if !light.isEmpty { out["lightMinutes"] = self.mergedMinutes(light) }
      let rem = self.stageIntervals(session, stages: [.rem])
      if !rem.isEmpty { out["remMinutes"] = self.mergedMinutes(rem) }
      result(out)
    }
  }

  #endif
}
