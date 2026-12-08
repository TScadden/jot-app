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
/// profile (network-backed); the score path is synchronous and
/// store-only. So the age is RECORDED here whenever TabsBackend
/// serves a sync pull for a signed-in session (in-memory,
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

/// Ship marker for the unified prior path. It is the KEY of the
/// recorded-age slot below: written by [recordSleepPriorProfile]
/// (every served sync pull) and read by [currentSleepPriorMinutes]
/// (every score computation), so it lives on executed production
/// code and cannot be tree-shaken.
const String sleepPriorUnifiedMarker = 'sleep_prior_unified_v1';

/// The recorded profile age, keyed by [sleepPriorUnifiedMarker].
/// Absent = unknown age.
final Map<String, int> _recordedAge = {};

int _generation = 0;

/// Bumped by every [clearSleepPriorProfileAge] (sign-out). A
/// caller that starts an async profile fetch captures it first and
/// passes it to [recordSleepPriorProfile]; a clear that lands while
/// the fetch is in flight makes the record a no-op — a synchronous
/// check-and-write, so no await can reopen the window.
int get sleepPriorGeneration => _generation;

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
/// network failure is not evidence the age changed. When
/// [generation] is given and a clear has happened since it was
/// captured, nothing is recorded.
void recordSleepPriorProfile(Map<String, dynamic>? profile, {int? generation}) {
  if (profile == null) return;
  if (generation != null && generation != _generation) return;
  final age = sleepPriorAgeFromProfile(profile);
  if (age == null) {
    _recordedAge.remove(sleepPriorUnifiedMarker);
  } else {
    _recordedAge[sleepPriorUnifiedMarker] = age;
  }
}

/// Forgets the recorded age (sign-out; test isolation).
void clearSleepPriorProfileAge() {
  _generation++;
  _recordedAge.remove(sleepPriorUnifiedMarker);
}

/// The prior the Daily Score path uses right now: the recorded
/// profile age's band prior when known, else the unknown-age
/// fallback (480).
int currentSleepPriorMinutes() =>
    sleepPriorMinutesForAge(_recordedAge[sleepPriorUnifiedMarker]);
