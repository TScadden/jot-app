import 'package:tabs_lab/src/data/sleep_need_v2.dart';

/// Score-prior reconciliation (Dec 7, 2026; Sleep Need v2 Vera F2
/// follow-up) — the ONE place that turns the user's profile age
/// into the Sleep Need v2 age prior, shared by both replay
/// surfaces: the Sleep screen and the Daily Score path.
///
/// Before this, the score path always ran on the unknown-age prior
/// (480) while the Sleep screen replayed on the profile age prior
/// (495 for an 18–25 user), so the persisted snapshot baseline and
/// the screen's detail baseline could differ for the same night.
///
/// The profile age is only reachable through the sync-pull
/// profile (`TabsBackend.fetchProfile`), which is network-backed;
/// the score path is synchronous and store-only. So the age is
/// RECORDED here whenever a profile pull lands (in-memory,
/// process-scoped, never persisted, never logged) and READ by
/// [currentSleepPriorMinutes] on the score path. When no profile
/// has landed in this process — cold start before the first pull,
/// the WorkManager background isolate, a failed pull, a profile
/// with no usable age — the prior is exactly the unknown-age
/// fallback (480), i.e. the pre-change behavior.
///
/// Account binding: [clearSleepPriorProfileAge] is called from
/// `SessionStore.clear`, the choke point every sign-out path
/// runs, so one account's age never priors another account's
/// scores.

/// Ship marker for the unified prior path. Referenced by
/// [currentSleepPriorMinutes] (executed on every score
/// computation), so the compiler cannot strip it.
const String sleepPriorUnifiedMarker = 'sleep_prior_unified_v1';

int? _profileAgeYears;

/// The last source tag [currentSleepPriorMinutes] resolved from:
/// `'$sleepPriorUnifiedMarker:age'` when a profile age was in
/// force, `'$sleepPriorUnifiedMarker:unknown'` otherwise. Read by
/// tests; carries no personal data (never the age itself).
String lastSleepPriorSource = '';

/// Parses a profile's `age` the same way for every surface: a
/// positive number → its integer years; anything else → null
/// (unknown).
int? sleepPriorAgeFromProfile(Map<String, dynamic>? profile) {
  final age = profile?['age'];
  if (age is num && age > 0) return age.toInt();
  return null;
}

/// The Sleep Need v2 prior for a (possibly unknown) age: the
/// age-band prior when known, else [sleepNeedPriorUnknownAge].
int sleepPriorMinutesForAge(int? ageYears) => ageYears == null
    ? sleepNeedPriorUnknownAge
    : sleepNeedPriorForAge(ageYears);

/// Records the age carried by a freshly pulled [profile]. A
/// profile with no usable age clears the recorded age (the user
/// may have removed it), so the score path falls back to 480.
/// A null [profile] (failed pull) leaves the record untouched — a
/// network failure is not evidence the age changed.
void recordSleepPriorProfile(Map<String, dynamic>? profile) {
  if (profile == null) return;
  _profileAgeYears = sleepPriorAgeFromProfile(profile);
}

/// Forgets the recorded age (sign-out; test isolation).
void clearSleepPriorProfileAge() {
  _profileAgeYears = null;
}

/// The prior the Daily Score path uses right now: the recorded
/// profile age's band prior when known, else the unknown-age
/// fallback (480).
int currentSleepPriorMinutes() {
  final age = _profileAgeYears;
  lastSleepPriorSource =
      '$sleepPriorUnifiedMarker:${age == null ? 'unknown' : 'age'}';
  return sleepPriorMinutesForAge(age);
}
