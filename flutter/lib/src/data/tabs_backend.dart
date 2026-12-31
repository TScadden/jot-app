import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/daily_score_sync.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/voice_input.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/medication_change_events.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/sleep_prior_source.dart';
import 'package:tabs_lab/src/data/streak_engine.dart';

/// Round 13 — authenticated reads against the Tabs backend.
/// Round 18 — extended: full sync-pull cache, profile blobs, friends,
/// AI POST helper.
///
/// Follows the `auth_api.dart` patterns: mockable [http.Client], 20s
/// timeout, HTTPS hard-coded (`https://api.jottracker.com`, no http
/// fallback), generic network errors. The session token lives ONLY in
/// [SessionStore] (secure storage) and the Bearer header — never logged,
/// printed, or included in any error.
///
/// Endpoints (all Bearer):
/// - `GET /api/sync/pull` — the master read: streak
///   (`profile.currentStreak`/`bestStreak`), log-entry timestamps
///   (`entries[].timestamp`, epoch ms), manual BP logs
///   (`profile.manualBloodPressureLogs`, a JSON string), plus profile
///   JSON-string blobs for medications, conditions, reminders,
///   userLists, focusState, and `isUnlimited`.
/// - `GET /api/habits` — habits with `logs` date strings.
/// - `GET /api/friends/list`, `GET /api/friends/notifications` —
///   community.
/// - `POST /api/ai/*` — AI-backed tools (food, tips, coach).
///
/// Any failure — no token, non-200, malformed body, transport error —
/// yields the honest empty outcome: null / empty lists. The UI turns
/// those into "--"/empty states; nothing is invented.

/// How an authenticated send ended without an HTTP response
/// (report-pdf fix): the classification [TabsBackend.postAiDetailed]
/// plumbs to the report pipeline so its failure reason is truthful
/// (Juno Ruling 3). Server/exception text is never part of it.
enum AiTransportFailure {
  /// The transport's own timeout fired before any response.
  timeout,

  /// A request was attempted, no HTTP response arrived, and the
  /// attempt did not time out (socket/DNS/TLS/client failure).
  noResponse,

  /// No request was attempted: there is no stored session token.
  noSession,

  /// VC 100129 (R-1 F2): the attempt failed BEFORE dispatch —
  /// the request body could not be encoded, or the stored
  /// session token could not be read. No network was involved;
  /// this must never be recorded as a connection failure.
  preDispatch,
}

/// Package B (Juno ruling, Dec 11, 2026): how one habit check-in
/// write ended, classified by failure class so the Habits screen
/// can pick the true failure copy. Only the Habits screen's two
/// check-in writes use it (see [TabsBackend.logHabitDetailed],
/// [TabsBackend.postLogEntriesDetailed],
/// [TabsBackend.deleteLogEntryDetailed]); every other caller keeps
/// its plain bool.
enum HabitWriteOutcome {
  /// Any 2xx response. A 201/204 is success, never a refusal.
  success,

  /// Ruling case 7: a response came back with a status that is
  /// not success and is not a 401 (400, 403, 404, 409, 422, 429,
  /// 5xx). The server refused the write.
  refused,

  /// Ruling cases 1-6: no answer came back, or no request could
  /// be sent (transport failure, timeout, no session, pre-dispatch
  /// fault), or a 401 the refresh path could not clear.
  noAnswer,
}

class _HabitSnapshot {
  final List<HabitDto> habits;
  final DateTime at;
  final int epoch;
  final Map<String, String> replacements;

  const _HabitSnapshot(this.habits, this.at, this.epoch, this.replacements);

  _HabitSnapshot withHabits(List<HabitDto> habits) =>
      _HabitSnapshot(habits, at, epoch, replacements);
}

/// VC 100131 (Round 3) — the outcome of a report-result pickup
/// (`GET /api/ai/report/result/:generationId`, owner-authenticated):
/// the server holds a detached generation's outcome under the
/// client's stable `reportGenerationId`, so a generation whose
/// POST socket died can still be collected. Sealed: every caller
/// handles every shape. Mapping is by HTTP status FIRST, the
/// body's `status` field SECOND (see
/// [TabsBackend.fetchReportPickup]).
sealed class ReportPickupOutcome {
  const ReportPickupOutcome();
}

/// 200 — the held narrative. Fetch-once server-side: the row is
/// gone after a successful delivery, so a later pickup of the
/// same identity answers not-found.
class PickupReady extends ReportPickupOutcome {
  /// The finished narrative, byte-identical to the POST success
  /// body's `result`. Empty when the held result is a unified
  /// envelope (below) — envelope reports carry no narrative.
  final String result;

  /// Unified Report held envelope (server deploy B shape
  /// `{v: 2, computedMetrics}`): the parsed computedMetrics
  /// object when the held result was an envelope instead of a
  /// legacy narrative string. Tolerant reading (DESIGN-SERVER
  /// §5): legacy string results and envelope results both
  /// complete a generation; the consumer renders from whichever
  /// the row carried.
  final Map<String, dynamic>? computedMetrics;

  /// Server completion time, when the body carried one
  /// (`completedAt`, ISO-8601 or epoch ms); informational only.
  final DateTime? completedAt;
  const PickupReady(this.result, {this.completedAt, this.computedMetrics});

  bool get isUnified => computedMetrics != null;
}

/// 202 — the detached generation is still running server-side;
/// the caller polls. [retryAfterMs] is the server's hint, when
/// present (the pipeline's poll cadence is its own).
class PickupRunning extends ReportPickupOutcome {
  final int? retryAfterMs;
  const PickupRunning({this.retryAfterMs});
}

/// The stored mapped failure: the generation finished and
/// failed; the server stored ONLY the mapped HTTP status + the
/// generic mapped string. The pipeline records this through the
/// existing AiFailure mapping (status only — [error] is never
/// rendered, exactly like POST serverError).
class PickupFailed extends ReportPickupOutcome {
  final int httpStatus;
  final String? error;
  const PickupFailed(this.httpStatus, {this.error});
}

/// 404 — no such generation for this account: it never reached
/// the server (the pre-dispatch case), was already collected, or
/// never existed. A normal state, NOT an error: callers fall
/// back to a fresh POST with the SAME identity.
class PickupNotFound extends ReportPickupOutcome {
  const PickupNotFound();
}

/// 410 — the generation finished but its held narrative passed
/// the 24 h ceiling and was deleted (content-free tombstone,
/// Juno R8-1). Terminal for that identity: no POST, no retry;
/// the generation ends in the expired presentation state.
class PickupExpired extends ReportPickupOutcome {
  const PickupExpired();
}

/// The pickup ITSELF could not be completed (transport failure,
/// no session, or an unusable response talking to the pickup
/// endpoint). This is NOT a generation failure and must never
/// surface as one: callers fall through to their existing
/// behaviour (a POST dispatch).
class PickupUnreachable extends ReportPickupOutcome {
  const PickupUnreachable();
}

/// VC 100134 Package C — outcome of the authenticated email
/// verification call (`POST /api/auth/verify-email`). Status-first
/// mapping (see [TabsBackend.verifyEmailCode]): 200 is the ONLY
/// distinguishable success; every other definitive server answer
/// collapses to [VerifyEmailRejected] so the client can never
/// become a code-state oracle (Juno §2.2 / Vera R11); transport
/// and 5xx are [VerifyEmailUnreachable].
sealed class VerifyEmailOutcome {
  const VerifyEmailOutcome();
}

class VerifyEmailSuccess extends VerifyEmailOutcome {
  const VerifyEmailSuccess();
}

class VerifyEmailRejected extends VerifyEmailOutcome {
  const VerifyEmailRejected();
}

class VerifyEmailUnreachable extends VerifyEmailOutcome {
  const VerifyEmailUnreachable();
}

/// VC 100134 Package C — outcome of the authenticated resend call
/// (`POST /api/auth/resend-verification`).
sealed class ResendVerificationOutcome {
  const ResendVerificationOutcome();
}

class ResendVerificationSent extends ResendVerificationOutcome {
  const ResendVerificationSent();
}

/// 429 — the server's 60s cooldown (or limiter) is still running;
/// [retryAfterSeconds] is adopted as the new local countdown.
class ResendVerificationCooldown extends ResendVerificationOutcome {
  final int retryAfterSeconds;
  const ResendVerificationCooldown(this.retryAfterSeconds);
}

class ResendVerificationUnreachable extends ResendVerificationOutcome {
  const ResendVerificationUnreachable();
}

/// Any other definitive non-200/non-429 answer — the catch-all
/// failure shape on the screen.
class ResendVerificationFailed extends ResendVerificationOutcome {
  const ResendVerificationFailed();
}

/// One cached sync-pull body plus its memoized entries parse
/// (Home First-Paint package, Nov 24, 2026, F4). The parse is
/// computed at most once per cached body: [parsedEntries] is
/// filled lazily by the first `fetchLogEntryDtos` over this body
/// and shared by every later consumer of the SAME pull. The entry
/// itself is replaced wholesale whenever a new body is cached
/// (TTL expiry, epoch change, invalidation), so a new pull body
/// always re-parses. Callers never receive [parsedEntries]
/// directly — `fetchLogEntryDtos` returns a shallow copy per call
/// so a consumer mutating its list cannot corrupt the shared
/// parse.
class _SyncPullCacheEntry {
  final Map<String, dynamic> body;
  final DateTime at;
  final int epoch;
  List<QuickLogEntry>? parsedEntries;

  _SyncPullCacheEntry({
    required this.body,
    required this.at,
    required this.epoch,
  });
}

class TabsBackend {
  static const String defaultBaseUrl = 'https://api.jottracker.com';
  static const Duration requestTimeout = Duration(seconds: 20);
  // Wrapped's server-side ffmpeg runner may encode for up to 120 seconds.
  // Allow a bounded extra 30 seconds for upload and response overhead.
  static const Duration wrappedVideoRequestTimeout = Duration(seconds: 150);

  // Production full pulls have taken up to 95 seconds. The shared
  // network flight can complete in the background; individual readers
  // still have a bounded 20-second foreground wait.
  static const Duration syncPullNetworkTimeout = Duration(seconds: 120);

  /// The AI report call's dedicated transport budget
  /// ([postAiDetailed] only — every other call keeps the shared
  /// [requestTimeout]). Native caps each report attempt at 60s,
  /// and server evidence for the Oct 22, 2026 incident shows a
  /// successful `/api/ai/report` generation taking up to ~31s:
  /// at the shared 20s the transport killed legitimate in-flight
  /// generations and the failure was then mislabelled
  /// "no connection".
  ///
  /// Phase 3: raised to 90s, the report pipeline's per-attempt
  /// bound (ReportGenerationPipeline.aiAttemptTimeout): the
  /// server is being capped at ~50s per generation attempt with
  /// its own retries, so the client budget must comfortably
  /// exceed ONE full server attempt (1.8× the cap, ~3× the
  /// largest observed successful generation) — a healthy
  /// generation must never be abandoned client-side (Nov 9, 2026:
  /// the server completed a 13,058-char narrative the client had
  /// already walked away from). Whichever of the transport budget
  /// and the pipeline guard fires first, the classification is
  /// the same timeout class.
  static const Duration aiRequestTimeout = Duration(seconds: 90);

  /// R-1 F4 bounds: the refresh path's storage legs and the
  /// wait for an in-flight refresh. A single secure-storage
  /// operation is local and normally sub-second; 10s is far
  /// beyond any legitimate storage latency while still bounding
  /// a wedged Keystore read. The refresh await (45s) covers the
  /// refresh's own 20s network timeout plus its bounded storage
  /// legs with headroom.
  static const Duration refreshStorageTimeout = Duration(seconds: 10);
  static const Duration refreshAwaitTimeout = Duration(seconds: 45);

  /// Logout bounds (logout-sync fix, Nov 24, 2026): [logoutAccount]
  /// is a best-effort revoke on the sign-out path, where the caller
  /// (AccountActions) runs under a seconds-scale deadline — the
  /// refresh path's 10 s storage bound is far too generous there,
  /// and the pre-fix code bounded NEITHER storage read at all, so
  /// one wedged secure-storage channel parked logout forever. A
  /// local storage read is normally sub-second; 1 s is ample. The
  /// request bound covers the no-refresh leg's token read plus its
  /// POST (whose own transport timeout is the shared 20 s — far
  /// beyond what a best-effort revoke may hold sign-out for).
  static const Duration logoutStorageTimeout = Duration(seconds: 1);
  static const Duration logoutRequestTimeout = Duration(seconds: 2);

  /// Round 18 — in-memory cache for the (large) sync pull so the 16
  /// tools share one fetch per session window instead of each firing
  /// their own. Same stale-while-revalidate spirit as the weather
  /// cache: memory-only, never persisted, never logged.
  static const Duration syncPullTtl = Duration(minutes: 5);

  /// Screen-load performance (Oct 26, 2026) — the TTL cache is STATIC
  /// and keyed by base URL, session generation, and token, like the
  /// in-flight slot below. It used to be per-instance, but the app
  /// constructs ~29 [TabsBackend] instances over one session (several
  /// screens mint a new one on every property access), so nearly every
  /// navigation missed the cache and paid a full GET /api/sync/pull.
  /// Each entry records the pull-mutation epoch at which its fetch
  /// STARTED (see [_pullMutationEpoch]): a body whose fetch started
  /// before the latest successful profile push or entry write is
  /// never served as fresh, on ANY instance.
  static final Map<_BackendSessionKey, _SyncPullCacheEntry>
      _syncPullCacheBySession = {};

  /// Counter-mutation durability (Oct 2026) — app-wide profile
  /// mutation epoch. STATIC for the same reason as the Round 31
  /// refresh slot and the Round 60 in-flight pull slot: the app
  /// constructs ~20 [TabsBackend] instances over ONE stored
  /// session, so a per-instance counter could not see a push made
  /// through another instance.
  ///
  /// Every SUCCESSFUL [postSyncProfile] bumps it. A sync-pull fetch
  /// records the epoch when it STARTS; if the epoch has moved by
  /// the time the body lands, that body predates the push, so it is
  /// discarded and the GET is re-issued exactly once (bounded — no
  /// loop) — see [_getSyncPullEpochChecked]. Before this, a GET
  /// that started before a profile push could land after it and be
  /// stamped fresh for the full 5-minute TTL by [fetchSyncPull];
  /// a surface loading from that instance then rendered pre-push
  /// state (the founder's archive/delete "reverting"), and a later
  /// whole-blob save built on that snapshot overwrote the server
  /// and made the revert permanent.
  static int _profileMutationEpoch = 0;

  /// Daily Summary race (Nov 20, 2026) — the ENTRIES twin of
  /// [_profileMutationEpoch]. Every successful [postLogEntries] and
  /// [deleteLogEntry] bumps it: both mutate the pull's `entries`
  /// view exactly as a profile push mutates its `profile` view.
  /// Before this counter existed, the entries path had NO epoch
  /// protection: a pull that started before a completion's POST
  /// could land after it and be stamped fresh for the full TTL,
  /// and a rapid second completion whose fetch joined that
  /// in-flight pull computed its entry id (maxId + 1) from the
  /// pre-post snapshot — allocating the SAME id as the first
  /// completion, whose server row its POST then upserted over.
  /// The first completion was destroyed in the log itself (the
  /// founder's "if I go too fast it doesn't even mark it done").
  /// Habit log posts do NOT bump it: habits are not pull-visible
  /// (separate /api/habits endpoint, own cache) — the habit
  /// completion ENTRY goes through [postLogEntries] and bumps it
  /// there.
  static int _entriesMutationEpoch = 0;

  /// The freshness epoch every sync-pull consumer checks: a pull
  /// body is fresh only for the combined mutation state in which
  /// its fetch started. Profile pushes and entry writes both move
  /// it, so a body that predates EITHER is never served or cached
  /// as fresh after the write lands.
  static int get _pullMutationEpoch =>
      _profileMutationEpoch + _entriesMutationEpoch;

  /// Round 19 — drops the cached sync pull so the next read hits the
  /// server. Called after local writes (log save/repeat/delete,
  /// category add/delete) so counts and lists refresh honestly.
  /// Oct 26, 2026: clears EVERY session entry — the cache is shared
  /// app-wide now, so one instance's write must invalidate for all.
  /// Nov 20, 2026: also drops the IN-FLIGHT slot. Callers already
  /// assume invalidation means the next read starts a NEW fetch;
  /// before this, a pull already in flight (started by any of the
  /// ~29 instances) was handed to the next reader as-is even when
  /// it started before the write that prompted the invalidation.
  /// Dropping the slot cannot strand its awaiters — they hold the
  /// future itself, whose epoch check still guards what it
  /// delivers — and the slot's completion cleanup is
  /// identical()-guarded, so it never removes a newer fetch.
  void invalidateSyncPull() {
    _syncPullCacheBySession.clear();
    _syncPullInFlight.clear();
  }

  Future<_BackendSessionKey?> _sessionKey() async {
    try {
      final auth = await _readRequestSession();
      if (auth == null || !_matchesExpectedGeneration(auth.generation)) {
        return null;
      }
      return (baseUrl: _baseUrl, generation: auth.generation, token: auth.token);
    } catch (_) {
      return null;
    }
  }

  static final _sessionGenerationZoneKey = Object();

  /// Scope all Patterns reads, including the providers' nested sync pulls
  /// and any 401 retry, to the generation captured by the refresher.
  static Future<T> forSession<T>(int generation, Future<T> Function() read) =>
      runZoned(read, zoneValues: {_sessionGenerationZoneKey: generation});

  static bool _matchesExpectedGeneration(int generation, [int? expected]) {
    final scoped = Zone.current[_sessionGenerationZoneKey];
    return (expected == null || expected == generation) &&
        (scoped == null || scoped == generation);
  }

  Future<_RequestSession?> _readRequestSession() =>
      _sessionStore.withCredentials((generation) async {
        if (generation == null) return null;
        final token = await _sessionStore.readToken();
        return token == null || token.trim().isEmpty
            ? null
            : (generation: generation, token: token);
      });

  final http.Client _client;
  final SessionStore _sessionStore;
  late final AuthApiClient _authApi;
  final String _baseUrl;
  final DateTime Function() _refreshClock;

  TabsBackend(
      {http.Client? client,
      SessionStore? sessionStore,
      AuthApiClient? authApi,
      DateTime Function()? refreshClock,
      this._baseUrl = defaultBaseUrl})
      : _client = client ?? http.Client(),
        _sessionStore = sessionStore ?? SessionStore(),
        _refreshClock = refreshClock ?? DateTime.now {
    // Round 31 fix pass (Vera NIT 3): the default AuthApiClient
    // shares this backend's client instead of constructing a
    // second http.Client nobody closes separately.
    _authApi = authApi ?? AuthApiClient(client: _client);
  }

  /// Exposes the stored token check so callers can gate backend reads.
  Future<String?> readToken() => _sessionStore.readToken();

  /// Round 55 — the stored account email, for account-bound local
  /// stores (CoachMemoryStore). Routes through this backend's
  /// session store so callers never construct a second one.
  Future<String?> readEmail() => _sessionStore.readEmail();

  /// Captures the owner and auth epoch under the same credentials lock.
  /// Coach uses it with [forSession] to pin every approval read and write
  /// to the session that presented the draft.
  Future<({String owner, int generation})?> captureCoachActionSession() =>
      _sessionStore.withCredentials((generation) async {
        if (generation == null || !_matchesExpectedGeneration(generation)) {
          return null;
        }
        final token = await _sessionStore.readToken();
        final owner = (await _sessionStore.readEmail())?.trim().toLowerCase();
        if (token == null || token.trim().isEmpty ||
            owner == null || owner.isEmpty) {
          return null;
        }
        return (owner: owner, generation: generation);
      });

  /// Read only last confirmed note data under the signed-in owner lock.
  /// Never treat this snapshot as a profile write receipt.
  Future<List<dynamic>?> readNotesSnapshot({
    required String owner, required int generation, OfflineSyncSnapshot? snapshot,
  }) => _sessionStore.withCredentials((current) async {
    if (current != generation || !_matchesExpectedGeneration(generation) ||
        (await readEmail())?.trim().toLowerCase() != owner ||
        (await readToken())?.trim().isNotEmpty != true) {
      return null;
    }
    return (snapshot ?? OfflineSyncSnapshot.instance).notes(owner: owner);
  });

  /// Cache a confirmed notes read or acknowledged mutation. A departing
  /// account cannot repopulate the next account's encrypted snapshot.
  Future<void> saveNotesSnapshot(List<dynamic> rows, {
    required String owner, required int generation, OfflineSyncSnapshot? snapshot,
  }) => _sessionStore.withCredentials((current) async {
    if (current != generation || !_matchesExpectedGeneration(generation) ||
        (await readEmail())?.trim().toLowerCase() != owner ||
        (await readToken())?.trim().isNotEmpty != true) {
      return;
    }
    await (snapshot ?? OfflineSyncSnapshot.instance).saveNotesRows(rows, owner: owner);
  });

  // ── Round 31 — 401 → refresh → retry-once (native AuthInterceptor
  // parity) ────────────────────────────────────────────────────────
  //
  // Every authenticated call in this class routes through
  // [_sendAuthed]: attach the stored token; on HTTP 401 run ONE
  // single-flight refresh (concurrent 401s share it); on success
  // retry the original request ONCE with the rotated token.
  //
  // - Temporary refresh failure: the original 401 is handed back to
  //   the caller, which runs its normal honest-failure path. The
  //   stored session is untouched — never log out on a blip.
  // - Definitive refresh failure: THIS wrapper is the single layer
  //   responsible for clearing the session — it awaits
  //   [SessionStore.clearIfRejected] and then invokes [onSessionExpired] so
  //   the app shell can route back to welcome. Callers of the
  //   callback must NOT clear the store again.
  //
  // Logout is the one exception: native treats
  // `POST /api/auth/logout` as a public auth endpoint, so
  // [logoutAccount] bypasses this path entirely.

  /// Invoked once after a definitive refresh failure has already
  /// cleared the stored session. Static because the shell's screens
  /// each construct their own [TabsBackend]; the app flow (main.dart)
  /// registers its handler here so ANY instance's definitive failure
  /// routes the app back to welcome. Default null (tests, tools).
  static void Function()? onSessionExpired;

  // One refresh per generation in this isolate. A sign-in can start a new
  // flight even while a response for the departed generation is outstanding.
  static final _refreshInFlight = <int, Future<_RefreshOutcome>>{};

  // A 429 is an instruction to stop sending the rejected bearer and
  // stop refreshing, not to retry from every screen. Memory-only,
  // scoped to the exact owner generation and rejected bearer.
  static final _refreshBlockedUntil = <_BackendSessionKey, DateTime>{};

  _BackendSessionKey _refreshKey(_RequestSession session) =>
      (baseUrl: _baseUrl, generation: session.generation, token: session.token);

  DateTime? _refreshHold(_RequestSession session) {
    final key = _refreshKey(session);
    _refreshBlockedUntil.removeWhere((other, _) =>
        other.baseUrl == key.baseUrl && other.generation < key.generation);
    return _refreshBlockedUntil[key];
  }

  /// Sends [send] with the stored token. Returns null when there is
  /// no stored token or the transport fails; otherwise the response
  /// (the retried response after a successful refresh, or the
  /// original response — including the original 401 when the refresh
  /// fails temporarily or definitively).
  Future<http.Response?> _sendAuthed(
    Future<http.Response> Function(String token) send, {
    int? expectedGeneration,
    Duration timeout = requestTimeout,
  }) async =>
      (await _sendAuthedDetailed(send, expectedGeneration: expectedGeneration,
          timeout: timeout)).response;

  /// The detailed form of [_sendAuthed]: identical behaviour, but a
  /// null response carries its classification (report-pdf fix, Juno
  /// Ruling 3). The shared transport timeout's own TimeoutException
  /// is a TIMEOUT — the pre-fix `catch (_)` collapsed it, and every
  /// other transport failure, into an indistinguishable null that
  /// the report pipeline then labelled "no connection". A missing
  /// session is [AiTransportFailure.noSession] (no request was
  /// attempted at all), never a connection failure. Only
  /// [postAiDetailed] consumes the classification; every other
  /// caller keeps the plain null contract via [_sendAuthed].
  Future<({http.Response? response, AiTransportFailure? failure})>
      _sendAuthedDetailed(
    Future<http.Response> Function(String token) send, {
    Duration timeout = requestTimeout,
    int? expectedGeneration,
  }) async {
    final _RequestSession? session;
    try {
      var current = await _readRequestSession();
      final inFlight = _refreshInFlight[current?.generation];
      if (inFlight != null && current != null) {
        try {
          await inFlight.timeout(refreshAwaitTimeout);
        } on TimeoutException {
          // Do not pile rejected-bearer requests onto a wedged refresh.
          return (response: null, failure: AiTransportFailure.timeout);
        }
        final settled = await _readRequestSession();
        current = settled?.generation == current.generation ? settled : null;
      }
      if (current != null &&
          _matchesExpectedGeneration(current.generation, expectedGeneration)) {
        final hold = _refreshHold(current);
        if (hold != null) {
          if (_refreshClock().isBefore(hold)) {
            return (response: null, failure: AiTransportFailure.noResponse);
          }
          // The limiter window has passed. Refresh once BEFORE issuing
          // more data calls with a bearer already known to be rejected.
          final outcome = await _refreshSingleFlight(current);
          if (outcome is! _RefreshSucceeded) {
            return (response: null, failure: AiTransportFailure.noResponse);
          }
          final settled = await _readRequestSession();
          current = settled?.generation == current.generation ? settled : null;
        }
      }
      session = current;
    } catch (_) {
      return (response: null, failure: AiTransportFailure.preDispatch);
    }
    if (session == null ||
        !_matchesExpectedGeneration(session.generation, expectedGeneration)) {
      return (response: null, failure: AiTransportFailure.noSession);
    }
    http.Response response;
    try {
      response = await send(session.token).timeout(timeout);
    } on TimeoutException {
      return (response: null, failure: AiTransportFailure.timeout);
    } catch (_) {
      return (response: null, failure: AiTransportFailure.noResponse);
    }
    if (response.statusCode != 401) return (response: response, failure: null);
    final outcome = await _refreshSingleFlight(session);
    if (outcome is _RefreshSucceeded) {
      try {
        final current = await _readRequestSession();
        if (current == null || current.generation != session.generation) {
          return (response: response, failure: null);
        }
        return (
          response: await send(current.token).timeout(timeout),
          failure: null,
        );
      } on TimeoutException {
        return (response: null, failure: AiTransportFailure.timeout);
      } catch (_) {
        return (response: null, failure: AiTransportFailure.noResponse);
      }
    }
    return (response: response, failure: null);
  }

  Future<_RefreshOutcome> _refreshSingleFlight(_RequestSession session) {
    final generation = session.generation;
    final blockedUntil = _refreshHold(session);
    if (blockedUntil != null && _refreshClock().isBefore(blockedUntil)) {
      return Future.value(const _RefreshTemporary());
    }
    return _refreshInFlight.putIfAbsent(
      generation,
      () => _performRefresh(session).whenComplete(() {
        _refreshInFlight.remove(generation);
      }),
    );
  }

  Future<_RefreshOutcome> _performRefresh(_RequestSession session) async {
    try {
      final credentials = await _sessionStore.withCredentials((generation) async {
        if (generation != session.generation) return null;
        final token = await _sessionStore.readToken();
        if (token == null || token.trim().isEmpty) return null;
        return (
          token: token,
          refreshToken: token == session.token
              ? await _sessionStore.readRefreshToken()
              : null,
        );
      }).timeout(refreshStorageTimeout);
      if (credentials == null) return const _RefreshTemporary();
      // Another request in this generation may have already rotated.
      if (credentials.token != session.token) return const _RefreshSucceeded();
      final refreshToken = credentials.refreshToken;
      if (refreshToken == null || refreshToken.trim().isEmpty) {
        return const _RefreshTemporary();
      }

      final result = await _authApi.refreshSession(refreshToken);
      if (result is RefreshRateLimited) {
        _refreshBlockedUntil[_refreshKey(session)] =
            _refreshClock().add(result.retryAfter);
        return const _RefreshTemporary();
      }
      if (result is RefreshSuccess) {
        final saved = await _sessionStore.withCredentials((generation) async {
          if (generation != session.generation ||
              await _sessionStore.readRefreshToken() != refreshToken) {
            return false;
          }
          return _sessionStore.saveRotatedTokensIfCurrent(
            generation: session.generation,
            token: result.token,
            refreshToken: result.refreshToken,
          );
        }).timeout(refreshStorageTimeout);
        if (saved) {
          _refreshBlockedUntil.remove(_refreshKey(session));
          return const _RefreshSucceeded();
        }
      } else if (result is RefreshDefinitiveFailure) {
        return await _definitiveFailure(session.generation, refreshToken);
      }

      if (result is RefreshSuccess || result is RefreshAlreadyRotated) {
        // A racing isolate may have won. Only reuse the winner from this
        // generation, even if a new account already has usable credentials.
        final current = await _readRequestSession().timeout(refreshStorageTimeout);
        if (current != null &&
            current.generation == session.generation &&
            current.token != session.token) {
          return const _RefreshSucceeded();
        }
      }
    } catch (_) {
      // An unreadable or incomplete local session is a temporary failure.
    }
    // A recovery attempt after a 429 can still fail for a different
    // temporary reason: leave a small backoff rather than a hot loop.
    final key = _refreshKey(session);
    if (_refreshBlockedUntil.containsKey(key)) {
      _refreshBlockedUntil[key] =
          _refreshClock().add(const Duration(seconds: 30));
    }
    return const _RefreshTemporary();
  }

  Future<_RefreshOutcome> _definitiveFailure(int generation, String refreshToken) async {
    if (!await _sessionStore.clearIfRejected(generation, refreshToken)) {
      return const _RefreshTemporary();
    }
    final callback = onSessionExpired;
    if (callback != null) {
      try {
        callback();
      } catch (_) {
        // A shell routing bug must not corrupt the caller's result.
      }
    }
    return const _RefreshDefinitive();
  }
  /// Round 60 — single-flight for the sync-pull NETWORK fetch,
  /// scoped per session (the same pattern as the Round 31 refresh
  /// slot, and for the same reason): the app constructs many
  /// [TabsBackend] instances over ONE stored session, and at cold
  /// start several of them — plus the direct pull readers
  /// ([fetchStreak], [fetchLogEntries], [fetchManualBpLogs], which
  /// deliberately bypass the TTL cache) — used to fire CONCURRENT
  /// IDENTICAL `GET /api/sync/pull` requests (measured at base:
  /// 5 consumers in flight → 5 requests; a cold Home mount → 4).
  /// Now concurrent callers for the SAME session join the first
  /// caller's in-flight request instead of duplicating it.
  ///
  /// The scope key is the base URL, session generation, and bearer, as a Dart
  /// record: structural equality decides, the hash only buckets.
  /// (Round 60 fix, Juno blocker: the first cut keyed the map by
  /// the `Object.hash(baseUrl, token)` INT alone and never compared
  /// the pair for equality — Dart's hash contract permits unequal
  /// pairs to share a hash code, so two different sessions whose
  /// hashes collided would have shared one in-flight pull, health
  /// data body included. The guarantee now holds by construction,
  /// not probabilistically.) The token string is held in the key
  /// in memory only, for exactly the in-flight lifetime — the
  /// entry is removed on completion — and is never logged or
  /// persisted. Scoping matters: a caller with NO session (or a
  /// different one) must never be handed another session's
  /// in-flight result — an unscoped slot let a tokenless instance's
  /// null result swallow a signed-in instance's pull at Home mount
  /// (caught by the round-21 feeling tests). In production every
  /// instance reads the same stored token, so the dedupe is total
  /// there.
  ///
  /// The slot carries NO result past completion: a caller that
  /// arrives after the fetch lands makes its own request (or hits
  /// its per-instance TTL cache first, in [fetchSyncPull]), so no
  /// stale body can ever be served from here.
  static final Map<
      _BackendSessionKey,
      Future<
          ({
            Map<String, dynamic>? body,
            int fetchEpoch,
          })>> _syncPullInFlight = {};

  /// One epoch-checked sync-pull GET: records the pull-mutation
  /// epoch at start; when the body lands after a successful profile
  /// push OR entry write (epoch moved), the body predates that
  /// write — discard it and re-issue the GET. The re-issue LOOPS
  /// while the epoch keeps moving (bounded at [_maxPullReissues]
  /// re-issues): a second write landing during the first re-issue
  /// must not let a body that predates it be delivered as fresh
  /// (Vera F3 — bulk archive in quick succession hit exactly that
  /// window).
  /// [fetchEpoch] is the epoch at which the fetch that produced
  /// [body] STARTED, so callers can refuse to cache a body that
  /// predates the latest write. If the bound is exhausted with the
  /// epoch STILL moving, delivery is refused outright (null body —
  /// the caller's ordinary failed-pull path) rather than handing
  /// out a body known to predate the latest write: a non-null body
  /// from this method always started at the current epoch.
  static const int _maxPullReissues = 3;

  Future<({Map<String, dynamic>? body, int fetchEpoch})>
      _getSyncPullEpochChecked(int? generation) async {
    // Analytics (Nov 28, 2026): this is the one place a sync run
    // actually finishes — the epoch-checked pull. TTL-cached serves
    // never reach here, so they fire nothing (no sync run occurred).
    // Result + duration BUCKET only; never the body, never a raw
    // duration. This pipeline has no partial state, so the enum's
    // `partial` value is never emitted from here.
    final syncWatch = Stopwatch()..start();
    var fetchEpoch = _pullMutationEpoch;
    var body = await _getJson('/api/sync/pull', expectedGeneration: generation,
        timeout: generation == null ? requestTimeout : syncPullNetworkTimeout);
    var reissues = 0;
    while (body != null &&
        _pullMutationEpoch != fetchEpoch &&
        reissues < _maxPullReissues) {
      reissues++;
      fetchEpoch = _pullMutationEpoch;
      body = await _getJson('/api/sync/pull', expectedGeneration: generation,
          timeout: generation == null ? requestTimeout : syncPullNetworkTimeout);
    }
    if (body != null && _pullMutationEpoch != fetchEpoch) {
      Analytics.capture(AnalyticsEvent.syncCompleted, properties: {
        'result': AnalyticsSyncResult.failed.wireName,
        'duration_bucket': Analytics.durationBucket(syncWatch.elapsed),
      });
      return (body: null, fetchEpoch: fetchEpoch);
    }
    Analytics.capture(AnalyticsEvent.syncCompleted, properties: {
      'result': (body != null
              ? AnalyticsSyncResult.success
              : AnalyticsSyncResult.failed)
          .wireName,
      'duration_bucket': Analytics.durationBucket(syncWatch.elapsed),
    });
    return (body: body, fetchEpoch: fetchEpoch);
  }

  Future<({Map<String, dynamic>? body, int fetchEpoch})>
      _fetchSyncPullSharedRecord(_BackendSessionKey? key) async {
    if (key == null) return _getSyncPullEpochChecked(null);
    final inFlight = _syncPullInFlight[key];
    if (inFlight != null) return _waitForSyncPull(inFlight);
    final priorGeneration = sleepPriorGeneration;
    late final Future<({Map<String, dynamic>? body, int fetchEpoch})>
        future;
    future = _getSyncPullEpochChecked(key.generation).then((result) async {
      // Even if all foreground readers have timed out, a later
      // successful pull should seed the same owner's cache/snapshot.
      // Never stamp an invalidated or departing owner's result.
      final currentKey = await _sessionKey();
      if (currentKey == null || currentKey.generation != key.generation ||
          currentKey.baseUrl != key.baseUrl ||
          result.fetchEpoch != _pullMutationEpoch) {
        return (body: null, fetchEpoch: result.fetchEpoch);
      }
      final body = result.body;
      if (body != null && identical(_syncPullInFlight[key], future)) {
        _syncPullCacheBySession[currentKey] = _SyncPullCacheEntry(
            body: body, at: DateTime.now(), epoch: result.fetchEpoch);
        _saveOfflineSnapshot(body, key.generation, result.fetchEpoch);
        _recordSleepPrior(body, currentKey, priorGeneration);
      }
      return result;
    }).whenComplete(() {
      if (identical(_syncPullInFlight[key], future)) {
        _syncPullInFlight.remove(key);
      }
    });
    _syncPullInFlight[key] = future;
    return _waitForSyncPull(future);
  }

  Future<({Map<String, dynamic>? body, int fetchEpoch})> _waitForSyncPull(
    Future<({Map<String, dynamic>? body, int fetchEpoch})> network,
  ) => network.timeout(requestTimeout,
      onTimeout: () => (body: null, fetchEpoch: _pullMutationEpoch));

  /// Round 18 — the full sync-pull body, cached in memory for
  /// [syncPullTtl]. Null on any failure.
  ///
  /// Counter-mutation durability (Oct 2026): the cached body is
  /// served only while the epoch recorded when its fetch started
  /// still equals the current pull-mutation epoch — a successful
  /// profile push OR entry write on ANY instance makes every older
  /// cached body unservable, not just this instance's (the pre-fix
  /// per-instance invalidation in `_pushProfile` could not see
  /// other instances).
  Future<Map<String, dynamic>?> fetchSyncPull() async =>
      (await _fetchSyncPullEntry())?.body;

  /// The cache entry behind [fetchSyncPull] (F4): same TTL +
  /// epoch discipline, but returns the ENTRY so the entries-parse
  /// memo (see [_SyncPullCacheEntry]) rides the exact body that
  /// was served. A fresh fetch replaces the entry wholesale — a
  /// new pull body (epoch change, TTL expiry, invalidation)
  /// always re-parses. With no session key the body is served
  /// uncached as before, wrapped in a throwaway entry whose memo
  /// dies with the call.
  Future<_SyncPullCacheEntry?> _fetchSyncPullEntry() async {
    // Captured BEFORE any await: a sign-out (SessionStore.clear)
    // anywhere in this fetch bumps it and voids the age record.
    final priorGeneration = sleepPriorGeneration;
    final key = await _sessionKey();
    if (key != null) {
      final entry = _syncPullCacheBySession[key];
      if (entry != null &&
          entry.epoch == _pullMutationEpoch &&
          DateTime.now().difference(entry.at) < syncPullTtl) {
        _recordSleepPrior(entry.body, key, priorGeneration);
        return entry;
      }
    }
    final result = await _fetchSyncPullSharedRecord(key);
    final body = result.body;
    if (body == null) return null;
    if (key != null) {
      final current = await _sessionKey();
      if (current == null || current.generation != key.generation ||
          current.baseUrl != key.baseUrl || result.fetchEpoch != _pullMutationEpoch) {
        return null;
      }
      final cached = _syncPullCacheBySession[current];
      if (cached != null && identical(cached.body, body) &&
          cached.epoch == result.fetchEpoch) {
        return cached;
      }
      // The network completion owns durable cache writes. A caller
      // may still use the epoch-checked result, but cannot overwrite
      // a newer cached body.
    }
    return _SyncPullCacheEntry(
        body: body, at: DateTime.now(), epoch: result.fetchEpoch);
  }

  /// Score-prior reconciliation (Dec 7, 2026): every served sync
  /// pull records the profile's age for the Daily Score's Sleep
  /// Need v2 prior (sleep_prior_source.dart). This is the one
  /// choke point every profile reader passes — fetchProfile, the
  /// Settings parse, and the direct body readers alike. Only for
  /// a signed-in session ([key] carries a token).
  static void _recordSleepPrior(
      Map<String, dynamic> body, _BackendSessionKey key, int generation) {
    final profile = body['profile'];
    if (profile is Map<String, dynamic>) {
      recordSleepPriorProfile(profile, generation: generation);
    }
  }

  /// Round 18 — `profile` object from the sync pull. Null on any failure.
  Future<Map<String, dynamic>?> fetchProfile() async {
    final body = await fetchSyncPull();
    final profile = body?['profile'];
    return profile is Map<String, dynamic> ? profile : null;
  }

  /// Round 18 — membership flag from the sync pull (gates Health Coach
  /// and Tips & Tricks, matching native). False when unknown.
  Future<bool> fetchIsUnlimited() async {
    final body = await fetchSyncPull();
    return body?['isUnlimited'] == true;
  }

  /// Round 18 — decode a profile JSON-string blob (medications,
  /// conditions, reminders, userLists, focusState, ...). Tolerates
  /// null/blank/malformed → empty list. Never throws.
  ///
  /// Round 18b hardening: also accepts an already-decoded [List] or
  /// [Map] (some call sites pass decoded values) and double-encoded
  /// JSON strings (a JSON string containing a JSON string).
  static List<Map<String, dynamic>> decodeProfileList(dynamic raw) {
    List<dynamic>? list;
    if (raw is String) {
      if (raw.trim().isEmpty) return const [];
      try {
        var decoded = jsonDecode(raw);
        // Unwrap double-encoded strings: "\"[...]\", \"{...}\"".
        var guard = 0;
        while (decoded is String &&
            decoded.trim().isNotEmpty &&
            guard < 3) {
          guard++;
          try {
            decoded = jsonDecode(decoded);
          } catch (_) {
            break;
          }
        }
        if (decoded is List) {
          list = decoded;
        } else if (decoded is Map) {
          return [_stringKeyed(decoded)];
        }
      } catch (_) {
        return const [];
      }
    } else if (raw is List) {
      list = raw;
    } else if (raw is Map) {
      // Already-decoded single blob.
      return [_stringKeyed(raw)];
    }
    if (list == null) return const [];
    final out = <Map<String, dynamic>>[];
    for (final item in list) {
      if (item is Map) {
        out.add(_stringKeyed(item));
      } else if (item is String) {
        // Some blobs store plain strings (e.g. condition names).
        out.add({'name': item});
      }
    }
    return out;
  }

  /// Coerces a decoded map to `Map<String, dynamic>`; returns `{}` when
  /// the map has no string keys. Never throws.
  static Map<String, dynamic> _stringKeyed(Map<dynamic, dynamic> m) {
    final out = <String, dynamic>{};
    for (final e in m.entries) {
      if (e.key is String) out[e.key as String] = e.value;
    }
    return out;
  }

  /// Round 35 — habit check-off write, mirroring native
  /// `HabitRepository.toggleHabitLog` → `POST /api/habits/log` with
  /// `LogHabitRequest{habit_id, completed_date, is_completed}`
  /// (JotApi.kt:427-431, 715-716). Used by the
  /// Home Today Summary plan rows (native `TodayViewModel.toggleHabit`).
  Future<bool> logHabit({
    required String habitId,
    required String date,
    required bool completed,
    VoidCallback? onHabitNotFound,
  }) async =>
      _habitWriteSucceeded(
        await _writeHabit(habitId, log: (date: date, completed: completed)),
        onHabitNotFound,
      );

  /// [logHabit] with the failure class kept (offline-streak
  /// package): success keeps [logHabit]'s 200-only rule; a 2xx that
  /// is not 200 reads as refused, exactly as [logHabit] reads it as
  /// failed. [HabitWriteOutcome.noAnswer] tells the Daily Summary
  /// the phone is offline, so the check-in can wait in
  /// [HabitLogOutbox] instead of being undone.
  Future<HabitWriteOutcome> logHabitWithOutcome({
    required String habitId,
    required String date,
    required bool completed,
    VoidCallback? onHabitNotFound,
  }) async {
    final response =
        await _writeHabit(habitId, log: (date: date, completed: completed));
    if (_habitWriteSucceeded(response, onHabitNotFound)) {
      return HabitWriteOutcome.success;
    }
    final outcome = _classifyHabitWrite(response);
    return outcome == HabitWriteOutcome.success
        ? HabitWriteOutcome.refused
        : outcome;
  }

  /// Records a check-in with the failure class needed for Package B copy.
  Future<HabitWriteOutcome> logHabitDetailed({
    required String habitId,
    required String date,
    required bool completed,
  }) async =>
      _classifyHabitWrite(await _writeHabit(
        habitId,
        log: (date: date, completed: completed),
        acceptAny2xx: true,
      ));

  /// Creates a habit and returns the verified server row, or null on failure.
  Future<HabitDto?> createHabit(String title,
      {String targetTime = 'Anytime', String? color}) async {
    final key = await _sessionKey();
    final before = _habitsCacheBySession[key]?.habits ?? const <HabitDto>[];
    final sent = await _postHabit(title, targetTime, color,
        generation: key?.generation);
    final id = _createdHabitId(sent.response);
    if (id == null) return null;
    invalidateHabits();
    final sentToken = sent.token;
    if (key == null || sentToken == null) return null;
    final _BackendSessionKey sentKey =
        (baseUrl: _baseUrl, generation: key.generation, token: sentToken);
    if (await _sessionKey() != sentKey) return null;
    final habits = await fetchHabitsOrNull();
    if (await _sessionKey() != sentKey) return null;
    if (habits == null) {
      // Packet F (overnight bug hunt, Dec 18, 2026): the POST
      // landed — the server issued the created habit in its
      // response — but the verification pull failed, so there is
      // no pulled list to verify against. Report the created
      // habit from the POST response itself instead of reporting
      // a failed create: the caller treats null as "Could not
      // add that habit" and keeps the creation sheet open, which
      // misreports a saved habit and invites a duplicate retry
      // (the server then rejects it with a 409 title conflict).
      // The caller's own refresh surfaces the connection error
      // and preserves the on-screen list (the r48d contract).
      developer.log(habitCreateVerifyMarker, name: 'TabsBackend');
      // Only the habit the server itself returned counts: a 2xx
      // whose body carries no created row stays a failed create
      // (the r47 pin — nothing verifiable exists anywhere).
      final created = _createdHabit(sent.response);
      if (created != null) {
        await _changeSavedHabitRoster(sentKey.generation, _habitsMutationEpoch,
            (saved) => [...saved.where((h) => h.id != created.id), created]);
      }
      return created;
    }
    return _verifiedHabit(habits, key == sentKey ? before : const [],
        id, title, targetTime, color);
  }

  /// Packet F — ship marker for the create-habit verification
  /// fallback above (a landed create whose verification pull
  /// failed is reported from the POST response, never as a
  /// failed create). Consumed on the live path: [createHabit]
  /// logs it every time the fallback fires, so the shipped
  /// build carries the string on the fixed path.
  static const String habitCreateVerifyMarker = 'habit_create_verify_v1';

  /// The created habit carried in a successful POST /api/habits
  /// response body (`{"habit": {...}}`), or null when the
  /// response carries no parseable habit.
  static HabitDto? _createdHabit(http.Response? response) {
    if (_classifyHabitWrite(response) != HabitWriteOutcome.success) {
      return null;
    }
    try {
      final body = jsonDecode(response!.body);
      final habit = body is Map ? body['habit'] : null;
      return habit is Map
          ? HabitDto.fromJson(habit.cast<String, dynamic>())
          : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> updateHabitTargetTime({
    required String habitId,
    required String targetTime,
    VoidCallback? onHabitNotFound,
  }) =>
      _patchHabit(habitId, {'target_time': targetTime}, onHabitNotFound);

  Future<bool> updateHabitColor({
    required String habitId,
    required String color,
    VoidCallback? onHabitNotFound,
  }) =>
      _patchHabit(habitId, {'color': color}, onHabitNotFound);

  Future<bool> _patchHabit(String habitId, Map<String, dynamic> patch,
      VoidCallback? onHabitNotFound) async =>
      _habitWriteSucceeded(
          await _writeHabit(habitId, patch: patch), onHabitNotFound);

  /// VC 100274 (Package A) — ship marker for the habit
  /// toggle-off fix (the [_habitNotFound] server-shape repair
  /// below). Consumed on the live path: [_writeHabit] logs it
  /// every time the not-found reconciliation retry fires, so the
  /// shipped build carries the string on the fixed toggle path.
  static const String habitToggleOffMarker = 'habit_toggle_off_v1';

  static bool _habitWriteSucceeded(
      http.Response? response, VoidCallback? onHabitNotFound) {
    if (_habitNotFound(response)) onHabitNotFound?.call();
    return response?.statusCode == 200;
  }

  Future<http.Response?> _writeHabit(
    String habitId, {
    ({String date, bool completed})? log,
    Map<String, dynamic>? patch,
    bool acceptAny2xx = false,
  }) async {
    final initialKey = await _sessionKey();
    final initialEpoch = _habitsMutationEpoch;
    final previous = _habitsCacheBySession[initialKey];
    var id = habitId;
    _BackendSessionKey? sentKey;

    Future<http.Response> send(String token, String target) {
      if (log == null) {
        return _client.patch(
          Uri.parse('$_baseUrl/api/habits/${Uri.encodeComponent(target)}'),
          headers: _habitHeaders(token),
          body: jsonEncode(patch),
        );
      }
      return _client.post(
        Uri.parse('$_baseUrl/api/habits/log'),
        headers: _habitHeaders(token),
        body: jsonEncode({
          'habit_id': target,
          'completed_date': log.date,
          'is_completed': log.completed,
        }),
      );
    }

    // Patterns session fence: the write is bound to the generation
    // captured above, so a token rotated within that session keys the
    // same generation, and a different account's session never sends.
    var response = await _sendAuthed((token) {
      sentKey = initialKey == null
          ? null
          : (baseUrl: _baseUrl, generation: initialKey.generation, token: token);
      id = sentKey == initialKey
          ? previous?.replacements[habitId] ?? habitId
          : habitId;
      return send(token, id);
    }, expectedGeneration: initialKey?.generation);

    if (_habitNotFound(response)) {
      final key = sentKey;
      if (key == null || await _sessionKey() != key) return response;
      if (_habitsMutationEpoch == initialEpoch) invalidateHabits();
      final habits = await fetchHabitsOrNull();
      final replacement = _habitsCacheBySession[key]?.replacements[id] ?? id;
      if (habits == null ||
          !habits.any((habit) => habit.id == replacement)) {
        return response;
      }
      id = replacement;
      // VC 100274 (Package A): the reconciliation retry is firing
      // — log the ship marker on this live path (see
      // [habitToggleOffMarker]).
      developer.log(habitToggleOffMarker, name: 'TabsBackend');
      // This specific 404 refused the first write, so a retry cannot
      // duplicate a log that already landed.
      response = await _sendAuthed((token) {
        if (token != key.token) throw StateError('Habit session changed');
        return send(token, id);
      }, expectedGeneration: key.generation);
    }

    final accepted = response?.statusCode == 200 ||
        (acceptAny2xx &&
            _classifyHabitWrite(response) == HabitWriteOutcome.success);
    if (accepted) {
      List<HabitDto> apply(List<HabitDto> habits) => [
        for (final habit in habits)
          if (habit.id != id)
            habit
          else
            HabitDto(
                id: habit.id,
                title: habit.title,
                logs: log == null ? habit.logs : [
                  ...habit.logs.where((date) => date != log.date),
                  if (log.completed) log.date,
                ],
                targetTime: patch?['target_time'] as String? ?? habit.targetTime,
                color: patch?['color'] as String? ?? habit.color,
                createdAt: habit.createdAt),
      ];
      final cached = _habitsCacheBySession[sentKey];
      if (cached != null) {
        _habitsCacheBySession[sentKey!] = cached.withHabits(apply(cached.habits));
      }
      invalidateHabits();
      final key = sentKey;
      if (key != null) {
        await _changeSavedHabitRoster(key.generation, _habitsMutationEpoch, apply);
      }
    }
    return response;
  }

  static bool _habitNotFound(http.Response? response) {
    if (response == null || response.statusCode != 404) return false;
    try {
      final body = jsonDecode(response.body);
      if (body is! Map) return false;
      if (body['code'] == 'HABIT_NOT_FOUND') return true;
      // VC 100274 (Package A) — the real jot-server's own 404
      // bodies: POST /api/habits/log answers
      // {"error":"habit_not_found"} and PATCH /api/habits/:id
      // answers {"error":"Habit not found"} (jot-server
      // src/routes/habits.js). Before this fix the detector
      // matched only the `code` shape, so the write-time
      // reconciliation retry in [_writeHabit] never fired against
      // the real server: a habit deleted and recreated server-side
      // after the Habits screen loaded left the toggle writing to
      // the stale id, and the write failed outright (Dad's
      // toggle-off defect on VC 100273 — the screen reverted to
      // the checked state while the Daily Summary, reading the
      // recreated habit with no log for today, counted the habit
      // as remaining).
      final error = body['error'];
      return error == 'habit_not_found' || error == 'Habit not found';
    } catch (_) {
      return false;
    }
  }

  static Map<String, String> _habitHeaders(String token) => {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      };

  Future<({http.Response? response, String? token})> _postHabit(
      String title, String targetTime, String? color,
      {String? sessionToken, int? generation}) async {
    String? sentToken;
    final response = await _sendAuthed(expectedGeneration: generation, (token) {
      if (sessionToken != null && token != sessionToken) {
        throw StateError('Habit session changed');
      }
      sentToken = token;
      return _client.post(
        Uri.parse('$_baseUrl/api/habits'),
        headers: _habitHeaders(token),
        body: jsonEncode({
          'title': title,
          'target_time': targetTime,
          'color': ?color,
        }),
      );
    });
    return (response: response, token: sentToken);
  }

  /// Null means POST failed. An empty ID still requires verification.
  static String? _createdHabitId(http.Response? response) {
    if (_classifyHabitWrite(response) != HabitWriteOutcome.success) return null;
    try {
      final body = jsonDecode(response!.body);
      final habit = body is Map ? body['habit'] : null;
      return habit is Map ? _habitId(habit['id']) : '';
    } catch (_) {
      return '';
    }
  }

  static String _habitId(dynamic id) {
    if (id is String && id.trim().isNotEmpty) return id;
    return id is num ? id.toString() : '';
  }

  static HabitDto? _verifiedHabit(List<HabitDto> pulled, List<HabitDto> before,
      String id, String title, String targetTime, String? color) {
    final priorIds = before.map((habit) => habit.id).toSet();
    final matches = pulled.where((habit) =>
        !priorIds.contains(habit.id) &&
        habit.title.trim() == title.trim() &&
        (id.isNotEmpty
            ? habit.id == id
            : habit.targetTime == targetTime && habit.color == color));
    return matches.length == 1 ? matches.single : null;
  }

  /// Round 47 — delete a habit: `DELETE /api/habits/{id}` (native).
  /// True on HTTP 200. A rename would need delete+recreate, which
  /// destroys the habit's server-side log history, so renaming is
  /// deliberately not built; the ONE update the server supports is
  /// the scheduled time ([updateHabitTargetTime], VC 100137).
  Future<bool> deleteHabit(String id) async {
    final key = await _sessionKey();
    final ok = await _delete('/api/habits/${Uri.encodeComponent(id)}');
    if (ok) {
      final cached = _habitsCacheBySession[key];
      if (cached != null) {
        _habitsCacheBySession[key!] = cached.withHabits(
            cached.habits.where((habit) => habit.id != id).toList());
      }
      invalidateHabits();
      if (key != null) {
        await _changeSavedHabitRoster(key.generation, _habitsMutationEpoch,
            (saved) => saved.where((h) => h.id != id).toList());
      }
    }
    return ok;
  }

  /// Round 18 — friends list from `GET /api/friends/list`.
  Future<List<FriendDto>> fetchFriendsList() async {
    final body = await _getJson('/api/friends/list');
    final friends = body?['friends'];
    if (friends is! List) return const [];
    final out = <FriendDto>[];
    for (final f in friends) {
      if (f is Map<String, dynamic>) {
        try {
          out.add(FriendDto.fromJson(f));
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// MCP v1.1 — the signed-in user's AI connections from
  /// `GET /api/api-tokens` (metadata only — the server never sends
  /// a connection's secret, and this app never displays one).
  /// Returns null on any failure so the Connect an AI screen can
  /// tell "couldn't load" apart from "nothing connected"; an
  /// empty list is a real answer. Revoked rows are filtered out
  /// here AND by the screen's contract (the list is connections
  /// that can still read, by definition). The payload is parsed
  /// tolerantly: the v1 envelope keys the list `tokens`, and
  /// additive v1.1 fields (or envelope aliases) must not break
  /// this screen — unknown fields are ignored, malformed rows
  /// are skipped, never fatal.
  Future<List<AiConnectionDto>?> fetchAiConnections() async {
    final body = await _getJson('/api/api-tokens');
    if (body == null) return null;
    dynamic raw = body['tokens'] ??
        body['connections'] ??
        body['apiTokens'] ??
        body['data'];
    if (raw is Map<String, dynamic>) {
      raw = raw['tokens'] ?? raw['connections'] ?? raw['items'];
    }
    if (raw is! List) return null;
    final out = <AiConnectionDto>[];
    for (final row in raw) {
      if (row is Map<String, dynamic>) {
        try {
          final dto = AiConnectionDto.fromJson(row);
          if (dto != null) out.add(dto);
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// MCP v1.1 — disconnect one AI connection via
  /// `POST /api/api-tokens/:id/revoke`. Revocation is immediate
  /// server-side. True on HTTP 200; the caller keeps the row and
  /// surfaces an error on false (never a silent no-op).
  Future<bool> revokeAiConnection(String id) =>
      _postJson('/api/api-tokens/${Uri.encodeComponent(id)}/revoke',
          const {});

  // ── Friend data sharing (MCP friend-sharing package, Nov 23,
  // 2026; jot-server PR #57, `src/routes/dataShares.js`) ──
  // Session-auth endpoints under `/api/data-shares`. Every list
  // method returns null on any failure so the Connect an AI
  // screen can tell "couldn't load" apart from "nothing there"
  // (the fetchAiConnections discipline); an empty list is a real
  // answer. Malformed rows are skipped, never fatal.

  /// Shares I created, from `GET /api/data-shares/outgoing` →
  /// `{shares: [...]}` (each row nests the recipient under
  /// `recipient`). Null on any failure.
  Future<List<DataShareDto>?> fetchOutgoingShares() =>
      _fetchShares('/api/data-shares/outgoing', outgoing: true);

  /// Shares offered to me, from `GET /api/data-shares/incoming`
  /// → `{shares: [...]}` (each row nests the sharer under
  /// `sharer`). Null on any failure.
  Future<List<DataShareDto>?> fetchIncomingShares() =>
      _fetchShares('/api/data-shares/incoming', outgoing: false);

  Future<List<DataShareDto>?> _fetchShares(String path,
      {required bool outgoing}) async {
    final body = await _getJson(path);
    if (body == null) return null;
    final raw = body['shares'];
    if (raw is! List) return null;
    final out = <DataShareDto>[];
    for (final row in raw) {
      if (row is Map<String, dynamic>) {
        try {
          final dto = DataShareDto.fromJson(row, outgoing: outgoing);
          if (dto != null) out.add(dto);
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// Create (or re-request) a share via `POST /api/data-shares`
  /// with `{recipientId, categories}` — the field name is the
  /// server's camelCase contract (dataShares.js destructures
  /// `recipientId`). The server answers 201 for a new share and
  /// 200 for a re-request, so success is either status with a
  /// parseable `share` row; anything else is null (the caller
  /// surfaces an honest error and keeps its state).
  Future<DataShareDto?> createDataShare(
      String recipientId, List<String> categories) async {
    final res = await _postAuthedWithStatus('/api/data-shares', {
      'recipientId': recipientId,
      'categories': categories,
    });
    if (res.statusCode != 200 && res.statusCode != 201) return null;
    final share = res.body?['share'];
    if (share is! Map<String, dynamic>) return null;
    try {
      return DataShareDto.fromJson(share, outgoing: true);
    } catch (_) {
      return null;
    }
  }

  /// Recipient accepts a pending share via
  /// `POST /api/data-shares/:id/accept`. True on HTTP 200.
  Future<bool> acceptDataShare(String id) =>
      _postJson('/api/data-shares/${Uri.encodeComponent(id)}/accept',
          const {});

  /// Recipient declines a pending share via
  /// `POST /api/data-shares/:id/decline`. True on HTTP 200.
  Future<bool> declineDataShare(String id) =>
      _postJson('/api/data-shares/${Uri.encodeComponent(id)}/decline',
          const {});

  /// Sharer revokes a pending or accepted share via
  /// `POST /api/data-shares/:id/revoke`. True on HTTP 200.
  Future<bool> revokeDataShare(String id) =>
      _postJson('/api/data-shares/${Uri.encodeComponent(id)}/revoke',
          const {});

  /// Recipient ends an ACCEPTED incoming share from their side via
  /// `POST /api/data-shares/:id/remove` (sharing-audit-fixes (a)).
  /// The server stores 'revoked' and the sharer can re-request
  /// later. True on HTTP 200.
  Future<bool> removeIncomingDataShare(String id) =>
      _postJson('/api/data-shares/${Uri.encodeComponent(id)}/remove',
          const {});

  /// Sharer edits an accepted share's categories via
  /// `PUT /api/data-shares/:id/categories` `{categories}` —
  /// immediate effect server-side, no fresh accept. True on
  /// HTTP 200.
  Future<bool> updateDataShareCategories(
      String id, List<String> categories) async {
    final response = await _sendAuthed((token) => _client.put(
          Uri.parse('$_baseUrl/api/data-shares/${Uri.encodeComponent(id)}/categories'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'categories': categories}),
        ));
    return response?.statusCode == 200;
  }

  /// Last-read rows from `GET /api/data-shares/last-read` →
  /// `{lastReads: [...]}`: the latest successful shared read per
  /// (recipient, category) for shares where I am the sharer.
  /// Null on any failure.
  Future<List<ShareLastReadDto>?> fetchShareLastReads() async {
    final body = await _getJson('/api/data-shares/last-read');
    if (body == null) return null;
    final raw = body['lastReads'];
    if (raw is! List) return null;
    final out = <ShareLastReadDto>[];
    for (final row in raw) {
      if (row is Map<String, dynamic>) {
        try {
          final dto = ShareLastReadDto.fromJson(row);
          if (dto != null) out.add(dto);
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// Round 18 — friend notifications from `GET /api/friends/notifications`.
  Future<List<FriendNotificationDto>> fetchFriendNotifications() async {
    final body = await _getJson('/api/friends/notifications');
    final notifications = body?['notifications'];
    if (notifications is! List) return const [];
    final out = <FriendNotificationDto>[];
    for (final n in notifications) {
      if (n is Map<String, dynamic>) {
        try {
          out.add(FriendNotificationDto.fromJson(n));
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// Round 48 — send a friend request, mirroring native
  /// `CommunityViewModel.sendFriendRequest` → `POST api/friends/request`
  /// with `FriendRequestApiRequest{friendIdString}` (JotApi.kt). The
  /// friendIdString is the friend's 5-digit tag (optionally `#`-prefixed),
  /// exactly as native's Add Friend dialog sends it. Returns the decoded
  /// `GenericResponse` body ({success, message, error}) on HTTP 200 so
  /// the caller can surface the server's own error text; null on any
  /// transport failure.
  Future<Map<String, dynamic>?> sendFriendRequest(
          String friendIdString) =>
      _postJsonMap('/api/friends/request', {'friendIdString': friendIdString});

  /// Round 48 — respond to a friend request, mirroring native
  /// `CommunityViewModel.respondFriendRequest` → `POST api/friends/respond`
  /// with `RespondFriendRequestApiRequest{requestId, action}` where
  /// action is `"accept"` or `"reject"` (JotApi.kt). Returns the decoded
  /// `GenericResponse` body on HTTP 200, null on transport failure.
  Future<Map<String, dynamic>?> respondFriendRequest(
          int requestId, bool accept) =>
      _postJsonMap('/api/friends/respond', {
        'requestId': requestId,
        'action': accept ? 'accept' : 'reject',
      });

  /// Round 48 — mark all friend notifications read, mirroring native
  /// `CommunityViewModel.markNotificationsRead` →
  /// `POST api/friends/notifications/read` (JotApi.kt, no body in
  /// native; an empty JSON object is sent here). True on HTTP 200.
  /// Native ignores failures silently; callers do the same.
  Future<bool> markFriendNotificationsRead() =>
      _postJson('/api/friends/notifications/read', const {});

  /// Push infrastructure (Dec 3, 2026) — mark ONE friend
  /// notification read: `POST /api/friends/notifications/read-one`
  /// `{notificationId}`. The push-tap bookkeeping path (D-6): a
  /// system-rendered push tap marks its own row read without
  /// touching the all-read endpoint above, whose behavior is
  /// unchanged. True on HTTP 200; callers ignore failures (the
  /// Community panel's all-read remains the backstop).
  Future<bool> markFriendNotificationReadOne(int notificationId) =>
      _postJson('/api/friends/notifications/read-one',
          {'notificationId': notificationId});

  // ── Push tokens (push infrastructure, Dec 3, 2026) ────────────
  //
  // The device-token endpoints behind requireAuth + requireVerified:
  // - `POST /api/push/token` `{token, platform}` — upsert by token;
  //   a token presented by a different account rebinds to the
  //   caller (the rotation semantic).
  // - `DELETE /api/push/token` `{token}` — removes the caller's
  //   token so a logged-out device stops receiving the prior
  //   account's pushes.
  // Both are failure-silent at the call site (PushTokenService):
  // registration never blocks login or Home, and a failed
  // unregister degrades to the server's FCM-verdict pruning.

  /// Registers this device's FCM token for the signed-in account.
  /// True on HTTP 200.
  Future<bool> registerPushToken(String token) =>
      _postJson('/api/push/token', {'token': token, 'platform': 'android'});

  /// Removes this device's FCM token from the signed-in account.
  /// Must run BEFORE the session is cleared (it is an authed
  /// call). True on HTTP 200.
  Future<bool> unregisterPushToken(String token) =>
      _deleteJson('/api/push/token', {'token': token});

  /// Round 48 — one friend's shared today stats, mirroring native
  /// `CommunityViewModel.fetchFriendDetail` →
  /// `GET api/friends/data/{friendId}` (JotApi.kt) →
  /// `FriendDetailResponse{success, data, error}`. Returns the decoded
  /// body on HTTP 200, null on any failure.
  Future<Map<String, dynamic>?> fetchFriendDetail(String friendId) =>
      _getJson('/api/friends/data/${Uri.encodeComponent(friendId)}');

  // ── Friend Streaks (Design §4, Nov 23, 2026) ─────────────────────
  //
  // Session-auth endpoints mounted under `/api/friends/streaks`:
  // - `GET /api/friends/streaks` → `{incoming, outgoingPending, pairs}`
  // - `POST /api/friends/streaks/invite` `{friendId, clientTabsDate}`
  // - `POST /api/friends/streaks/respond` `{pairId, accept, clientTabsDate}`
  // - `POST /api/friends/streaks/remove` `{pairId}`

  /// Friend Streaks payload from `GET /api/friends/streaks`.
  /// Returns [FriendStreaksDto.empty] on any failure — see
  /// [fetchFriendStreaksOrNull] for the failure-distinguishing variant
  /// used by the FRIENDS tab to render its load-failure state.
  Future<FriendStreaksDto> fetchFriendStreaks() async =>
      await fetchFriendStreaksOrNull() ?? FriendStreaksDto.empty;

  /// Nullable variant of [fetchFriendStreaks]: returns null when the
  /// fetch itself failed (no token, transport error, non-200, or a
  /// body without usable list fields), and the parsed payload only
  /// when the server actually answered.
  Future<FriendStreaksDto?> fetchFriendStreaksOrNull({
    String? clientTabsDate,
  }) async {
    final path = clientTabsDate == null
        ? '/api/friends/streaks'
        : '/api/friends/streaks?clientTabsDate='
            '${Uri.encodeQueryComponent(clientTabsDate)}';
    final body = await _getJson(path);
    if (body == null) return null;
    if (body['incoming'] is! List &&
        body['outgoingPending'] is! List &&
        body['pairs'] is! List) {
      return null;
    }
    return FriendStreaksDto.fromJson(body);
  }

  /// Send a friend-streak invite via `POST /api/friends/streaks/invite`
  /// with `{friendId, clientTabsDate}`. Returns the decoded body on
  /// HTTP 200 (`{success: true, pairId, status}`), null on failure.
  Future<Map<String, dynamic>?> inviteFriendStreak(
    String friendId, {
    String? clientTabsDate,
  }) =>
      _postJsonMap('/api/friends/streaks/invite', {
        'friendId': friendId,
        'clientTabsDate': clientTabsDate ?? tabsDayStr(DateTime.now()),
      });

  /// Respond to an incoming friend-streak invite via
  /// `POST /api/friends/streaks/respond` with
  /// `{pairId, accept, clientTabsDate}`. Returns the decoded body on
  /// HTTP 200 (`{success: true, pairId, status}`), null on failure.
  Future<Map<String, dynamic>?> respondFriendStreak(
    String pairId,
    bool accept, {
    String? clientTabsDate,
  }) =>
      _postJsonMap('/api/friends/streaks/respond', {
        'pairId': pairId,
        'accept': accept,
        'clientTabsDate': clientTabsDate ?? tabsDayStr(DateTime.now()),
      });

  /// Remove (end an active pair, or cancel a pending invite) via
  /// `POST /api/friends/streaks/remove` with `{pairId}`. Returns the
  /// decoded body on HTTP 200 (`{success: true, pairId, status}`),
  /// null on failure.
  Future<Map<String, dynamic>?> removeFriendStreak(String pairId) =>
      _postJsonMap('/api/friends/streaks/remove', {'pairId': pairId});

  /// Status-aware POST (goes-up package): like [_postJsonMap] but
  /// preserves the HTTP status, because the nudge contract maps
  /// statuses distinctly (200 success, 409 cap, premise/4xx
  /// re-fetch) and [_postJsonMap] nulls every non-200. A null
  /// status means no response (no session / transport failure).
  Future<({int? statusCode, Map<String, dynamic>? body})>
      _postJsonWithStatus(
    String path,
    Map<String, dynamic> body, {
    Duration timeout = requestTimeout,
  }) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ), timeout: timeout);
    if (response == null) return (statusCode: null, body: null);
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      decoded = d is Map<String, dynamic> ? d : null;
    } catch (_) {
      decoded = null;
    }
    return (statusCode: response.statusCode, body: decoded);
  }

  /// Nudge a friend-streak partner via
  /// `POST /api/friends/streaks/nudge` with `{pairId, clientTabsDate}`.
  /// Returns the status-aware result; the goes-up screen maps it
  /// per D5 (200 success -> sent; 409 -> sent; 200 PREMISE_FAILED
  /// or 404/403 -> re-fetch; anything else -> ready).
  Future<({int? statusCode, Map<String, dynamic>? body})> nudgeFriendStreak(
    String pairId, {
    String? clientTabsDate,
  }) =>
      _postJsonWithStatus('/api/friends/streaks/nudge', {
        'pairId': pairId,
        'clientTabsDate': clientTabsDate ?? tabsDayStr(DateTime.now()),
      });

  /// Dev self-test nudge (D13 founder rider, Dec 3, 2026):
  /// `POST /api/friends/streaks/nudge-self-test` with an empty
  /// body. The server gates the route on the account's
  /// `dev_access` flag (403 `dev_access_required` otherwise,
  /// nothing written) and, for a dev account, inserts a REAL
  /// `friend_streak_nudge` notification addressed to the caller
  /// themself through `createNotification` — real FCM dispatch
  /// to the caller's registered devices, no cap row, no pair
  /// premise. 200 answers `{success: true, notificationId}`.
  /// Status-aware like [nudgeFriendStreak] (the same helper):
  /// the Developer Terminal control owns the sent / failed
  /// mapping. Only ever called from inside the dev gate (see
  /// nudge_self_test.dart).
  Future<({int? statusCode, Map<String, dynamic>? body})>
      nudgeFriendStreakSelfTest() =>
          _postJsonWithStatus(
              '/api/friends/streaks/nudge-self-test', const {});

  // ── Tabs Wrapped (Dec 2026, DESIGN.md §9) ─────────────────────
  // The server computes and composes the whole deck; these calls
  // only move the payload. Parsing lives in the wrapped feature
  // module (wrapped_models.dart) so this layer stays DTO-free for
  // the feature, like the raw sync pull.

  /// Fetches the signed-in user's Wrapped payload for [year]
  /// (`GET /api/wrapped/:year`). Returns the payload map (the
  /// server may return it bare or wrapped in a `payload` key —
  /// both are unwrapped here), or null when no Wrapped exists for
  /// that year / the read failed.
  Future<Map<String, dynamic>?> fetchWrapped(int year) async {
    final body = await _getJson('/api/wrapped/$year');
    if (body == null) return null;
    if (body['cards'] is List) return body;
    final inner = body['payload'] ?? body['wrapped'];
    if (inner is Map<String, dynamic>) return inner;
    return body;
  }

  /// Dev-area generation (`POST /api/wrapped/:year/generate-dev`):
  /// runs the REAL generation pipeline for the signed-in account
  /// and returns the composed payload. Status-aware because the
  /// dev gate answers 403 for non-dev accounts and the dev entry
  /// must surface that as a plain error (ACCEPTANCE G-3). Only
  /// ever called from inside the dev gate.
  Future<({int? statusCode, Map<String, dynamic>? body})>
      generateWrappedDev(int year) =>
          _postJsonWithStatus('/api/wrapped/$year/generate-dev', const {});

  /// Uploads the on-device Health Connect year aggregates
  /// (`POST /api/sync/wrapped-device-aggregates`, DESIGN §6). The
  /// body is `{year, payload, computedAt, sourceWindowStart,
  /// sourceWindowEnd}`. True only on HTTP 200 — callers treat this
  /// as failure-silent (Wrapped works without it; the server
  /// falls back), so a false is never surfaced to the user.
  Future<bool> postWrappedDeviceAggregates(
      Map<String, dynamic> body) async {
    final result = await _postJsonWithStatus(
        '/api/sync/wrapped-device-aggregates', body);
    return result.statusCode == 200;
  }

  /// Uploads the ordered card PNG sequence for the vertical video
  /// export (`POST /api/wrapped/:year/video`, DESIGN §1): the
  /// server stitches with ffmpeg and answers a capability
  /// download URL. Returns the URL on success or a bounded diagnostic on
  /// failure (no response contents or credentials).
  ///
  /// Wire shape (F-A1): the server route parses JSON ONLY
  /// (wt-server `src/routes/wrapped.js` — `express.json`, no
  /// multipart parser anywhere) and expects
  /// `{frames: ["<base64 PNG>", …]}` in deck order, answering
  /// **201** `{downloadUrl, expiresAt}`. The previous multipart
  /// upload + 200-only check could never succeed against it.
  /// Success here = any 2xx with a usable download URL.
  Future<({String? url, String? diagnostic})> postWrappedVideo(
      int year, List<File> frames) async {
    final encoded = <String>[];
    try {
      for (final frame in frames) {
        encoded.add(base64Encode(await frame.readAsBytes()));
      }
    } catch (_) {
      return (url: null, diagnostic: 'frame_read_failed');
    }
    final result = await _sendAuthedDetailed(
      (token) => _client.post(
        Uri.parse('$_baseUrl/api/wrapped/$year/video'),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'frames': encoded}),
      ),
      timeout: wrappedVideoRequestTimeout,
    );
    final response = result.response;
    if (response == null) {
      return (url: null, diagnostic: result.failure?.name ?? 'noResponse');
    }
    final code = response.statusCode;
    Map<String, dynamic>? body;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) body = decoded;
    } catch (_) {
      // Proxies can return HTML. Never surface the raw body.
    }
    final url = body?['downloadUrl'] ?? body?['url'];
    if (code >= 200 && code < 300 && url is String && url.isNotEmpty) {
      return (url: url, diagnostic: null);
    }

    // Only bounded, first-party error codes and UUID request IDs
    // may leave the backend. Do not expose response bodies, frame
    // contents, capability URLs, auth headers or exception messages.
    const knownErrors = {
      'invalid_frames', 'video_stitch_busy', 'ffmpeg_unavailable',
      'video_stitch_failed', 'video_store_failed', 'wrapped_not_generated',
      'wrapped_opted_out', 'invalid_year', 'PAYLOAD_TOO_LARGE',
    };
    final error = body?['error'];
    final requestId = response.headers['x-request-id'];
    final uuid = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}

  /// Reports a completed share of the Wrapped deck's final
  /// (closing) card (`POST /api/wrapped/:year/share`, jot-server
  /// PR #138). The body is empty on purpose: the server derives
  /// the user, cycle and card from the session and the stored
  /// deck, and ignores any client-supplied amount, id or flag. It
  /// answers 200 `{granted: 50}` on the first final-card report
  /// and 200 `{granted: 0}` for every later one.
  ///
  /// One attempt, no app-level retry (the server's idempotency is
  /// only a backstop). Returns the granted amount on HTTP 200, or
  /// null on any failure. Callers treat it as failure-silent: the
  /// reward is a bonus and never surfaces an error.
  Future<int?> postWrappedShare(int year) async {
    final result =
        await _postJsonWithStatus('/api/wrapped/$year/share', const {});
    if (result.statusCode != 200) return null;
    final granted = result.body?['granted'];
    return granted is num ? granted.toInt() : null;
  }

  /// Round 48 — push coach sessions, mirroring native
  /// `SyncManager.syncCoachSessions` → `POST api/sync/coach_sessions`
  /// with `SyncCoachSessionsRequest{sessions}` (JotApi.kt). Callers
  /// send ONLY the sessions they created/changed (native syncs its
  /// unsynced rows the same way).
  ///
  /// Round 57 — true only when the server's `{synced: n}` accounts
  /// for EVERY row sent, not merely on HTTP 200. The pre-Round-57
  /// status-only check trusted any 200: the original server handler
  /// silently skipped messages whose session check failed while
  /// still returning 200, so a chat could report "saved" with rows
  /// missing. The restored handler counts rows already stored by an
  /// idempotent retry, so an exact match is the honest success test.
  /// A 200 without a usable `synced` count fails closed.
  Future<bool> syncCoachSessions(
      List<Map<String, dynamic>> sessions) async {
    final res = await _postJsonMap(
        '/api/sync/coach_sessions', {'sessions': sessions});
    return _syncedAll(res, sessions.length);
  }

  /// Round 48 — push coach messages, mirroring native
  /// `SyncManager.syncCoachMessages` → `POST api/sync/coach_messages`
  /// with `SyncCoachMessagesRequest{messages}` (JotApi.kt). True
  /// only on the same Round 57 full-batch verification as
  /// [syncCoachSessions].
  Future<bool> syncCoachMessages(
      List<Map<String, dynamic>> messages) async {
    final res = await _postJsonMap(
        '/api/sync/coach_messages', {'messages': messages});
    return _syncedAll(res, messages.length);
  }

  /// Round 57 — whether a sync response body proves the server holds
  /// all [sent] rows of the batch. Tolerant of a string count (the
  /// server serializes int8 values as JSON strings elsewhere in its
  /// payloads); null/missing/partial counts are failures.
  static bool _syncedAll(Map<String, dynamic>? res, int sent) {
    if (res == null) return false;
    final synced = _asInt(res['synced']);
    return synced != null && synced == sent;
  }

  /// Round 48 — delete a coach session server-side, mirroring native
  /// `CoachHistoryViewModel.deleteSession` / `CoachViewModel.
  /// deleteCurrentSession` → `DELETE api/sync/coach_sessions/{id}`
  /// (JotApi.kt). True on HTTP 200.
  Future<bool> deleteCoachSession(String id) =>
      _delete('/api/sync/coach_sessions/${Uri.encodeComponent(id)}');

  /// Round 48 — AI title for a new coach session, mirroring native
  /// `LogRepository.generateCoachTitle` → `POST api/ai/coach/title`
  /// with `TitleRequest{firstMessage}` → `TitleResponse{title}`
  /// (JotApi.kt). Null on any failure (native falls back to "Chat").
  Future<String?> fetchCoachTitle(String firstMessage) async {
    final res = await postAi('/api/ai/coach/title', {
      'firstMessage': firstMessage,
    });
    final title = res?['title'];
    if (title is String && title.trim().isNotEmpty) return title.trim();
    return null;
  }

  /// Round 48 — classify a coach-proposed note into a log category,
  /// mirroring native `LogRepository.handleCoachNote` →
  /// `GeminiService.classifyCoachNoteCategory` →
  /// `POST api/ai/classify-coach-note` with
  /// `ClassifyAndCleanRequest{noteText, categories}` (JotApi.kt).
  /// Returns the category id, or null on any failure (native falls
  /// back to category 7, "General").
  Future<String?> classifyCoachNote(
      String noteText, Map<String, String> categories) async {
    final res = await postAi('/api/ai/classify-coach-note', {
      'noteText': noteText,
      'categories': categories,
    });
    final result = res?['result'];
    if (result is Map<String, dynamic>) {
      // GAP-18: category ids are strings (the request's category
      // map is keyed by the string id, so the classifier echoes
      // that form — a UUID for new-scheme categories, the decimal
      // string for legacy ones).
      final raw = result['categoryId'];
      if (raw is num) return '${raw.toInt()}';
      if (raw is String && raw.isNotEmpty) return raw;
    }
    return null;
  }

  /// Dec 2026 speak screen — `POST api/ai/parse-voice-log`.
  ///
  /// Sends the finished transcript and the user's own category list, and
  /// gets back the fields the confirm sheet shows. Returns null on any
  /// failure; the screen then shows the raw transcript with the fields
  /// blank, so a failed parse never costs the user what they said.
  Future<VoiceLogParse?> parseVoiceLog(
      String transcript, Map<String, String> categories) async {
    final res = await postAi('/api/ai/parse-voice-log', {
      'transcript': transcript,
      'categories': categories,
    });
    final result = res?['result'];
    if (result is! Map<String, dynamic>) return null;
    return VoiceLogParse.fromJson(result, fallbackText: transcript);
  }

  /// Round 48 — push knowledge documents, mirroring native
  /// `SyncManager.syncDocuments` → `POST api/sync/documents` with
  /// `SyncDocumentsRequest{documents}` (JotApi.kt).
  ///
  /// Round 65 — upgraded to the Round 57 verified pattern: true
  /// only when the restored handler's `{synced: n}` accounts for
  /// EVERY row sent. The handler counts rows an idempotent retry
  /// already stored, so an exact match is the honest success test;
  /// a 200 without a usable count (or a partial count) fails
  /// closed — the pre-R65 status-only check could report a save
  /// the server never stored.
  Future<bool> syncDocuments(List<Map<String, dynamic>> documents) async {
    final result = await syncDocumentsDetailed(documents);
    return result != null;
  }

  /// Docfix (Oct 2026) — [syncDocuments] plus the server's additive
  /// import-dedupe report. The fixed sync/documents handler strips
  /// whitespace-wrapped base64 at the boundary and dedupes by
  /// content: when a sent row's bytes are byte-identical to a
  /// document already stored under a different id, the row is NOT
  /// stored again; it still counts toward `synced`, and the
  /// response carries `deduplicated: {sentId: canonicalId}` so the
  /// client adopts the existing row. Returns null when the batch is
  /// not fully accounted for (the [syncDocuments] failure rule);
  /// otherwise the deduplicated map (empty when nothing deduped,
  /// and also empty against a pre-fix server that never sends it).
  Future<Map<String, String>?> syncDocumentsDetailed(
      List<Map<String, dynamic>> documents) async {
    final res =
        await _postJsonMap('/api/sync/documents', {'documents': documents});
    if (!_syncedAll(res, documents.length)) return null;
    final deduped = <String, String>{};
    final raw = res?['deduplicated'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final from = '${e.key}';
        final to = '${e.value}';
        if (from.isNotEmpty && to.isNotEmpty) deduped[from] = to;
      }
    }
    return deduped;
  }

  /// Docfix (Oct 2026) — strips ALL whitespace (spaces, tabs, CR,
  /// LF) from a base64 payload. Native-era uploads stored
  /// CRLF-wrapped base64 (android.util.Base64.DEFAULT wraps at 76
  /// columns) and Gemini rejects wrapped data outright; the server
  /// now strips at every boundary too, and the client mirrors it
  /// (defense in depth) so a legacy wrapped row still extracts.
  static String stripBase64Whitespace(String data) =>
      data.replaceAll(RegExp(r'\s+'), '');

  /// Round 65 — delete one knowledge document, mirroring native
  /// `LogRepository.deleteDocument` → `DELETE api/sync/documents/{id}`
  /// (JotApi.kt). True on HTTP 200.
  Future<bool> deleteDocument(String id) =>
      _delete('/api/sync/documents/${Uri.encodeComponent(id)}');

  /// Round 65 — fetch one document's base64 file data, mirroring
  /// native's restore read `GET api/sync/documents/{id}` decoded as
  /// `AiResponse<String>` (JotApi.kt). The restored handler carries
  /// the bytes under BOTH `result` (the field native reads) and
  /// `fileData`; either is accepted. Null on any failure.
  Future<String?> fetchDocumentData(String id) async {
    final res =
        await _getJson('/api/sync/documents/${Uri.encodeComponent(id)}');
    if (res == null) return null;
    final result = res['result'];
    if (result is String && result.isNotEmpty) {
      return stripBase64Whitespace(result);
    }
    final fileData = res['fileData'];
    if (fileData is String && fileData.isNotEmpty) {
      return stripBase64Whitespace(fileData);
    }
    return null;
  }

  /// Round 65 — extraction, mirroring native
  /// `GeminiService.processDocumentFile` → `POST api/ai/process-document`
  /// with `ProcessDocumentRequest{mimeType, base64Data}` (JotApi.kt)
  /// → `AiResponse<String>.result`: the Gemini transcription of the
  /// document, produced server-side. Returns the text (possibly
  /// empty when nothing readable was found), or null on any failure
  /// (transport, non-200, malformed body) — callers surface the
  /// failure as an honest extraction state, never a fake ready.
  Future<String?> processDocument(String mimeType, String base64Data) async {
    final res = await postAi('/api/ai/process-document', {
      'mimeType': mimeType,
      // Docfix: never send whitespace-wrapped base64 (see
      // [stripBase64Whitespace]) — Gemini rejects it with a 500.
      'base64Data': stripBase64Whitespace(base64Data),
    });
    final result = res?['result'];
    return result is String ? result : null;
  }

  /// Authenticated POST returning the decoded JSON body on HTTP 200,
  /// null on any failure (transport, non-200, malformed body).
  Future<Map<String, dynamic>?> _postJsonMap(
      String path, Map<String, dynamic> body) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ));
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Round 18 — authenticated POST to an `api/ai/*` endpoint with a JSON
  /// body → decoded JSON object, or null on any failure. Used by the
  /// AI-backed tools (food checker, tips, coach). The token is used
  /// only in the header; never logged.
  /// Designed Report package (Mason's server lane, Dec 1,
  /// 2026): the report-preferences endpoints.
  /// `GET /api/report-preferences` →
  /// `{focusLabels: string[]|null, theme: 'light'|'dark'}`.
  /// Null on any failure.
  Future<({List<String>? focusLabels, String theme})?>
      fetchReportPreferences() async {
    final body = await _getJson('/api/report-preferences');
    if (body == null) return null;
    final rawLabels = body['focusLabels'];
    return (
      focusLabels: rawLabels is List
          ? [for (final e in rawLabels) e.toString()]
          : null,
      theme: body['theme'] == 'dark' ? 'dark' : 'light',
    );
  }

  /// `PUT /api/report-preferences` with either field optional:
  /// focusLabels null/[] clears the saved focus (inference
  /// resumes); theme saves the PDF theme choice. True on HTTP
  /// 200.
  Future<bool> saveReportPreferences({
    List<String>? focusLabels,
    bool clearFocus = false,
    String? theme,
  }) async {
    final payload = <String, dynamic>{};
    if (clearFocus) {
      payload['focusLabels'] = null;
    } else if (focusLabels != null) {
      payload['focusLabels'] = focusLabels;
    }
    if (theme != null) payload['theme'] = theme;
    final response = await _sendAuthed((token) => _client.put(
          Uri.parse('$_baseUrl/api/report-preferences'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(payload),
        ));
    return response?.statusCode == 200;
  }

  Future<Map<String, dynamic>?> postAi(
      String path, Map<String, dynamic> body) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ));
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Round 66 — status-carrying variant of [postAi] for the clinical
  /// report call (`POST /api/ai/report`, native
  /// `GeminiService.getMedicalReportSummaryFromSnapshot`): native
  /// captures the HTTP status + the server's `error`/`message` field
  /// so its failure-reason mapping can tell a 401 from a 429 from a
  /// 5xx. Returns `(statusCode: null, ...)` when no HTTP response
  /// arrived, with `transportFailure` classifying why: the shared
  /// transport timeout, a genuine no-response transport failure, or
  /// no stored session (no request attempted). The server error
  /// text is returned for INTERNAL mapping only — callers must map
  /// it to a plain-language reason and never render it (native
  /// `AiFailureReasons` reads only the status).
  Future<
      ({
        int? statusCode,
        Map<String, dynamic>? body,
        String? serverError,
        AiTransportFailure? transportFailure,
      })> postAiDetailed(String path, Map<String, dynamic> body,
          {Duration? timeoutOverride}) async {
    // This call — and only this call — runs on the dedicated
    // [aiRequestTimeout] budget (60s, native's per-attempt cap);
    // the shared 20s [requestTimeout] is unchanged for every
    // other call. Its timeout (and every other no-response
    // outcome) is CLASSIFIED instead of collapsed to a bare null
    // (Juno Ruling 3). [timeoutOverride] is a test seam.
    //
    // R-1 F2: the body is encoded BEFORE dispatch, outside the
    // transport try/catch. Previously jsonEncode ran inside the
    // send closure, so an encode throw was caught as a transport
    // no-response and recorded as "no connection" — a local
    // failure wearing a network label. An encode throw now
    // returns the preDispatch classification and no request is
    // attempted.
    final String encodedBody;
    try {
      encodedBody = jsonEncode(body);
    } catch (_) {
      return (
        statusCode: null,
        body: null,
        serverError: null,
        transportFailure: AiTransportFailure.preDispatch,
      );
    }
    final sent = await _sendAuthedDetailed(
      (token) => _client.post(
        Uri.parse('$_baseUrl$path'),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
        body: encodedBody,
      ),
      timeout: timeoutOverride ?? aiRequestTimeout,
    );
    final response = sent.response;
    if (response == null) {
      return (
        statusCode: null,
        body: null,
        serverError: null,
        transportFailure: sent.failure,
      );
    }
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      if (d is Map<String, dynamic>) decoded = d;
    } catch (_) {
      decoded = null;
    }
    if (response.statusCode == 200) {
      return (
        statusCode: 200,
        body: decoded,
        serverError: null,
        transportFailure: null,
      );
    }
    // Native error extraction (GeminiService): `error`, else
    // `message`, else the raw body.
    String? serverError;
    if (decoded != null) {
      final e = decoded['error'] ?? decoded['message'];
      if (e != null) serverError = '$e';
    }
    serverError ??= response.body.isEmpty ? null : response.body;
    return (
      statusCode: response.statusCode,
      body: null,
      serverError: serverError,
      transportFailure: null,
    );
  }

  /// VC 100131 (Round 3) — report-result pickup:
  /// `GET /api/ai/report/result/:generationId`, through the SAME
  /// authed detailed machinery as the report POST (in-flight
  /// refresh awaited, one refresh + resend on 401), so its
  /// session semantics match the POST exactly. Owner-scoped
  /// server-side by the JWT: another account's identity answers
  /// identically to a nonexistent one.
  ///
  /// This method NEVER throws and NEVER returns a generation
  /// failure for a pickup-side problem: any transport failure
  /// talking to the pickup endpoint maps to [PickupUnreachable],
  /// which callers treat as "pickup is best-effort recovery,
  /// fall through to a POST" — never as a user-visible failure.
  Future<ReportPickupOutcome> fetchReportPickup(String generationId) async {
    final sent = await _sendAuthedDetailed(
      (token) => _client.get(
        Uri.parse('$_baseUrl/api/ai/report/result/$generationId'),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
      ),
      timeout: aiRequestTimeout,
    );
    final response = sent.response;
    if (response == null) return const PickupUnreachable();
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      if (d is Map<String, dynamic>) decoded = d;
    } catch (_) {
      decoded = null;
    }
    final bodyStatus = decoded?['status'];
    // Mapping: HTTP status first, body `status` field second.
    switch (response.statusCode) {
      case 200:
        // Deploy-B combined serve: the body may carry BOTH a
        // compat `result` string (v2 markup — required by the
        // old VC 100212 pickup parser) AND top-level
        // `computedMetrics`. Extract the object FIRST and carry
        // it on the PickupReady in both branches below: a
        // combined pickup is a unified report whose narrative
        // happens to be present, not a legacy narrative-only
        // row. Legacy result-only rows (no object) behave
        // exactly as before.
        final rawMetrics = decoded?['computedMetrics'];
        final Map<String, dynamic>? metrics =
            rawMetrics is Map<String, dynamic>
                ? rawMetrics
                : rawMetrics is Map
                    ? rawMetrics.cast<String, dynamic>()
                    : null;
        final result = decoded?['result'];
        if (result is String && result.trim().isNotEmpty) {
          return PickupReady(result,
              completedAt: _parsePickupCompletedAt(decoded?['completedAt']),
              computedMetrics: metrics);
        }
        // Unified envelope serve (deploy B): the body carries
        // `computedMetrics` and NO narrative `result` — that is
        // a complete unified report, not an unusable response.
        if (metrics != null) {
          return PickupReady('',
              completedAt: _parsePickupCompletedAt(decoded?['completedAt']),
              computedMetrics: metrics);
        }
        // A 200 without a usable narrative or envelope is an
        // unusable pickup response, not a generation outcome:
        // fall through to a POST rather than inventing a failure.
        return const PickupUnreachable();
      case 202:
        final hint = decoded?['retryAfterMs'];
        return PickupRunning(
            retryAfterMs: hint is num ? hint.toInt() : null);
      case 410:
        return const PickupExpired();
      case 404:
        return const PickupNotFound();
    }
    // Body `status` second, for any other HTTP status.
    if (bodyStatus == 'expired') return const PickupExpired();
    if (bodyStatus == 'not_found') return const PickupNotFound();
    if (bodyStatus == 'running') {
      final hint = decoded?['retryAfterMs'];
      return PickupRunning(retryAfterMs: hint is num ? hint.toInt() : null);
    }
    // Anything else with an HTTP status IS the stored mapped
    // failure (the stored status + { error }), including the
    // stored cancelled answer (unreachable behind the client's
    // cancel tombstone, mapped here only for completeness).
    final e = decoded?['error'] ?? decoded?['message'];
    return PickupFailed(response.statusCode,
        error: e == null ? null : '$e');
  }

  static DateTime? _parsePickupCompletedAt(Object? raw) {
    if (raw is num) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    }
    if (raw is String) return DateTime.tryParse(raw);
    return null;
  }

  /// VC 100131 (Round 3) — cancel invalidation:
  /// `DELETE /api/ai/report/result/:generationId` (Juno R8-2:
  /// owner-scoped; a running row is marked cancelled and its
  /// completion write is discarded server-side; a ready/failed
  /// row is deleted). Fire-and-forget BY CONTRACT: every outcome
  /// — transport failure, no session, any status — is swallowed.
  /// The client's journal tombstone (written on the Cancel tap
  /// itself) is what guarantees the cancelled identity is never
  /// picked up or re-POSTed, independently of whether this
  /// DELETE landed.
  Future<void> invalidateReportGeneration(String generationId) async {
    try {
      await _sendAuthedDetailed(
        (token) => _client.delete(
          Uri.parse('$_baseUrl/api/ai/report/result/$generationId'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
        ),
      );
    } catch (_) {
      // Best-effort by contract (see above).
    }
  }

  /// Current/best streak from `/api/sync/pull`. Nulls on any failure —
  /// the streak row renders "--".
  Future<({int? current, int? best})> fetchStreak() async {
    // Oct 26, 2026 — reads through the shared TTL pull cache like
    // every other pull view (fetchSyncPull); write paths invalidate
    // or epoch-guard the cache, so the streak cannot go stale past a
    // local write.
    final body = await fetchSyncPull();
    final profile = body?['profile'];
    if (profile is! Map<String, dynamic>) {
      return (current: null, best: null);
    }
    return (
      current: _asInt(profile['currentStreak']),
      best: _asInt(profile['bestStreak']),
    );
  }

  /// The full authoritative streak record from `/api/sync/pull`
  /// (VC 100115): the counters plus the day-level `streakState`
  /// blob. [succeeded] is false ONLY when the pull itself failed —
  /// the streak store's anti-fabrication rule turns on that
  /// distinction (a successful pull with no streak fields is a
  /// confirmed-empty record, not a failure).
  Future<
      ({
        bool succeeded,
        int? current,
        int? best,
        String? stateJson,
        int? purchasedFreezes,
        int? gemBalance
      })> fetchStreakRecord() async {
    final body = await fetchSyncPull();
    if (body == null) {
      return (
        succeeded: false,
        current: null,
        best: null,
        stateJson: null,
        purchasedFreezes: null,
        gemBalance: null
      );
    }
    final profile = body['profile'];
    if (profile is! Map<String, dynamic>) {
      return (
        succeeded: true,
        current: null,
        best: null,
        stateJson: null,
        purchasedFreezes: null,
        gemBalance: null
      );
    }
    final rawState = profile['streakState'];
    return (
      succeeded: true,
      current: _asInt(profile['currentStreak']),
      best: _asInt(profile['bestStreak']),
      stateJson: rawState is String ? rawState : null,
      // The server purchased-freeze column (streak upgrade A2).
      // The server contract names the pull field
      // `purchased_freezes`; the camelCase twin is accepted so
      // either serialization of the profile row parses.
      purchasedFreezes: _asInt(
          profile['purchased_freezes'] ?? profile['purchasedFreezes']),
      // Gems (Nov 19, 2026; jot-server PR #41): the pull profile
      // carries `gem_balance` — the ONE balance source for the
      // Home pill and the buy surface. The camelCase twin is
      // accepted like purchasedFreezes above.
      gemBalance:
          _asInt(profile['gem_balance'] ?? profile['gemBalance']),
    );
  }

  /// Status-carrying authenticated POST (the verify-endpoint
  /// shape): returns the HTTP status and decoded body (null body
  /// on transport failure or an unparseable response).
  Future<({int? statusCode, Map<String, dynamic>? body})> _postAuthedWithStatus(
    String path,
    Map<String, dynamic> body,
  ) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ));
    if (response == null) return (statusCode: null, body: null);
    try {
      final decoded = jsonDecode(response.body);
      return (
        statusCode: response.statusCode,
        body: decoded is Map<String, dynamic> ? decoded : null,
      );
    } catch (_) {
      return (statusCode: response.statusCode, body: null);
    }
  }

  /// Gems grant (jot-server PR #41): `POST /api/gems/grant {key}`
  /// → 200 `{gemBalance, amount, alreadyGranted}`. The amount is
  /// derived SERVER-side from the key kind (daily +5, milestone
  /// 7/30/100+ +25/+50/+100, perfect week +20); a replay answers
  /// `alreadyGranted: true` with the current balance and never
  /// double-grants.
  Future<({int? statusCode, Map<String, dynamic>? body})> grantGems(
    String key,
  ) =>
      _postAuthedWithStatus('/api/gems/grant', {'key': key});

  /// Gems spend (jot-server PR #41): `POST /api/gems/spend/freeze
  /// {spendId}` → 200 `{gemBalance, purchasedFreezes,
  /// alreadyGranted}`; 409 `{error: freeze_cap_reached |
  /// insufficient_gems, gemBalance, purchasedFreezes}`. (Before
  /// the Nov 21, 2026 gem-buy rule change the server could also
  /// answer `purchased_already_held`; it no longer returns that
  /// code for gem spends, and [GemService.spendOnFreeze] maps a
  /// legacy answer to a silent re-sync.) The spendId is
  /// client-generated, unique per user intent; a replayed
  /// spendId is a replay, never a double charge.
  Future<({int? statusCode, Map<String, dynamic>? body})> spendGemsOnFreeze(
    String spendId,
  ) =>
      _postAuthedWithStatus('/api/gems/spend/freeze', {'spendId': spendId});

  /// Dev gems grant (DEV GEMS package, Nov 27, 2026):
  /// `POST /api/gems/dev-grant {grantId}` → 200 `{granted: 1000,
  /// balance, replayed}`; 403 when the account is not a dev
  /// account (the server credits nothing and writes no ledger
  /// row). The server credits exactly 1,000 gems through the gem
  /// ledger, marked `dev_grant`. The grantId is client-generated,
  /// unique per deliberate tap; a replayed grantId is a replay,
  /// never a double grant. Raw status + body out;
  /// [GemService.devGrant] owns the interpretation and the
  /// balance adoption.
  Future<({int? statusCode, Map<String, dynamic>? body})> devGrantGems(
    String grantId,
  ) =>
      _postAuthedWithStatus('/api/gems/dev-grant', {'grantId': grantId});

  /// Chests inventory (CHESTS package, Nov 26, 2026):
  /// `GET /api/chests` → 200 `{chests: [{id, tier, createdAt}],
  /// counts: {daily, streak, mega, total}}` (unopened only; tier
  /// strings lowercase). Raw body out; [ChestService] owns parsing.
  /// Null on any failure — the caller keeps its last inventory.
  Future<Map<String, dynamic>?> fetchChestsRaw() => _getJson('/api/chests');

  /// Open one chest (CHESTS package, Nov 26, 2026):
  /// `POST /api/chests/:id/open` — ONE idempotent call: the server
  /// rolls the 3 tap outcomes, grants the gems in the same
  /// transaction, and returns the recorded script
  /// `{tapOutcomes, finalTier, gemsGranted, newBalance}` (finalTier
  /// lowercase). A replay (retry, double-tap) returns the SAME
  /// recorded outcome and grants nothing twice; an unknown or
  /// other-user chest answers 404 `chest_not_found`, which surfaces
  /// here as null. Raw body out; null on failure.
  Future<Map<String, dynamic>?> openChestRaw(String chestId) =>
      _postJsonMap('/api/chests/${Uri.encodeComponent(chestId)}/open', const {});

  /// XP and levels (CHEST SET package, Dec 22, 2026):
  /// `GET /api/xp` → `{level, xpTotal, xpIntoLevel, xpForNextLevel,
  /// bonusLevels}`. Raw body out; null on failure.
  Future<Map<String, dynamic>?> fetchXpRaw() => _getJson('/api/xp');

  /// Award XP for one key: `POST /api/xp/award {key}`. The amount
  /// is derived server-side from the key — a client-supplied amount
  /// is ignored — and a replay of the same key never awards twice.
  /// 409 `award_not_ready` means the server has not seen the
  /// evidence yet and the key must be RETRIED later, not dropped;
  /// it surfaces here through the status code.
  Future<({int? statusCode, Map<String, dynamic>? body})> awardXpRaw(
    String key,
  ) => _postAuthedWithStatus('/api/xp/award', {'key': key});

  /// Gem Store purchase (Nov 27, 2026; Otto's fixed contract):
  /// `POST /api/store/purchase {itemId, idempotencyKey}` → 200
  /// `{balance, cosmetics}`; 409 `{error: 'insufficient_gems',
  /// balance, cosmetics}`. The idempotency key is minted once per
  /// user purchase attempt (see CosmeticsService): a retry with
  /// the same key replays the recorded outcome, never a second
  /// debit. Status-carrying shape like the gems spend — the
  /// service owns outcome mapping; raw body out.
  Future<({int? statusCode, Map<String, dynamic>? body})> purchaseStoreItem({
    required String itemId,
    required String idempotencyKey,
  }) => _postAuthedWithStatus('/api/store/purchase', {
    'itemId': itemId,
    'idempotencyKey': idempotencyKey,
  });

  /// Gem Store equip (Nov 27, 2026): `POST /api/store/equip
  /// {slot, itemId}` → 200 `{cosmetics}`. [itemId] is null only
  /// for the shades slot (the None / unequip path). Status-
  /// carrying shape; the service owns outcome mapping.
  Future<({int? statusCode, Map<String, dynamic>? body})> equipStoreItem({
    required String slot,
    required String? itemId,
  }) => _postAuthedWithStatus('/api/store/equip', {
    'slot': slot,
    'itemId': itemId,
  });

  /// Push one settled streak record to the profile (VC 100115):
  /// counters + day-level blob in a single partial profile push —
  /// the server's COALESCE upsert means no other field is touched.
  ///
  /// [purchasedFreezes] is sent ONLY when the settle being pushed
  /// consumed a purchased freeze (streak upgrade A2): the body
  /// then carries `purchased_freezes` with the decreased count,
  /// which the server applies only when the pushed blob justifies
  /// the decrease. It is never sent otherwise — an increase on
  /// this route is ignored by the server by design.
  Future<bool> pushStreakRecord(int current, int best, String stateJson,
      {int? purchasedFreezes}) {
    return postSyncProfile({
      'currentStreak': current,
      'bestStreak': best,
      'streakState': stateJson,
      'purchased_freezes': ?purchasedFreezes,
    });
  }

  /// Verify one streak-freeze purchase with the server (streak
  /// upgrade D9/A9; contract in BRIEF-SERVER.md):
  /// `POST /api/streak/purchase/verify` `{productId, purchaseToken,
  /// orderId}` → 200 `{purchasedFreezes}` (plus `alreadyGranted:
  /// true` on a replayed token — idempotent, never a double grant),
  /// 409 `{error: 'purchased_already_held'}` when a purchased freeze
  /// is already held, other 4xx with a stable error code on any
  /// verification failure (no grant). Returns the HTTP status and
  /// decoded body (null body on transport failure). The purchase
  /// token travels only in the request body over HTTPS — never
  /// logged.
  Future<({int? statusCode, Map<String, dynamic>? body})>
      verifyStreakFreezePurchase({
    required String productId,
    required String purchaseToken,
    required String orderId,
  }) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/streak/purchase/verify'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'productId': productId,
            'purchaseToken': purchaseToken,
            'orderId': orderId,
          }),
        ));
    if (response == null) return (statusCode: null, body: null);
    try {
      final decoded = jsonDecode(response.body);
      return (
        statusCode: response.statusCode,
        body: decoded is Map<String, dynamic> ? decoded : null,
      );
    } catch (_) {
      return (statusCode: response.statusCode, body: null);
    }
  }

  /// Log-entry timestamps (epoch ms) from `/api/sync/pull` `entries`.
  Future<List<int>> fetchLogEntries() async {
    // Shared TTL pull cache; see fetchStreak. Both the Today count and
    // the Weekly chart use the same timestamp inclusion rules.
    final body = await fetchSyncPull();
    final entries = body?['entries'];
    return entries is List
        ? OfflineSyncSnapshot.logTimestamps(entries)
        : const [];
  }

  /// Habits from `GET /api/habits` → `{"habits": [...]}`.
  /// Empty list on any failure — see [fetchHabitsOrNull] for the
  /// failure-distinguishing variant.
  Future<List<HabitDto>> fetchHabits() async =>
      await fetchHabitsOrNull() ?? const [];

  /// Round 48 (Vera R47 ledger) — nullable variant of [fetchHabits]:
  /// returns null when the fetch itself failed (no token, transport
  /// error, non-200, malformed body, or a body whose `habits` is
  /// not a list), and the parsed list — possibly empty — only when
  /// the server actually answered. Callers that already hold a list
  /// (the Habits screen's post-write refresh) use this to tell
  /// "the server has no habits" apart from "the refresh failed",
  /// so a failed refresh preserves the on-screen list instead of
  /// blanking it to the empty state until the next load.
  /// Oct 26, 2026 — `GET /api/habits` gets the same treatment as the
  /// sync pull: a STATIC session-keyed TTL cache + single-flight. It
  /// previously had neither, so every Habits-screen entry, Today
  /// Summary build, and repository read paid its own round-trip.
  /// Failures (null) are never cached — a failed read must not blank
  /// habits for the TTL window. Every successful habit write
  /// ([logHabit], [createHabit], [deleteHabit]) invalidates.
  static final Map<_BackendSessionKey, _HabitSnapshot> _habitsCacheBySession =
      {};
  static final Map<_BackendSessionKey, Future<List<HabitDto>?>>
      _habitsInFlight = {};

  static final Map<_BackendSessionKey, Future<List<HabitDto>>>
      _habitsReconciling = {};
  static int _habitsMutationEpoch = 0;

  /// Expires the shared read and detaches any earlier GET. Keep the last
  /// snapshot for reconciliation when the next server list arrives.
  void invalidateHabits() {
    _habitsInFlight.clear();
    _habitsMutationEpoch++;
  }

  /// Last reconciled list, including accepted check-ins, for the mounted
  /// Habits tab to apply without issuing another GET after its write.
  Future<List<HabitDto>?> lastKnownHabits() async =>
      _habitsCacheBySession[await _sessionKey()]?.habits;

  /// Display-only, encrypted last-known roster. Never seed reconciliation
  /// or a server write from this snapshot.
  Future<List<HabitDto>?> readHabitsDisplaySnapshot() async {
    if (!OfflineSyncSnapshot.instance.isEnabled) return null;
    try {
      return await _sessionStore.withCredentials((generation) async {
        if (generation == null || !_matchesExpectedGeneration(generation)) {
          return null;
        }
        final owner = (await readEmail())?.trim().toLowerCase();
        final token = await readToken();
        if (owner == null || owner.isEmpty || token == null ||
            token.trim().isEmpty) {
          return null;
        }
        final key = (baseUrl: _baseUrl, generation: generation, token: token);
        final habits = _habitsCacheBySession[key]?.habits ??
            await OfflineSyncSnapshot.instance.habits(owner: owner);
        if (habits == null) return null;
        return HabitLogOutbox.instance.overlay(habits, owner: owner);
      });
    } catch (_) {
      return null;
    }
  }

  /// Apply the pending local completion overlay to an answered roster.
  Future<List<HabitDto>> overlayHabitDisplay(List<HabitDto> habits) async {
    if (!HabitLogOutbox.instance.isEnabled) return habits;
    try {
      return await _sessionStore.withCredentials((generation) async {
        if (generation == null || !_matchesExpectedGeneration(generation)) {
          return habits;
        }
        final owner = await readEmail();
        if ((await readToken())?.trim().isNotEmpty != true) return habits;
        return HabitLogOutbox.instance.overlay(habits, owner: owner);
      });
    } catch (_) {
      return habits;
    }
  }

  /// Only stage a check-in to an existing, saved habit for the exact
  /// authenticated owner. A failed transport does not mean a refusal.
  Future<bool> stageHabitDisplayCheckIn(PendingHabitLog log,
      ({String owner, int generation}) session) async {
    if (!HabitLogOutbox.instance.isEnabled ||
        !OfflineSyncSnapshot.instance.isEnabled) {
      return false;
    }
    try {
      return await _sessionStore.withCredentials((generation) async {
        if (generation != session.generation ||
            (await readEmail())?.trim().toLowerCase() != session.owner ||
            (await readToken())?.trim().isNotEmpty != true) {
          return false;
        }
        final saved = await OfflineSyncSnapshot.instance.habits(
            owner: session.owner);
        if (saved == null || !saved.any((habit) => habit.id == log.habitId)) {
          return false;
        }
        return HabitLogOutbox.instance.stage(log, owner: session.owner);
      });
    } catch (_) {
      return false;
    }
  }

  Future<void> _saveHabitDisplaySnapshot(List<HabitDto> habits,
      int generation, int epoch) async {
    if (!persistOfflineSnapshot || !OfflineSyncSnapshot.instance.isEnabled) {
      return;
    }
    try {
      await _sessionStore.withCredentials((current) async {
        if (current != generation || epoch != _habitsMutationEpoch) return;
        final owner = (await readEmail())?.trim().toLowerCase();
        if (owner == null || owner.isEmpty ||
            (await readToken())?.trim().isNotEmpty != true) {
          return;
        }
        await OfflineSyncSnapshot.instance.saveHabits([
          for (final h in habits)
            {'id': h.id, 'title': h.title, 'logs': h.logs,
              'target_time': h.targetTime, 'color': h.color,
              'created_at': h.createdAt?.toIso8601String()},
        ], owner: owner);
      });
    } catch (_) {}
  }

  Future<void> _changeSavedHabitRoster(
      int generation, int epoch,
      List<HabitDto> Function(List<HabitDto>) change) async {
    if (!persistOfflineSnapshot || !OfflineSyncSnapshot.instance.isEnabled) {
      return;
    }
    try {
      await _sessionStore.withCredentials((current) async {
        if (current != generation || epoch != _habitsMutationEpoch) return;
        final owner = (await readEmail())?.trim().toLowerCase();
        if (owner == null || owner.isEmpty ||
            (await readToken())?.trim().isNotEmpty != true) {
          return;
        }
        final saved = await OfflineSyncSnapshot.instance.habits(owner: owner);
        if (saved == null || epoch != _habitsMutationEpoch) return;
        await OfflineSyncSnapshot.instance.saveHabits([
          for (final h in change(saved))
            {'id': h.id, 'title': h.title, 'logs': h.logs,
              'target_time': h.targetTime, 'color': h.color,
              'created_at': h.createdAt?.toIso8601String()},
        ], owner: owner);
      });
    } catch (_) {}
  }

  /// Test-only: clears the shared pull/habits caches so suites that
  /// reuse one session token across cases stay isolated.
  @visibleForTesting
  static void debugResetSharedCaches() {
    _refreshBlockedUntil.clear();
    _syncPullCacheBySession.clear();
    _syncPullInFlight.clear();
    _habitsCacheBySession.clear();
    _habitsInFlight.clear();
    _habitsReconciling.clear();
    _habitsMutationEpoch++;
  }

  /// Display readers don't paint an older response that arrives after a
  /// local write. The existing nullable API still returns its requested
  /// same-session snapshot to its original caller without caching it.
  Future<List<HabitDto>?> fetchHabitsDisplayFresh() async {
    final epoch = _habitsMutationEpoch;
    final habits = await fetchHabitsOrNull();
    return epoch == _habitsMutationEpoch ? habits : null;
  }

  Future<List<HabitDto>?> fetchHabitsOrNull() async {
    final key = await _sessionKey();
    if (key == null) return _fetchHabitsUncached();
    final entry = _habitsCacheBySession[key];
    final epoch = _habitsMutationEpoch;
    if (entry != null &&
        entry.epoch == epoch &&
        DateTime.now().difference(entry.at) < syncPullTtl) {
      return entry.habits;
    }
    final inFlight = _habitsInFlight[key];
    if (inFlight != null) return inFlight;
    // A write may invalidate a GET while it is re-creating a habit.
    // Let that POST settle before starting a new pull that could re-create it.
    final reconciling = _habitsReconciling[key];
    if (reconciling != null) {
      await reconciling;
      return fetchHabitsOrNull();
    }

    late final Future<List<HabitDto>?> future;
    future = (() async {
      final pulled = await _fetchHabitsUncached(generation: key.generation);
      if (pulled == null || await _sessionKey() != key) return null;
      // Preserve the original in-flight caller's same-session snapshot,
      // but never reconcile or stamp it after a newer mutation.
      if (epoch != _habitsMutationEpoch) return pulled;
      final replacements = <String, String>{...?entry?.replacements};
      var result = pulled;
      if (entry != null) {
        final reconciliation = _reconcileHabits(
            entry.habits, pulled, replacements, key, epoch);
        _habitsReconciling[key] = reconciliation;
        try {
          result = await reconciliation;
        } finally {
          if (identical(_habitsReconciling[key], reconciliation)) {
            _habitsReconciling.remove(key);
          }
        }
      }
      if (await _sessionKey() != key) return null;
      if (epoch != _habitsMutationEpoch) return pulled;
      _habitsCacheBySession[key] = _HabitSnapshot(result, DateTime.now(),
          epoch, replacements);
      unawaited(_saveHabitDisplaySnapshot(result, key.generation, epoch));
      return result;
    })().whenComplete(() {
      if (identical(_habitsInFlight[key], future)) _habitsInFlight.remove(key);
    });
    return _habitsInFlight[key] = future;
  }

  Future<List<HabitDto>> _reconcileHabits(
    List<HabitDto> previous,
    List<HabitDto> pulled,
    Map<String, String> replacements,
    _BackendSessionKey key,
    int epoch,
  ) async {
    final token = key.token;
    final claimed = previous.map((habit) => habit.id).toSet();
    var habits = pulled;
    for (final local in previous) {
      if (epoch != _habitsMutationEpoch) break;
      if (local.title.trim().isEmpty ||
          habits.any((habit) => habit.id == local.id)) {
        continue;
      }
      final matches = habits.where((habit) =>
          !claimed.contains(habit.id) &&
          habit.title == local.title &&
          habit.targetTime == local.targetTime &&
          habit.color == local.color);
      HabitDto? replacement;
      if (matches.length == 1) {
        replacement = matches.single;
      } else {
        final sent = await _postHabit(local.title, local.targetTime, local.color,
            sessionToken: token, generation: key.generation);
        final id = _createdHabitId(sent.response);
        if (id == null) continue;
        final verified = await _fetchHabitsUncached(
            sessionToken: token, generation: key.generation);
        if (verified == null) continue;
        replacement = _verifiedHabit(verified, habits, id,
            local.title, local.targetTime, local.color);
        habits = verified;
      }
      if (replacement != null) {
        final id = replacement.id;
        claimed.add(id);
        replacements.updateAll((_, value) => value == local.id ? id : value);
        replacements[local.id] = id;
      }
    }
    final ids = habits.map((habit) => habit.id).toSet();
    replacements.removeWhere((_, target) => !ids.contains(target));
    return habits;
  }

  /// Offline-streak package: writes the answered pull's offline
  /// fields to [OfflineSyncSnapshot]. Fire-and-forget; never throws.
  void _saveOfflineSnapshot(
      Map<String, dynamic> body, int generation, int epoch) {
    if (!persistOfflineSnapshot || !OfflineSyncSnapshot.instance.isEnabled) {
      return;
    }
    unawaited(() async {
      try {
        await _sessionStore.withCredentials((current) async {
          if (current != generation || epoch != _pullMutationEpoch) return;
          final owner = await readEmail();
          if (owner == null) return;
          await OfflineSyncSnapshot.instance.savePull(body, owner: owner);
        });
      } catch (_) {}
    }());
  }

  /// Off switch for the offline snapshot writes (tests that count
  /// storage traffic). Production leaves it on.
  @visibleForTesting
  static bool persistOfflineSnapshot = true;

  Future<List<HabitDto>?> _fetchHabitsUncached(
      {String? sessionToken, int? generation}) async {
    final body = await _getJson('/api/habits',
        sessionToken: sessionToken, expectedGeneration: generation);
    if (body == null) return null;
    final habits = body['habits'];
    if (habits is! List) return null;
    final out = <HabitDto>[];
    for (final h in habits) {
      if (h is Map<String, dynamic> && _habitId(h['id']).isNotEmpty) {
        try {
          out.add(HabitDto.fromJson(h));
        } catch (_) {
          // Skip malformed habit rows — never fail the whole metric.
        }
      }
    }
    return out;
  }

  /// Manual BP logs from `profile.manualBloodPressureLogs` — a JSON string
  /// of `[{systolic, diastolic, timeEpochMs, ...}]`. Tolerates null, blank,
  /// and malformed content (→ empty); never throws.
  Future<List<BpRecord>> fetchManualBpLogs() async {
    final parsed = await _manualBpSource();
    return parsed.records;
  }

  /// Snapshot reads must distinguish a failed pull from a confirmed empty list.
  Future<List<BpRecord>?> fetchConfirmedManualBpLogs() async {
    final parsed = await _manualBpSource();
    return parsed.sourceParsed ? parsed.records : null;
  }

  /// VC 100132 (Problem 3) — Juno Round 4 Ruling 2's approved
  /// clean-empty signal for manual BP: true ONLY when the sync
  /// pull succeeded AND its profile carried a
  /// `manualBloodPressureLogs` field that parsed successfully
  /// (a JSON string decoding to a list, or a list directly).
  /// [fetchManualBpLogs] folds every other outcome — failed pull,
  /// missing profile, absent/blank field, malformed JSON — into
  /// the same empty list, so without this signal a clean empty
  /// is indistinguishable from an unreadable source and the
  /// report collector must keep calling empty a retrieval
  /// failure (Ruling 2, R2-2). Never throws.
  Future<bool> manualBpSourceParsed() async =>
      (await _manualBpSource()).sourceParsed;

  /// The one manual-BP pull parse: the records plus whether the
  /// source field was present in a successful pull and parsed.
  /// (The pull itself is the shared TTL-cached fetch, so calling
  /// both public methods costs no extra network fetch.)
  Future<({List<BpRecord> records, bool sourceParsed})>
      _manualBpSource() async {
    // Shared TTL pull cache; see fetchStreak.
    final body = await fetchSyncPull();
    final profile = body?['profile'];
    if (profile is! Map<String, dynamic>) {
      return (records: const <BpRecord>[], sourceParsed: false);
    }
    final raw = profile['manualBloodPressureLogs'];
    List<dynamic>? list;
    if (raw is String) {
      if (raw.trim().isEmpty) {
        return (records: const <BpRecord>[], sourceParsed: false);
      }
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) list = decoded;
      } catch (_) {
        return (records: const <BpRecord>[], sourceParsed: false);
      }
    } else if (raw is List) {
      list = raw;
    }
    if (list == null) {
      return (records: const <BpRecord>[], sourceParsed: false);
    }
    final out = <BpRecord>[];
    for (final item in list) {
      if (item is Map<String, dynamic>) {
        try {
          out.add(BpRecord.fromJson(item));
        } catch (_) {
          // Skip malformed rows — never fail the whole metric.
        }
      }
    }
    return (records: out, sourceParsed: true);
  }

  void close() => _client.close();

  // ── Round 19 — Quick Log ─────────────────────────────────────────
  //
  // Native source of truth for every one of these is the sync pull
  // (`GET /api/sync/pull`, native `SyncManager.pullAllData()`):
  // - membership: the pull's `isUnlimited`/`isAdmin` fields (server
  //   `src/routes/sync.js`: isUnlimited = isAdmin || users.is_unlimited;
  //   isAdmin = ADMIN_EMAILS.contains(email) || users.is_admin). Native
  //   writes both into DataStore and gates AI features on isUnlimited.
  // - categories: the pull's `categories[]` — native inserts them into
  //   the local DB on every pull, so the server set is authoritative
  //   (includes the user's customized categories).
  // - entries: the pull's `entries[]` (his ~580), ordered timestamp DESC
  //   by the server.
  //
  // AI suggestions: `POST /api/ai/suggestions`
  // `{category, recentEntries, userContext, knowledgeBase, weatherContext}`
  // → `{result: [...]}` (native `GeminiService.getSuggestions` via
  // Retrofit `JotApi.getSuggestions`).
  //
  // Entry writes: `POST /api/sync/entries` `{entries: [...]}` — server
  // upserts on `(user_id, local_id)`; new rows use max(existing id)+1,
  // mirroring the local autoincrement ids native inserts carry.

  /// Round 19 — admin flag from the sync pull. False when unknown.
  Future<bool> fetchIsAdmin() async {
    final body = await fetchSyncPull();
    return body?['isAdmin'] == true;
  }

  /// Bandit has a dedicated membership endpoint in newer servers.
  /// Scope both the status request and the compatibility sync pull to
  /// the same authenticated generation; a rotated token is acceptable.
  Future<int?> captureMembershipSessionGeneration() async {
    try {
      return (await _readRequestSession())?.generation;
    } catch (_) {
      return null;
    }
  }

  Future<bool> isMembershipSessionCurrent(int generation) async =>
      await captureMembershipSessionGeneration() == generation;

  /// Pin a Wrapped export to the session which presented its deck. Old
  /// installs may not have a stored account ID yet; when there is one,
  /// a mismatched deck must never be uploaded under the current token.
  Future<int?> captureWrappedExportSession(String payloadOwner) async {
    try {
      return await _sessionStore.withCredentials((generation) async {
        if (generation == null || !_matchesExpectedGeneration(generation)) {
          return null;
        }
        final token = await _sessionStore.readToken();
        final owner = (await _sessionStore.readUserId() ?? '').trim();
        if (token == null || token.trim().isEmpty ||
            payloadOwner.trim().isEmpty ||
            (owner.isNotEmpty && owner != payloadOwner.trim())) {
          return null;
        }
        return generation;
      });
    } catch (_) {
      return null;
    }
  }

  Future<({bool? allowed, bool fallbackAllowed, String? message})>
      fetchBanditMembershipProbe(int generation) async {
    final response = await _sendAuthedDetailed(
      (token) => _client.get(Uri.parse('$_baseUrl/api/membership/status'),
          headers: {'Authorization': 'Bearer $token'}),
      expectedGeneration: generation,
    );
    if (!await isMembershipSessionCurrent(generation)) {
      return (allowed: null, fallbackAllowed: false,
          message: 'Your Tabs session changed. Open Bandit again.');
    }
    final status = response.response?.statusCode;
    if (status == 200) {
      try {
        final body = jsonDecode(response.response!.body);
        if (body is Map<String, dynamic>) {
          if (body['isAdmin'] == true || body['isUnlimited'] == true) {
            return (allowed: true, fallbackAllowed: false, message: null);
          }
          if (body['isUnlimited'] == false &&
              (body['isAdmin'] == null || body['isAdmin'] == false)) {
            return (allowed: false, fallbackAllowed: false, message: null);
          }
        }
      } catch (_) {}
    }
    if (status == 401 || status == 403) {
      return (allowed: null, fallbackAllowed: false,
          message: 'Tabs could not verify this session. Try again.');
    }
    return (allowed: null, fallbackAllowed: true,
        message: status == 429
            ? 'Tabs is receiving too many requests. Try again shortly.'
            : 'Tabs could not verify membership right now. Try again.');
  }

  /// Round 19 — the membership gate native uses for AI features.
  /// `fetchIsUnlimited` (round 18) already reads the pull's
  /// `isUnlimited`, which the server computes as
  /// `isAdmin || users.is_unlimited` — so admins are covered.
  Future<({bool isUnlimited, bool isAdmin})> fetchMembership() async =>
      await fetchMembershipOrNull() ??
      (isUnlimited: false, isAdmin: false);

  /// Nullable variant of [fetchMembership] (the
  /// [fetchHabitsOrNull] house idiom): returns null when the
  /// fetch itself failed (no usable sync pull), and the parsed
  /// membership only when the server actually answered. Callers
  /// that must tell "membership unknown" apart from "known
  /// non-member" — the Patterns tri-state gate (H1-05P) — use
  /// this so a failed fetch never masquerades as a non-member.
  Future<({bool isUnlimited, bool isAdmin})?> fetchMembershipOrNull() async {
    final body = await fetchSyncPull();
    if (body == null) return null;
    final isAdmin = body['isAdmin'] == true;
    final isUnlimited = body['isUnlimited'] == true || isAdmin;
    return (isUnlimited: isUnlimited, isAdmin: isAdmin);
  }

  /// Round 19 — full log-entry rows from the sync pull. Malformed rows
  /// are skipped; never throws.
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async {
    // F4 (Home First-Paint package, Nov 24, 2026): the parse is
    // memoized on the pull cache entry — the ~580-row entries[]
    // walk is paid ONCE per pull body, not once per consumer
    // (PROFILE.md §4.1). Each call returns a SHALLOW COPY of the
    // memoized list, so a consumer mutating its list cannot
    // corrupt the shared parse.
    final entry = await _fetchSyncPullEntry();
    if (entry == null) return const [];
    final memo = entry.parsedEntries;
    if (memo != null) return List<QuickLogEntry>.of(memo);
    final entries = entry.body['entries'];
    if (entries is! List) return const [];
    final out = <QuickLogEntry>[];
    for (final e in entries) {
      if (e is Map<String, dynamic>) {
        try {
          out.add(QuickLogEntry.fromJson(e));
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    entry.parsedEntries = out;
    return List<QuickLogEntry>.of(out);
  }

  /// Round 19 — the account's real category set from the sync pull.
  /// Empty (never hardcoded) when unreachable — the UI shows an honest
  /// empty/error state instead of a fallback list.
  Future<List<QuickLogCategory>> fetchLogCategories() async =>
      await fetchLogCategoriesOrNull() ?? const [];

  /// H1-01 — failure-distinguishing variant of [fetchLogCategories],
  /// mirroring [fetchHabitsOrNull] and the `fetchLogEntryDtosOrNull`
  /// extension: returns null when the sync pull itself failed (null
  /// body) or carries no usable `categories` list, and the parsed
  /// list — possibly genuinely empty — only when the server actually
  /// answered. Callers that persist state derived from the pull (the
  /// correlation refresher) use this to tell "the server has no
  /// categories" apart from "the pull failed", so a failed pull can
  /// never be recomputed over as an empty account.
  Future<List<QuickLogCategory>?> fetchLogCategoriesOrNull() async {
    final body = await fetchSyncPull();
    if (body == null) return null;
    final categories = body['categories'];
    if (categories is! List) return null;
    final out = <QuickLogCategory>[];
    for (final c in categories) {
      if (c is Map<String, dynamic>) {
        try {
          out.add(QuickLogCategory.fromJson(c));
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// Round 19 — AI insights from the sync pull (with `entryId`, so the
  /// original entry can be linked — native's history tab shows it).
  Future<List<QuickLogInsight>> fetchLogInsights() async {
    final body = await fetchSyncPull();
    final insights = body?['insights'];
    if (insights is! List) return const [];
    final out = <QuickLogInsight>[];
    for (final i in insights) {
      if (i is Map<String, dynamic>) {
        try {
          out.add(QuickLogInsight.fromJson(i));
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// Round 19 — `POST /api/sync/entries` `{entries: [...]}`.
  /// Returns true on 200.
  ///
  /// Daily Summary race (Nov 20, 2026): a successful post bumps
  /// the entries-mutation epoch (see [_entriesMutationEpoch]) —
  /// every sync pull that started before this post is discarded
  /// on landing / never cached as fresh, on every instance, so
  /// no reader can allocate an entry id or derive plan state
  /// from a snapshot that predates this write.
  Future<bool> postLogEntries(List<QuickLogEntry> entries) async {
    final ok = await _postJson(
      '/api/sync/entries',
      {'entries': entries.map((e) => e.toSyncJson()).toList()},
    );
    if (ok) _entriesMutationEpoch++;
    return ok;
  }

  /// Package B — [postLogEntries] with the failure class kept (see
  /// [HabitWriteOutcome]). Used only by the Habits screen's
  /// completion-entry mirror; any 2xx is success and bumps the
  /// entries-mutation epoch exactly like [postLogEntries].
  Future<HabitWriteOutcome> postLogEntriesDetailed(
      List<QuickLogEntry> entries) async {
    final outcome = await _postJsonClassified(
      '/api/sync/entries',
      {'entries': entries.map((e) => e.toSyncJson()).toList()},
    );
    if (outcome == HabitWriteOutcome.success) _entriesMutationEpoch++;
    return outcome;
  }

  /// Round 19 — `POST /api/sync/categories` with the FULL category list.
  /// The server deletes any server-side categories missing from the
  /// payload, so callers must always send the complete set (this is how
  /// both add and delete are performed — the server has no single-row
  /// category DELETE route).
  Future<bool> postLogCategories(List<QuickLogCategory> categories) {
    return _postJson(
      '/api/sync/categories',
      {
        'categories': categories.map((c) => c.toSyncJson()).toList(),
        // GAP-18: the server's delete-missing pass runs only
        // when the client asserts the payload is its complete,
        // fully-loaded list (the S2-01 gate). Every caller of
        // this method sends exactly that (see the doc above),
        // so assert it — without the assertion a category
        // deletion never reaches the server and the row
        // resurrects on the next pull.
        'complete': true,
      },
    );
  }

  /// Round 19 — `DELETE /api/sync/entries/{localId}`.
  ///
  /// A successful delete mutates the pull's entries view exactly
  /// as a post does, so it bumps the same entries-mutation epoch:
  /// a pull that started before the delete must never resurrect
  /// the deleted row as fresh state.
  Future<bool> deleteLogEntry(String id) async {
    final ok = await _delete('/api/sync/entries/$id');
    if (ok) {
      _entriesMutationEpoch++;
      // Water intake (Dec 5, 2026): a confirmed delete removes the
      // entry's derived drink (see LogEntryOutbox.deletionListeners).
      LogEntryOutbox.reportDeleted(id);
    }
    return ok;
  }

  /// Package B — [deleteLogEntry] with the failure class kept (see
  /// [HabitWriteOutcome]). Used only by the Habits screen's
  /// un-check mirror; any 2xx is success, with the same side
  /// effects as [deleteLogEntry].
  Future<HabitWriteOutcome> deleteLogEntryDetailed(String id) async {
    final sent = await _sendAuthedDetailed((token) => _client.delete(
          Uri.parse('$_baseUrl/api/sync/entries/$id'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    // A 404 means the entry is already gone: the delete's goal holds.
    final outcome = sent.response?.statusCode == 404
        ? HabitWriteOutcome.success
        : _classifyHabitWrite(sent.response);
    if (outcome == HabitWriteOutcome.success) {
      _entriesMutationEpoch++;
      LogEntryOutbox.reportDeleted(id);
    }
    return outcome;
  }

  /// Water intake (Dec 5, 2026) — push changed Tabs-day totals via
  /// `POST /api/water/daily-totals` with `{"days": [...]}` →
  /// `{ok, upserted}` (SPEC server contract). Row shape is
  /// `WaterDayTotal.toServerRow`. True only when the body proves the
  /// batch landed: `ok` true and, when present, `upserted` accounting
  /// for every row (the verified-count pattern from
  /// [postDailyScores]). False keeps the days dirty for a retry.
  Future<bool> postWaterDailyTotals(List<Map<String, dynamic>> days) async {
    if (days.isEmpty) return true;
    final res = await _postJsonMap('/api/water/daily-totals', {'days': days});
    if (res == null || res['ok'] != true) return false;
    final upserted = _asInt(res['upserted']);
    if (upserted != null) return upserted == days.length;
    return true;
  }

  /// Round 19 — AI chip suggestions via the real backend endpoint.
  /// `category` and each recent entry are sent as the native DTO shapes;
  /// `knowledgeBase` is always `""` (native omits it from chip
  /// suggestions to stay under the TPM limit). Returns the chip list,
  /// or null on any failure (caller shows the honest error state).
  Future<List<String>?> postSuggestions({
    required QuickLogCategory category,
    required List<QuickLogEntry> recentEntries,
    required String userContext,
    String? weatherContext,
  }) async {
    final res = await postAi('/api/ai/suggestions', {
      'category': category.toSyncJson(),
      'recentEntries': recentEntries.map((e) => e.toSyncJson()).toList(),
      'userContext': userContext,
      'knowledgeBase': '',
      'weatherContext': weatherContext,
    });
    final result = res?['result'];
    if (result is! List) return null;
    return result.map((c) => '$c').toList();
  }

  /// Round 32 — AI category generation for onboarding's setup step,
  /// mirroring native `GeminiService.generateCategories`
  /// (GeminiService.kt:65-95) → `POST /api/ai/generate-categories`
  /// with `{"userContext": ...}` (JotApi.kt:616-617,
  /// `GenerateCategoriesRequest`), returning the `result` name list.
  /// Null on any failure — the caller falls back to native's default
  /// category names, exactly as native does.
  Future<List<String>?> generateCategories(String userContext) async {
    final res = await postAi('/api/ai/generate-categories', {
      'userContext': userContext,
    });
    final result = res?['result'];
    if (result is! List) return null;
    return result.map((c) => '$c').toList();
  }

  // ── Round 29 — Settings ──────────────────────────────────────────
  //
  // Native evidence (data/remote/JotApi.kt):
  // - `POST api/sync/profile` (:665-666) with `SyncProfileRequest`
  //   (:219-261, every field nullable). Native `SyncManager.
  //   pushProfileData` sends the profile fields the Settings setters
  //   mutate (userContext, age/heightCm/weightKg/gender,
  //   autoAiSuggestions, shareDataWithFriends, hrSpikeAlertsEnabled,
  //   spikeThreshold, hrDeltaEnabled, spikeDeltaThreshold,
  //   habitReminderEnabled, projectReminderEnabled,
  //   eventReminderEnabled, eventCounters, counterHistory,
  //   professionalUpdates, knowledgeBase, medications, conditions).
  //   Only the changed keys are sent here; omitted keys stay untouched
  //   server-side (native sync comments rely on the same COALESCE
  //   behaviour for null fields).
  // - `POST api/auth/update-nickname` (:577-578) `{nickname}` →
  //   `{success, nickname, tag, error}` (:478-488).
  // - `POST api/auth/logout` (:586-587) `{refreshToken}` (:178).
  // - `DELETE api/auth/delete-account` (:580-581) → GenericResponse.

  /// Round 29 — partial profile push via `POST /api/sync/profile`.
  ///
  /// Counter-mutation durability (Oct 2026): a successful push bumps
  /// the app-wide profile-mutation epoch (see [_profileMutationEpoch])
  /// — any sync pull that started before this push is discarded on
  /// landing and re-issued once, and every TTL-cached pull body from
  /// before this push becomes unservable on every instance.
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async =>
      (await _postProfileMutation(fields))?.statusCode == 200;

  /// Freeze exactly the request body, and only update display snapshots
  /// from the generation and owner whose server accepted that mutation.
  Future<http.Response?> _postProfileMutation(
      Map<String, dynamic> fields) async {
    final String encoded;
    try {
      encoded = jsonEncode(fields);
    } catch (_) {
      return null;
    }
    ({String owner, int generation})? session;
    if (persistOfflineSnapshot && OfflineSyncSnapshot.instance.isEnabled &&
        fields.keys.any((k) => OfflineSyncSnapshot.profileKeys.contains(k) ||
            k == 'userLists')) {
      try {
        session = await captureCoachActionSession();
      } catch (_) {}
    }
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/sync/profile'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: encoded,
        ), expectedGeneration: session?.generation);
    if (response?.statusCode == 200) {
      final mutation = ++_profileMutationEpoch;
      final captured = session;
      if (captured != null) {
        bool accepted = true;
        try {
          final body = jsonDecode(response!.body);
          if (body is Map && body['success'] == false) accepted = false;
        } catch (_) {}
        if (accepted) {
          unawaited(_applyConfirmedProfileSnapshot(
              jsonDecode(encoded) as Map<String, dynamic>, captured, mutation));
        }
      }
    }
    return response;
  }

  Future<void> _applyConfirmedProfileSnapshot(
      Map<String, dynamic> fields,
      ({String owner, int generation}) session, int mutation) async {
    try {
      await _sessionStore.withCredentials((current) async {
        if (current != session.generation ||
            mutation != _profileMutationEpoch ||
            (await readEmail())?.trim().toLowerCase() != session.owner ||
            (await readToken())?.trim().isNotEmpty != true) {
          return;
        }
        await OfflineSyncSnapshot.instance.applyConfirmedProfileFields(
            fields, owner: session.owner);
      });
    } catch (_) {}
  }

  /// GAP-9 (Juno §2) — error-carrying variant of [postSyncProfile]:
  /// on a non-200 the server's `error` string is returned so the
  /// caller can surface it VERBATIM (a length rejection must never
  /// be replaced with a generic "sync failed", and the local field
  /// keeps the user's text — only the push is refused). Success
  /// semantics are identical to [postSyncProfile] (HTTP 200, epoch
  /// bump).
  Future<({bool ok, String? serverError})> postSyncProfileDetailed(
      Map<String, dynamic> fields) async {
    final response = await _postProfileMutation(fields);
    if (response?.statusCode == 200) {
      return (ok: true, serverError: null);
    }
    String? serverError;
    if (response != null) {
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map && decoded['error'] != null) {
          serverError = '${decoded['error']}';
        }
      } catch (_) {
        // Not a JSON error body — the caller falls back to its
        // generic failure surface.
      }
    }
    return (ok: false, serverError: serverError);
  }

  /// Phase 1, item 2a — append-only medication change events via
  /// `POST /api/sync/medication-events` with `{"events": [...]}`
  /// (spec §2.6). Insert-only server-side (ON CONFLICT DO
  /// NOTHING on the client-supplied event id — replays are
  /// harmless). Callers emit after a successful profile push
  /// through the durable H1-07 outbox, which keeps the events
  /// queued whenever this returns false (see
  /// `medication_change_events.dart` /
  /// `medication_change_event_outbox.dart`).
  ///
  /// D-T04 — delivery is NOT keyed on the HTTP status alone: a
  /// 200 whose body explicitly reports `success: false` is a
  /// server refusal, not a delivery, and returns false so the
  /// outbox keeps the events queued (the old `_postJson` path
  /// dropped them as delivered). The check lives HERE, at the
  /// backend seam, because the outbox only ever sees this
  /// method's bool (its poster typedef carries no body) — and it
  /// matches how the sibling contracts already read the
  /// `success` field ([postDailyScores] requires it true;
  /// [fetchMedicationChangeEvents] rejects `success != true`).
  /// A 200 body with NO `success` field keeps the long-standing
  /// true-on-200 semantics (pinned by the contract test in
  /// medication_change_capture_test.dart); non-200 / transport
  /// failure is false as before.
  Future<bool> postMedicationChangeEvents(
      List<MedicationChangeEvent> events) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/sync/medication-events'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'events': events.map((e) => e.toJson()).toList(),
          }),
        ));
    if (response == null || response.statusCode != 200) return false;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic> &&
          decoded.containsKey('success')) {
        return decoded['success'] == true;
      }
    } catch (_) {
      // No readable body: fall through to true-on-200.
    }
    return true;
  }

  /// Phase 1, items 2b + 3 — THE read path for the append-only
  /// medication change events: `GET /api/sync/medication-events`
  /// → `{success: true, events: [...]}` OLDEST FIRST, each event
  /// in the client contract shape (see [MedicationChangeEvent]),
  /// ONLY the caller's events. Unified at the VC 100109 combine
  /// (both branches had grown a copy): NULL on any failure
  /// (transport, non-200, `success != true`, or a body without a
  /// usable `events` list) so a caller can tell a failed fetch
  /// from a genuinely empty history — item 3's Z5 degrades to its
  /// declared form on null instead of mistaking a failure for
  /// "no changes captured" (spec §4.5: failures land in
  /// degradation, never in falsified content), and item 2b's
  /// timeline screen now maps null to its load-failure state
  /// (the H1-06 fix, reversing the VC 100109 combine's
  /// `?? const []` mapping — a failed fetch must not render as
  /// a genuinely empty history). Malformed event rows are
  /// skipped; never throws.
  Future<List<MedicationChangeEvent>?> fetchMedicationChangeEvents() async {
    final body = await _getJson('/api/sync/medication-events');
    if (body == null || body['success'] != true) return null;
    final raw = body['events'];
    if (raw is! List) return null;
    final out = <MedicationChangeEvent>[];
    for (final e in raw) {
      if (e is Map<String, dynamic>) {
        try {
          out.add(MedicationChangeEvent.fromJson(e));
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// Daily Score sync (Oct 28, 2026) — push a batch of Daily
  /// Score records via `POST /api/sync/daily-scores` with
  /// `{"scores": [...]}` → `{success, inserted, replaced,
  /// ignored}`. Server write rules: `auto` inserts only when no
  /// row exists; `manual_refresh` replaces an `auto` row or an
  /// older `manual_refresh` row (see `daily_score_sync.dart`).
  ///
  /// True only when the server's body proves the batch landed:
  /// `success` must be true, and when the body carries the full
  /// count triple, inserted + replaced + ignored must account
  /// for EVERY record sent (the Round 57 verified-count pattern —
  /// a 200 that silently skipped rows must not clear the local
  /// pending queue). Callers (the sync queue's flush) treat false
  /// as "keep queued and retry on the next trigger".
  Future<bool> postDailyScores(List<DailyScoreSyncRecord> scores) async {
    final res = await _postJsonMap('/api/sync/daily-scores', {
      'scores': scores.map((s) => s.toJson()).toList(),
    });
    if (res == null || res['success'] != true) return false;
    final inserted = _asInt(res['inserted']);
    final replaced = _asInt(res['replaced']);
    final ignored = _asInt(res['ignored']);
    if (inserted != null && replaced != null && ignored != null) {
      return inserted + replaced + ignored == scores.length;
    }
    return true;
  }

  /// Device diagnostics (Dec 19, 2026): `POST /api/device-diagnostics`
  /// with `{snapshot}` (codes, counts and times only; see
  /// DeviceDiagnosticsUpload). True on 201. Never throws.
  Future<bool> postDeviceDiagnostics(Map<String, dynamic> snapshot) async {
    try {
      final response = await _sendAuthed((token) => _client.post(
            Uri.parse('$_baseUrl/api/device-diagnostics'),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'snapshot': snapshot}),
          ));
      return response?.statusCode == 201;
    } catch (_) {
      return false;
    }
  }

  /// Daily biometrics sync (MCP spike-data package, Nov 23, 2026)
  /// — push a batch of daily biometrics rows via
  /// `POST /api/sync/daily-biometrics` with `{"days": [...]}` →
  /// `{synced: n}`. The server merge-upserts (COALESCE per field:
  /// a sent non-null fills/overwrites, a null/absent field never
  /// erases), so re-sending the store's series is idempotent and
  /// never shrinks server data. Row shape is
  /// [DailyBiometrics.toJson] (the store blob and the sync payload
  /// share one shape), spike-summary fields included.
  ///
  /// True only when the server's body proves the batch landed:
  /// when the body carries `synced`, it must account for EVERY
  /// row sent (the verified-count pattern from [postDailyScores]
  /// — a 200 that silently skipped rows must not read as synced).
  Future<bool> postDailyBiometrics(List<DailyBiometrics> days) =>
      postDailyBiometricsRows([for (final d in days) d.toJson()]);

  /// S2 (Spikes input send, Dec 12, 2026) — the same POST over
  /// pre-built per-day wire rows: [DailyBiometrics.toJson] plus
  /// the optional `spikeHighMs` field where the caller holds a
  /// clean input (`spike_input.dart`; the key is omitted, never
  /// `[]`, on days without one). Same verified-count rule.
  Future<bool> postDailyBiometricsRows(
          List<Map<String, dynamic>> rows) async =>
      (await postDailyBiometricsRowsWithOutcome(rows)).ok;

  /// Watch freeze diagnosis (Dec 19, 2026): the same POST as
  /// [postDailyBiometricsRows], but it also says WHY a send did
  /// not land, so the Heart read diagnostics card can show it.
  /// The watch summary reads only the server's copy of today's
  /// row, so a send the server keeps refusing freezes the watch
  /// at its last stamp — twice now (Dec 17, Dec 18) with no way
  /// to see the cause from the phone.
  ///
  /// [code]: `sent`, `http_<status>`, `timeout`, `no_response`,
  /// `no_session`, `bad_body` or `count_mismatch`. [reason]: for a
  /// refused batch, the field and date the server named
  /// (`hrvRmssdMs 2026-12-18`), never a health value; null
  /// otherwise.
  Future<({bool ok, String code, String? reason})>
      postDailyBiometricsRowsWithOutcome(
          List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return (ok: true, code: 'sent', reason: null);
    final sent = await _sendAuthedDetailed((token) => _client.post(
          Uri.parse('$_baseUrl/api/sync/daily-biometrics'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'days': rows}),
        ));
    final response = sent.response;
    if (response == null) {
      final code = switch (sent.failure) {
        AiTransportFailure.timeout => 'timeout',
        AiTransportFailure.noSession => 'no_session',
        _ => 'no_response',
      };
      return (ok: false, code: code, reason: null);
    }
    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      decoded = null;
    }
    if (response.statusCode != 200) {
      final error = decoded is Map ? decoded['error'] : null;
      return (
        ok: false,
        code: 'http_${response.statusCode}',
        reason: error is String ? biometricsRefusalReason(error) : null,
      );
    }
    if (decoded is! Map) return (ok: false, code: 'bad_body', reason: null);
    final synced = _asInt(decoded['synced']);
    if (synced != null && synced != rows.length) {
      return (ok: false, code: 'count_mismatch', reason: null);
    }
    return (ok: true, code: 'sent', reason: null);
  }

  /// The field and date out of a daily-biometrics refusal
  /// (`"hrvRmssdMs for 2026-12-18 is out of range (max 500)"` →
  /// `hrvRmssdMs 2026-12-18`). The server's messages carry limits,
  /// never the refused value, but only the field and date are
  /// kept. An unrecognised message maps to `other`.
  @visibleForTesting
  static String biometricsRefusalReason(String error) {
    final named = RegExp(r'^(\w+) for (\d{4}-\d{2}-\d{2})\b')
        .firstMatch(error);
    if (named != null) return '${named.group(1)} ${named.group(2)}';
    if (error.startsWith('each day needs a valid date')) return 'date';
    if (error.startsWith('days batch too large')) return 'batch_size';
    if (error.startsWith('days must be an array')) return 'days';
    return 'other';
  }

  /// Daily biometrics sync (MCP spike-data package, Nov 23, 2026)
  /// — the caller's server rows via `GET /api/sync/daily-biometrics`
  /// → `{days: [...]}`, date-ascending, same field names as the
  /// POST body. Malformed rows are skipped; an empty list on any
  /// failure (the caller's honest outcome: nothing to merge).
  Future<List<DailyBiometrics>> fetchDailyBiometrics() async {
    final body = await _getJson('/api/sync/daily-biometrics');
    final days = body?['days'];
    if (days is! List) return const [];
    final out = <DailyBiometrics>[];
    for (final raw in days) {
      final row = DailyBiometrics.fromJson(raw);
      if (row != null && row.hasAnyValue) out.add(row);
    }
    return out;
  }

  /// Daily Score sync (Oct 28, 2026) — the caller's server scores
  /// via `GET /api/sync/daily-scores` → `{success, scores: [...]}`,
  /// date-ascending. Malformed rows are skipped; an empty list on
  /// any failure (the caller's honest outcome: nothing to merge).
  Future<List<DailyScoreSyncRecord>> fetchDailyScores() async {
    final body = await _getJson('/api/sync/daily-scores');
    final scores = body?['scores'];
    if (scores is! List) return const [];
    final out = <DailyScoreSyncRecord>[];
    for (final raw in scores) {
      final record = DailyScoreSyncRecord.fromJson(raw);
      if (record != null) out.add(record);
    }
    return out;
  }

  /// Round 29 — nickname update. Returns the decoded body on HTTP 200
  /// (callers check `success`), null on any failure.
  Future<Map<String, dynamic>?> updateNickname(String nickname) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/update-nickname'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'nickname': nickname}),
        ));
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// VC 100134 Package C — submit the emailed 6-digit code:
  /// `POST /api/auth/verify-email` with `{code: <string>}`. The
  /// code travels ONLY in the request body (Vera R32), as a JSON
  /// string, so leading zeros survive end to end (Vera R2/R38:
  /// "001234" is sent as the string "001234", never a number).
  /// Authenticated via [_sendAuthed]: a user can sit on the code
  /// screen past the access token's life, so the 401→refresh
  /// wrapper is load-bearing here. Per the server contract a
  /// wrong/expired/burned code is a 400 — never a 401 — so a 401
  /// seen here is the stale-token case the wrapper already handled.
  /// The server's error string is deliberately NOT surfaced:
  /// every definitive non-200 below 500 maps to the single
  /// [VerifyEmailRejected] outcome (no oracle).
  Future<VerifyEmailOutcome> verifyEmailCode(String code) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/verify-email'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'code': code}),
        ));
    if (response == null) return const VerifyEmailUnreachable();
    if (response.statusCode == 200) return const VerifyEmailSuccess();
    if (response.statusCode >= 500) return const VerifyEmailUnreachable();
    return const VerifyEmailRejected();
  }

  /// VC 100134 Package C — request a fresh code:
  /// `POST /api/auth/resend-verification` (authenticated, no body
  /// fields — the server reads the destination from the account
  /// row, Vera R17). 200 → sent (an already-verified account is a
  /// silent 200 no-op server-side, same shape). 429 → cooldown,
  /// adopting the server's `retryAfterSeconds` when present
  /// (defaulting to the 60s cooldown).
  Future<ResendVerificationOutcome> resendVerificationCode() async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/resend-verification'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(const <String, dynamic>{}),
        ));
    if (response == null) return const ResendVerificationUnreachable();
    if (response.statusCode == 200) return const ResendVerificationSent();
    if (response.statusCode == 429) {
      var seconds = 60;
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) {
          final raw = decoded['retryAfterSeconds'];
          final parsed = raw is num
              ? raw.toInt()
              : raw is String
                  ? int.tryParse(raw)
                  : null;
          if (parsed != null && parsed > 0) seconds = parsed;
        }
      } catch (_) {
        // Unparseable 429 body — the 60s default governs.
      }
      return ResendVerificationCooldown(seconds);
    }
    if (response.statusCode >= 500) {
      return const ResendVerificationUnreachable();
    }
    return const ResendVerificationFailed();
  }

  /// Round 29 — server logout (revokes the refresh token), mirroring
  /// native `SettingsViewModel.logout` step 1. Best-effort: native
  /// proceeds with local cleanup even when this call fails, so callers
  /// treat the result as informational.
  Future<bool> logoutAccount() async {
    String? refresh;
    try {
      // Bounded (logout-sync fix): a wedged secure-storage channel
      // must degrade this best-effort revoke to "not revoked",
      // never park sign-out — see [logoutStorageTimeout].
      refresh = await _sessionStore
          .readRefreshToken()
          .timeout(logoutStorageTimeout);
    } catch (_) {
      refresh = null;
    }
    if (refresh == null || refresh.isEmpty) return false;
    // Round 31 — logout is a PUBLIC auth endpoint in the native
    // interceptor: it must NOT go through the 401→refresh path.
    // Bounded as a whole (logout-sync fix): the no-refresh leg's
    // own token read is unbounded and its POST allows 20 s; the
    // wrap caps both at [logoutRequestTimeout]. A timeout is a
    // failed revoke — the caller proceeds with the local wipe
    // exactly as for any other revoke failure.
    try {
      return await _postJson('/api/auth/logout', {'refreshToken': refresh},
              allowRefresh: false)
          .timeout(logoutRequestTimeout);
    } catch (_) {
      return false;
    }
  }

  /// Round 29 — permanent account deletion, mirroring native
  /// `LogRepository.deleteAccountData()` step 1. True only on HTTP 200;
  /// callers must NOT clear the local session on failure (native keeps
  /// the account and surfaces the error).
  Future<bool> deleteAccount() => _delete('/api/auth/delete-account');

  // ── Takeover Phase 2 — Play Billing endpoints ────────────────────
  //
  // Server side is COMPLETE and authoritative (P0-billing §3); these
  // are thin client wrappers over the two existing routes — no
  // server change exists or is needed:
  // - `POST /api/billing/verify` `{productId, purchaseToken,
  //   quantity}` → `{success, isUnlimited}` or an error body. A
  //   purchase token verifies EXACTLY ONCE server-side (double-credit
  //   guard), so callers get the raw status + body, not a bool: the
  //   "already been processed" error is a distinct, meaningful state
  //   for the billing module (see billing_service.dart).
  // - `POST /api/billing/sync-subscriptions` `{activeTokens}` →
  //   `{success, isUnlimited}` — the restore/revoke reconciliation.
  //   An empty token list REVOKES server-side, so this must only be
  //   called with the store's real owned-purchase tokens.

  /// Verify one Play purchase with the server. Returns the HTTP
  /// status and decoded body (null body on transport failure or an
  /// undecodable response). The purchase token travels only in the
  /// request body over HTTPS — never logged.
  Future<({int? statusCode, Map<String, dynamic>? body})>
      verifyBillingPurchase({
    required String productId,
    required String purchaseToken,
    int quantity = 1,
  }) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/billing/verify'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'productId': productId,
            'purchaseToken': purchaseToken,
            'quantity': quantity,
          }),
        ));
    if (response == null) return (statusCode: null, body: null);
    try {
      final decoded = jsonDecode(response.body);
      return (
        statusCode: response.statusCode,
        body: decoded is Map<String, dynamic> ? decoded : null,
      );
    } catch (_) {
      return (statusCode: response.statusCode, body: null);
    }
  }

  /// Reconcile subscription state with the server from the store's
  /// currently owned purchase tokens. Returns the server's
  /// `isUnlimited`, or null when the call failed (unknown — NOT the
  /// same as "not premium").
  Future<bool?> syncBillingSubscriptions(List<String> activeTokens) async {
    final body = await _postJsonMap('/api/billing/sync-subscriptions', {
      'activeTokens': activeTokens,
    });
    if (body == null || body['success'] != true) return null;
    return body['isUnlimited'] == true;
  }

  /// Round 30 — link a Google account, mirroring native
  /// `SettingsViewModel.connectGoogleAccount` (SettingsViewModel.kt:
  /// 218-241) → `POST api/auth/link-google` (JotApi.kt:589-590) with
  /// `LinkGoogleRequest{idToken}` (JotApi.kt:133). Returns the decoded
  /// `GenericResponse` body ({success, message, error}, JotApi.kt:
  /// 146-150) on HTTP 200, null on any transport failure. The ID token
  /// is sent only in this request body — never logged. Native fails
  /// closed: local connected state changes only when the body reports
  /// success, and the caller enforces that.
  ///
  /// Round 31 fix pass (Vera SHOULD-FIX 2): routes through
  /// [_sendAuthed] like every other authenticated call, so an
  /// expired access token refreshes and retries once instead of
  /// failing silently. Non-401 semantics unchanged: decoded body on
  /// HTTP 200, null on anything else.
  Future<Map<String, dynamic>?> linkGoogle(String idToken) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/link-google'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'idToken': idToken}),
        ));
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Round 30 — disconnect the linked Google account, mirroring
  /// native `SettingsViewModel.disconnectGoogleAccount`
  /// (SettingsViewModel.kt:243-263) → `POST api/auth/disconnect-google`
  /// (JotApi.kt:592-593). Returns the decoded `GenericResponse` body
  /// on HTTP 200, null on any transport failure. Native treats the
  /// disconnect as done only when the body carries no error (the
  /// server refuses to remove the last usable sign-in method), and
  /// preserves local state otherwise — the caller enforces that.
  ///
  /// Round 31 fix pass (Vera SHOULD-FIX 2): routes through
  /// [_sendAuthed] like [linkGoogle] — an expired access token
  /// refreshes and retries once. Non-401 semantics unchanged.
  Future<Map<String, dynamic>?> disconnectGoogle() async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/disconnect-google'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(const <String, dynamic>{}),
        ));
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Sign in with Apple — link an Apple account to the signed-in
  /// account, mirroring [linkGoogle]: `POST api/auth/link-apple`
  /// with `{"idToken": ...}`, routed through [_sendAuthed] (401 →
  /// refresh → retry-once). Returns the decoded body on HTTP 200.
  /// The identity token is sent only in this request body — never
  /// logged.
  ///
  /// CONTRACT DIVERGENCE from Google (flagged for Vera): Google's
  /// link/disconnect endpoints report errors inside a 200 body, so
  /// [linkGoogle]/[disconnectGoogle] decode ONLY on 200 and return
  /// null otherwise. The Apple endpoints return link/disconnect
  /// errors as NON-200 (400/401/409) with `{success: false, error}`
  /// bodies — so this method (and [disconnectApple]) decodes the
  /// body on error statuses too and returns it whenever it decodes
  /// to a JSON object. Without that, the server's refusal text
  /// (e.g. the 409 "already connected to another Tabs account")
  /// could never reach the caller. Null remains the outcome for
  /// transport failure / no session / an undecodable body.
  Future<Map<String, dynamic>?> linkApple(String idToken) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/link-apple'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'idToken': idToken}),
        ));
    if (response == null) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Sign in with Apple — disconnect the linked Apple account,
  /// mirroring [disconnectGoogle]: `POST api/auth/disconnect-apple`.
  /// Same contract divergence as [linkApple]: the body is decoded
  /// on error statuses too, because the 409 refusal ("Set or reset
  /// a password before disconnecting your only sign-in method")
  /// arrives as a NON-200 `{success: false, error}` body and the
  /// disconnect dialog must show it while local state is preserved
  /// (the caller enforces that, exactly like Google).
  Future<Map<String, dynamic>?> disconnectApple() async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/disconnect-apple'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(const <String, dynamic>{}),
        ));
    if (response == null) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Authenticated POST with a JSON body → true on HTTP 200.
  /// Token used only in the header; never logged.
  ///
  /// Round 31 — routes through the 401→refresh→retry-once path
  /// unless [allowRefresh] is false (public auth endpoints such as
  /// logout, which native never intercepts).
  Future<bool> _postJson(String path, Map<String, dynamic> body,
      {bool allowRefresh = true}) async {
    if (!allowRefresh) {
      final token = await _sessionStore.readToken();
      if (token == null || token.trim().isEmpty) return false;
      try {
        final response = await _client
            .post(
              Uri.parse('$_baseUrl$path'),
              headers: {
                'Authorization': 'Bearer $token',
                'Content-Type': 'application/json',
              },
              body: jsonEncode(body),
            )
            .timeout(requestTimeout);
        return response.statusCode == 200;
      } catch (_) {
        return false;
      }
    }
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ));
    return response?.statusCode == 200;
  }

  /// Package B — authenticated POST with a JSON body, classified
  /// into a [HabitWriteOutcome] instead of a 200-only bool. The
  /// body is encoded before dispatch: an encode throw is a
  /// pre-dispatch fault (no answer), never a refusal.
  Future<HabitWriteOutcome> _postJsonClassified(
      String path, Map<String, dynamic> body) async {
    final String encodedBody;
    try {
      encodedBody = jsonEncode(body);
    } catch (_) {
      return HabitWriteOutcome.noAnswer;
    }
    final sent = await _sendAuthedDetailed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: encodedBody,
        ));
    return _classifyHabitWrite(sent.response);
  }

  /// The ruling's line: no response → no answer; any 2xx →
  /// success; a 401 (every 401 here has already been through the
  /// refresh path and could not be cleared) → no answer; any other
  /// status → refused.
  static HabitWriteOutcome _classifyHabitWrite(http.Response? response) {
    if (response == null) return HabitWriteOutcome.noAnswer;
    final status = response.statusCode;
    if (status >= 200 && status <= 299) return HabitWriteOutcome.success;
    if (status == 401) return HabitWriteOutcome.noAnswer;
    return HabitWriteOutcome.refused;
  }

  /// Authenticated DELETE → true on HTTP 200.
  Future<bool> _delete(String path) async {
    final response = await _sendAuthed((token) => _client.delete(
          Uri.parse('$_baseUrl$path'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    return response?.statusCode == 200;
  }

  /// Authenticated DELETE with a JSON body → true on HTTP 200
  /// (the push-token unregister: the server needs WHICH token to
  /// remove — one account can hold several devices' tokens).
  Future<bool> _deleteJson(String path, Map<String, dynamic> body) async {
    final response = await _sendAuthed((token) => _client.delete(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ));
    return response?.statusCode == 200;
  }

  /// Authenticated GET → decoded JSON object, or null on any failure.
  /// The token is used only here, in the header; never logged anywhere.
  Future<Map<String, dynamic>?> _getJson(
    String path, {
    String? sessionToken,
    int? expectedGeneration,
    Duration timeout = requestTimeout,
  }) async {
    final response = await _sendAuthed(
      (token) {
        if (sessionToken != null && token != sessionToken) {
          throw StateError('Habit session changed');
        }
        return _client.get(
          Uri.parse('$_baseUrl$path'),
          headers: {'Authorization': 'Bearer $token'},
        );
      },
      expectedGeneration: expectedGeneration,
      timeout: timeout,
    );
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Labs (DRAFT, Dec 2026) — the ONE passthrough the Labs API client
  /// (labs_api.dart) needs: an authed JSON request through the shared
  /// 401 → refresh → retry-once path ([_sendAuthed]). Returns null on
  /// no session / transport failure; otherwise the status and the
  /// decoded object body (null when the body is not a JSON object).
  /// [path] must carry ids only — never an analyte name or any lab
  /// text (server request logs record the URL). The body is never
  /// logged here.
  Future<({int status, Map<String, dynamic>? body})?> labsJsonRequest(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final uri = Uri.parse('$_baseUrl$path');
    final response = await _sendAuthed((token) {
      final headers = <String, String>{
        'Authorization': 'Bearer $token',
        if (body != null) 'Content-Type': 'application/json',
      };
      final encoded = body == null ? null : jsonEncode(body);
      switch (method) {
        case 'POST':
          return _client.post(uri, headers: headers, body: encoded);
        case 'PUT':
          return _client.put(uri, headers: headers, body: encoded);
        case 'DELETE':
          return _client.delete(uri, headers: headers);
        default:
          return _client.get(uri, headers: headers);
      }
    });
    if (response == null) return null;
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      if (d is Map<String, dynamic>) decoded = d;
    } catch (_) {}
    return (status: response.statusCode, body: decoded);
  }

  /// Clinical records transport: fixed own-account route family only.
  /// JSON DELETE must carry the same revision body as PATCH.
  Future<({int status, Map<String, dynamic>? body})?> clinicalEventsJsonRequest(
    String method,
    String path, {
    required int generation,
    Map<String, dynamic>? body,
  }) async {
    if (!const {'GET', 'POST', 'PATCH', 'PUT', 'DELETE'}.contains(method) ||
        !(path == '/api/clinical-events' ||
          path.startsWith('/api/clinical-events/') ||
          path.startsWith('/api/clinical-events?'))) {
      throw ArgumentError('Invalid clinical request');
    }
    final uri = Uri.parse('$_baseUrl$path');
    final encoded = body == null ? null : jsonEncode(body);
    final response = await _sendAuthed((token) {
      final headers = <String, String>{
        'Authorization': 'Bearer $token',
        if (encoded != null) 'Content-Type': 'application/json',
      };
      return switch (method) {
        'POST' => _client.post(uri, headers: headers, body: encoded),
        'PATCH' => _client.patch(uri, headers: headers, body: encoded),
        'PUT' => _client.put(uri, headers: headers, body: encoded),
        'DELETE' => _client.delete(uri, headers: headers, body: encoded),
        _ => _client.get(uri, headers: headers),
      };
    }, expectedGeneration: generation);
    if (response == null) return null;
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      if (d is Map<String, dynamic>) decoded = d;
    } catch (_) {}
    return (status: response.statusCode, body: decoded);
  }

  /// Upcoming Appointments route (`/api/appointments`). Same shape and
  /// session discipline as [clinicalEventsJsonRequest]; kept separate
  /// so each path allowlist stays exact.
  Future<({int status, Map<String, dynamic>? body})?> appointmentsJsonRequest(
    String method,
    String path, {
    required int generation,
    Map<String, dynamic>? body,
  }) async {
    if (!const {'GET', 'POST', 'PATCH', 'PUT', 'DELETE'}.contains(method) ||
        !(path == '/api/appointments' ||
            path.startsWith('/api/appointments/') ||
            path.startsWith('/api/appointments?'))) {
      throw ArgumentError('Invalid appointments request');
    }
    final uri = Uri.parse('$_baseUrl$path');
    final encoded = body == null ? null : jsonEncode(body);
    final response = await _sendAuthed((token) {
      final headers = <String, String>{
        'Authorization': 'Bearer $token',
        if (encoded != null) 'Content-Type': 'application/json',
      };
      return switch (method) {
        'POST' => _client.post(uri, headers: headers, body: encoded),
        'PATCH' => _client.patch(uri, headers: headers, body: encoded),
        'PUT' => _client.put(uri, headers: headers, body: encoded),
        'DELETE' => _client.delete(uri, headers: headers, body: encoded),
        _ => _client.get(uri, headers: headers),
      };
    }, expectedGeneration: generation);
    if (response == null) return null;
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      if (d is Map<String, dynamic>) decoded = d;
    } catch (_) {}
    return (status: response.statusCode, body: decoded);
  }

  /// A local explicit unverified flag refuses dispatch; the actual server
  /// route also requires verified email and is the capability authority.
  Future<({String owner, int generation})?> captureClinicalSession() =>
      _sessionStore.withCredentials((generation) async {
        if (generation == null || !_matchesExpectedGeneration(generation) ||
            await _sessionStore.readEmailVerified() == false) {
          return null;
        }
        final token = await _sessionStore.readToken();
        final owner = (await _sessionStore.readEmail())?.trim().toLowerCase();
        if (token == null || token.trim().isEmpty || owner == null ||
            owner.isEmpty) {
          return null;
        }
        return (owner: owner, generation: generation);
      });

  static int? _asInt(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }
}

/// The 14 shareable category keys (taxonomy v2, Shared Home
/// package, Dec 6, 2026), in Juno's signed order (the original 8
/// from build-mcp-sharing/JUNO-COPY.md §a2 keep their relative
/// order; the v2 entries slot into taxonomy position per
/// build-shared-home/JUNO-RULING.md). Stable server strings
/// (jot-server `CATEGORY_KEYS`); the server re-sorts any payload
/// into this order, and the app renders category lists in this
/// order too (Juno's {categories} slot rule).
const List<String> dataShareCategoryKeys = [
  'medications',
  'sleep',
  'daily_scores',
  'heart_rate_spikes',
  'resting_heart_rate',
  'hrv',
  'blood_pressure',
  'water',
  'habits',
  'streak',
  'badges_and_gems',
  'log_entries',
  'summaries',
  'reports',
];

/// Friend data sharing — one grant row from
/// `GET /api/data-shares/outgoing|incoming` (or the `share`
/// object a create/transition answers with). The other party is
/// nested under `recipient` (outgoing) or `sharer` (incoming);
/// the create/transition answers carry flat ids instead, which
/// parse with empty names (the screen re-fetches lists after a
/// write, so display rows always come from the list endpoints).
class DataShareDto {
  final String id;

  /// The other party's user id (recipient for outgoing, sharer
  /// for incoming).
  final String otherId;
  final String otherNickname;
  final String otherTag;

  /// Category keys (subset of [dataShareCategoryKeys]).
  final List<String> categories;

  /// pending | accepted | declined | revoked.
  final String status;
  final DateTime? createdAt;

  /// When the recipient responded (accept/decline) — the
  /// "since" date of an accepted share.
  final DateTime? respondedAt;

  const DataShareDto({
    required this.id,
    required this.otherId,
    required this.otherNickname,
    required this.otherTag,
    required this.categories,
    required this.status,
    this.createdAt,
    this.respondedAt,
  });

  bool get isPending => status == 'pending';
  bool get isAccepted => status == 'accepted';

  DataShareDto copyWith(
      {List<String>? categories, String? status, DateTime? respondedAt}) {
    return DataShareDto(
      id: id,
      otherId: otherId,
      otherNickname: otherNickname,
      otherTag: otherTag,
      categories: categories ?? this.categories,
      status: status ?? this.status,
      createdAt: createdAt,
      respondedAt: respondedAt ?? this.respondedAt,
    );
  }

  /// Tolerant parse; null for a row with no id. [outgoing]
  /// selects which nested party object to read.
  static DataShareDto? fromJson(Map<String, dynamic> json,
      {required bool outgoing}) {
    final rawId = json['id'];
    if (rawId == null) return null;
    final partyKey = outgoing ? 'recipient' : 'sharer';
    final party = json[partyKey];
    String otherId = '';
    String nickname = '';
    String tag = '';
    if (party is Map<String, dynamic>) {
      otherId = '${party['id'] ?? ''}';
      nickname = '${party['nickname'] ?? ''}';
      tag = '${party['tag'] ?? ''}';
    } else {
      // Flat create/transition shape: {recipientId} / {sharerId}.
      final flat = json[outgoing ? 'recipientId' : 'sharerId'];
      if (flat != null) otherId = '$flat';
    }
    final rawCats = json['categories'];
    final cats = <String>[];
    if (rawCats is List) {
      for (final c in rawCats) {
        if (c is String && dataShareCategoryKeys.contains(c)) {
          cats.add(c);
        }
      }
    }
    // Render order is Juno's §a2 order regardless of payload order.
    cats.sort((a, b) => dataShareCategoryKeys
        .indexOf(a)
        .compareTo(dataShareCategoryKeys.indexOf(b)));
    return DataShareDto(
      id: rawId.toString(),
      otherId: otherId,
      otherNickname: nickname,
      otherTag: tag,
      categories: cats,
      status: '${json['status'] ?? ''}',
      createdAt: AiConnectionDto._parseTimestamp(json['created_at']),
      respondedAt: AiConnectionDto._parseTimestamp(json['responded_at']),
    );
  }
}

/// Friend data sharing — one last-read row from
/// `GET /api/data-shares/last-read`: the latest successful shared
/// read of my data by one friend's AI, for one category.
class ShareLastReadDto {
  final String recipientId;
  final String nickname;
  final String tag;

  /// Category key (one of [dataShareCategoryKeys]).
  final String category;
  final DateTime? readAt;

  const ShareLastReadDto({
    required this.recipientId,
    required this.nickname,
    required this.tag,
    required this.category,
    this.readAt,
  });

  static ShareLastReadDto? fromJson(Map<String, dynamic> json) {
    final rawId = json['recipient_id'];
    final rawCat = json['category'];
    if (rawId == null || rawCat is! String || rawCat.isEmpty) {
      return null;
    }
    return ShareLastReadDto(
      recipientId: rawId.toString(),
      nickname: '${json['nickname'] ?? ''}',
      tag: '${json['tag'] ?? ''}',
      category: rawCat,
      readAt: AiConnectionDto._parseTimestamp(json['read_at']),
    );
  }
}

/// Round 18 — friend row from `GET /api/friends/list`.
/// Mirrors native `FriendDto`.
class FriendDto {
  final String id;
  final String nickname;
  final String tag;
  final String status;
  final int level;

  /// Community revamp (Option A, Nov 19, 2026): GAME stats from
  /// `GET /api/friends/list` — the server change is additive
  /// (`gemBalance` / `currentStreak` aliases on the joined profile
  /// row), so both default to 0 when the deployed server does not
  /// send them yet. Streak and gems are visible to confirmed
  /// friends; they are NOT gated by the health-data sharing opt-in.
  final int gemBalance;
  final int currentStreak;

  /// Profile picture (Nov 23, 2026): the friend's picked avatar id
  /// (`avatar_01`..`avatar_15`) from the friends list row's
  /// `avatarId` key. Null when the row carries no usable id — the
  /// row then renders its initials fallback, exactly as before.
  final String? avatarId;

  const FriendDto({
    required this.id,
    required this.nickname,
    required this.tag,
    required this.status,
    required this.level,
    this.gemBalance = 0,
    this.currentStreak = 0,
    this.avatarId,
  });

  factory FriendDto.fromJson(Map<String, dynamic> json) {
    final rawAvatarId = json['avatarId'];
    return FriendDto(
      id: '${json['id'] ?? ''}',
      nickname: '${json['nickname'] ?? ''}',
      tag: '${json['tag'] ?? ''}',
      status: '${json['status'] ?? ''}',
      // Tolerant: server numbers may arrive as strings.
      level: TabsBackend._asInt(json['level']) ?? 0,
      gemBalance:
          TabsBackend._asInt(json['gemBalance'] ?? json['gem_balance']) ??
              0,
      currentStreak: TabsBackend._asInt(json['currentStreak']) ?? 0,
      // Tolerant, mirroring the rest of this parser: only a
      // non-empty string is a picture id; anything else is none.
      avatarId: (rawAvatarId is String && rawAvatarId.trim().isNotEmpty)
          ? rawAvatarId
          : null,
    );
  }

  FriendDto copyWith({
    int? gemBalance,
    int? currentStreak,
    int? level,
    String? avatarId,
  }) {
    return FriendDto(
      id: id,
      nickname: nickname,
      tag: tag,
      status: status,
      level: level ?? this.level,
      gemBalance: gemBalance ?? this.gemBalance,
      currentStreak: currentStreak ?? this.currentStreak,
      avatarId: avatarId ?? this.avatarId,
    );
  }
}

/// MCP v1.1 — one AI connection row from `GET /api/api-tokens`.
/// Metadata only: the payload carries no secret material, and
/// [tokenPrefix] is deliberately NOT modelled — this app never
/// displays any part of a connection's credential.
class AiConnectionDto {
  final String id;
  final String name;
  final DateTime? connectedAt;
  final DateTime? lastUsedAt;

  const AiConnectionDto({
    required this.id,
    required this.name,
    this.connectedAt,
    this.lastUsedAt,
  });

  /// Tolerant parse (additive v1.1 fields are ignored). Returns
  /// null for a revoked row — the Connect an AI screen lists only
  /// connections that can still read — and for a row with no id.
  /// Revocation arrives either as the v1 `revoked_at` timestamp
  /// or a boolean `revoked` flag; both are honoured.
  static AiConnectionDto? fromJson(Map<String, dynamic> json) {
    if (json['revoked'] == true || json['revoked_at'] != null) {
      return null;
    }
    final rawId = json['id'];
    if (rawId == null) return null;
    final rawName = json['name'];
    return AiConnectionDto(
      id: rawId.toString(),
      name: (rawName is String && rawName.trim().isNotEmpty)
          ? rawName
          : 'Unknown app',
      connectedAt: _parseTimestamp(json['created_at']),
      lastUsedAt: _parseTimestamp(json['last_used_at']),
    );
  }

  /// ISO-8601 string or epoch (seconds or milliseconds) →
  /// device-local time; anything else is null (the row still
  /// renders, just without that line).
  static DateTime? _parseTimestamp(dynamic v) {
    if (v is String) {
      final parsed = DateTime.tryParse(v);
      return parsed?.toLocal();
    }
    if (v is num) {
      final n = v.toInt();
      if (n > 100000000000) {
        return DateTime.fromMillisecondsSinceEpoch(n).toLocal();
      }
      if (n > 1000000000) {
        return DateTime.fromMillisecondsSinceEpoch(n * 1000).toLocal();
      }
    }
    return null;
  }
}

/// Round 18 — friend notification from `GET /api/friends/notifications`.
/// Mirrors native `FriendNotificationDto`.
class FriendNotificationDto {
  final int id;
  final String type;
  final String message;
  final bool isRead;
  final String createdAt;
  final String? senderNickname;
  final String? senderTag;

  /// Round 48 — the pending friend request's id when [type] is
  /// `friend_request` (native `FriendNotificationDto.friendRequestId`,
  /// JotApi.kt). Round 18's port dropped this field, which is why
  /// accept/decline was impossible; native renders the buttons only
  /// when it is non-null.
  final int? friendRequestId;

  /// Profile picture id (`avatar_01`..`avatar_15`) of the sender when
  /// present on the notification row (`senderAvatarId`).
  final String? senderAvatarId;

  const FriendNotificationDto({
    required this.id,
    required this.type,
    required this.message,
    required this.isRead,
    required this.createdAt,
    this.senderNickname,
    this.senderTag,
    this.friendRequestId,
    this.senderAvatarId,
  });

  factory FriendNotificationDto.fromJson(Map<String, dynamic> json) {
    final rawAvatarId = json['senderAvatarId'] ?? json['avatarId'];
    return FriendNotificationDto(
      // Tolerant: server numbers may arrive as strings.
      id: TabsBackend._asInt(json['id']) ?? 0,
      type: '${json['type'] ?? ''}',
      message: '${json['message'] ?? ''}',
      isRead: json['isRead'] == true,
      createdAt: '${json['createdAt'] ?? ''}',
      senderNickname: json['senderNickname']?.toString(),
      senderTag: json['senderTag']?.toString(),
      friendRequestId: TabsBackend._asInt(json['friendRequestId']),
      senderAvatarId:
          (rawAvatarId is String && rawAvatarId.trim().isNotEmpty)
              ? rawAvatarId
              : null,
    );
  }

  FriendNotificationDto copyWith({bool? isRead, String? senderAvatarId}) {
    return FriendNotificationDto(
      id: id,
      type: type,
      message: message,
      isRead: isRead ?? this.isRead,
      createdAt: createdAt,
      senderNickname: senderNickname,
      senderTag: senderTag,
      friendRequestId: friendRequestId,
      senderAvatarId: senderAvatarId ?? this.senderAvatarId,
    );
  }
}

/// Friend Streaks (Design §4, Nov 23, 2026) — partner metadata nested
/// inside [FriendStreakIncomingDto] and [FriendStreakPairDto].
class FriendStreakPartnerDto {
  final String userId;
  final String nickname;
  final String tag;
  final String? avatarId;

  const FriendStreakPartnerDto({
    required this.userId,
    required this.nickname,
    required this.tag,
    this.avatarId,
  });

  factory FriendStreakPartnerDto.fromJson(Map<String, dynamic> json) {
    final rawAvatarId = json['avatarId'] ?? json['avatar_id'];
    return FriendStreakPartnerDto(
      userId: '${json['userId'] ?? json['id'] ?? ''}',
      nickname: '${json['nickname'] ?? ''}',
      tag: '${json['tag'] ?? ''}',
      avatarId: (rawAvatarId is String && rawAvatarId.trim().isNotEmpty)
          ? rawAvatarId
          : null,
    );
  }

  FriendStreakPartnerDto copyWith({
    String? userId,
    String? nickname,
    String? tag,
    String? avatarId,
  }) {
    return FriendStreakPartnerDto(
      userId: userId ?? this.userId,
      nickname: nickname ?? this.nickname,
      tag: tag ?? this.tag,
      avatarId: avatarId ?? this.avatarId,
    );
  }
}

/// Friend Streaks (Design §4) — one incoming invite row from
/// `GET /api/friends/streaks` (`incoming[]`).
class FriendStreakIncomingDto {
  final String pairId;
  final FriendStreakPartnerDto partner;
  final String? createdAt;

  const FriendStreakIncomingDto({
    required this.pairId,
    required this.partner,
    this.createdAt,
  });

  String get userId => partner.userId;
  String get nickname => partner.nickname;
  String get tag => partner.tag;
  String? get avatarId => partner.avatarId;

  factory FriendStreakIncomingDto.fromJson(Map<String, dynamic> json) {
    final rawPartner = json['partner'];
    final partner = rawPartner is Map<String, dynamic>
        ? FriendStreakPartnerDto.fromJson(rawPartner)
        : FriendStreakPartnerDto.fromJson(json);
    final rawCreated = json['createdAt'] ?? json['created_at'];
    return FriendStreakIncomingDto(
      pairId: '${json['pairId'] ?? json['id'] ?? ''}',
      partner: partner,
      createdAt: rawCreated?.toString(),
    );
  }

  FriendStreakIncomingDto copyWith({
    String? pairId,
    FriendStreakPartnerDto? partner,
    String? createdAt,
  }) {
    return FriendStreakIncomingDto(
      pairId: pairId ?? this.pairId,
      partner: partner ?? this.partner,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}

/// Friend Streaks (Design §4) — one active pair view from
/// `GET /api/friends/streaks` (`pairs[]`).
class FriendStreakPairDto {
  final String pairId;
  final FriendStreakPartnerDto partner;
  final String status;
  final int count;
  final int best;
  final bool viewerFinishedToday;
  final bool partnerFinishedToday;
  final String statusKind;
  final bool freezeKeptAlive;
  final bool viewerNudgedToday;

  const FriendStreakPairDto({
    required this.pairId,
    required this.partner,
    this.status = 'active',
    this.count = 0,
    this.best = 0,
    this.viewerFinishedToday = false,
    this.partnerFinishedToday = false,
    this.statusKind = '',
    this.freezeKeptAlive = false,
    this.viewerNudgedToday = false,
  });

  String get userId => partner.userId;
  String get nickname => partner.nickname;
  String get tag => partner.tag;
  String? get avatarId => partner.avatarId;

  factory FriendStreakPairDto.fromJson(Map<String, dynamic> json) {
    final rawPartner = json['partner'];
    final partner = rawPartner is Map<String, dynamic>
        ? FriendStreakPartnerDto.fromJson(rawPartner)
        : FriendStreakPartnerDto.fromJson(json);
    return FriendStreakPairDto(
      pairId: '${json['pairId'] ?? json['id'] ?? ''}',
      partner: partner,
      status: '${json['status'] ?? 'active'}',
      count: TabsBackend._asInt(json['count']) ?? 0,
      best: TabsBackend._asInt(json['best']) ?? 0,
      viewerFinishedToday: json['viewerFinishedToday'] == true,
      partnerFinishedToday: json['partnerFinishedToday'] == true,
      statusKind: '${json['statusKind'] ?? ''}',
      freezeKeptAlive: json['freezeKeptAlive'] == true,
      viewerNudgedToday: json['viewerNudgedToday'] == true,
    );
  }

  FriendStreakPairDto copyWith({
    String? pairId,
    FriendStreakPartnerDto? partner,
    String? status,
    int? count,
    int? best,
    bool? viewerFinishedToday,
    bool? partnerFinishedToday,
    String? statusKind,
    bool? freezeKeptAlive,
    bool? viewerNudgedToday,
  }) {
    return FriendStreakPairDto(
      pairId: pairId ?? this.pairId,
      partner: partner ?? this.partner,
      status: status ?? this.status,
      count: count ?? this.count,
      best: best ?? this.best,
      viewerFinishedToday: viewerFinishedToday ?? this.viewerFinishedToday,
      partnerFinishedToday: partnerFinishedToday ?? this.partnerFinishedToday,
      statusKind: statusKind ?? this.statusKind,
      freezeKeptAlive: freezeKeptAlive ?? this.freezeKeptAlive,
      viewerNudgedToday: viewerNudgedToday ?? this.viewerNudgedToday,
    );
  }
}

/// Friend Streaks (Design §4) — full response envelope from
/// `GET /api/friends/streaks`:
/// `{ incoming: [...], outgoingPending: [friendId...], pairs: [pairView...] }`.
class FriendStreaksDto {
  final List<FriendStreakIncomingDto> incoming;
  final List<String> outgoingPending;

  /// Optional map of `friendId -> pairId` for outgoing pending invites
  /// when the server or a local invite response provides a pairId,
  /// enabling EDIT-mode cancellation via `POST /api/friends/streaks/remove`.
  final Map<String, String> outgoingPendingPairIds;
  final List<FriendStreakPairDto> pairs;

  const FriendStreaksDto({
    this.incoming = const [],
    this.outgoingPending = const [],
    this.outgoingPendingPairIds = const {},
    this.pairs = const [],
  });

  static const FriendStreaksDto empty = FriendStreaksDto();

  factory FriendStreaksDto.fromJson(Map<String, dynamic> json) {
    final incoming = <FriendStreakIncomingDto>[];
    final rawIncoming = json['incoming'];
    if (rawIncoming is List) {
      for (final item in rawIncoming) {
        if (item is Map<String, dynamic>) {
          try {
            incoming.add(FriendStreakIncomingDto.fromJson(item));
          } catch (_) {
            // Skip malformed rows — never fail the whole payload.
          }
        }
      }
    }

    final outgoingPending = <String>[];
    final outgoingPairIds = <String, String>{};
    final rawOutgoing = json['outgoingPending'];
    if (rawOutgoing is List) {
      for (final item in rawOutgoing) {
        if (item is String && item.trim().isNotEmpty) {
          outgoingPending.add(item);
        } else if (item is Map<String, dynamic>) {
          final partner = item['partner'];
          final friendId = '${item['friendId'] ?? item['userId'] ?? (partner is Map ? partner['userId'] : '') ?? ''}';
          final pairId = '${item['pairId'] ?? item['id'] ?? ''}';
          if (friendId.isNotEmpty) {
            outgoingPending.add(friendId);
            if (pairId.isNotEmpty) outgoingPairIds[friendId] = pairId;
          }
        }
      }
    }

    final pairs = <FriendStreakPairDto>[];
    final rawPairs = json['pairs'];
    if (rawPairs is List) {
      for (final item in rawPairs) {
        if (item is Map<String, dynamic>) {
          try {
            final dto = FriendStreakPairDto.fromJson(item);
            // Design §7: ended pairs are never listed in active pairs.
            // History statuses (ended / removed / declined) are not
            // live pairs — the ended notification carries them, and
            // the friend becomes invitable again.
            if (dto.status != 'ended' &&
                dto.status != 'removed' &&
                dto.status != 'declined') {
              pairs.add(dto);
            }
          } catch (_) {
            // Skip malformed rows — never fail the whole payload.
          }
        }
      }
    }

    return FriendStreaksDto(
      incoming: incoming,
      outgoingPending: outgoingPending,
      outgoingPendingPairIds: outgoingPairIds,
      pairs: pairs,
    );
  }

  FriendStreaksDto copyWith({
    List<FriendStreakIncomingDto>? incoming,
    List<String>? outgoingPending,
    Map<String, String>? outgoingPendingPairIds,
    List<FriendStreakPairDto>? pairs,
  }) {
    return FriendStreaksDto(
      incoming: incoming ?? this.incoming,
      outgoingPending: outgoingPending ?? this.outgoingPending,
      outgoingPendingPairIds:
          outgoingPendingPairIds ?? this.outgoingPendingPairIds,
      pairs: pairs ?? this.pairs,
    );
  }
}

/// Round 48 — one friend's shared today stats from
/// `GET /api/friends/data/{friendId}`. Mirrors native
/// `FriendDetailDto` (JotApi.kt). Every stat is nullable: native
/// renders "·" for a missing stat, and [sharingEnabled] false shows
/// the "turned off data sharing" state instead of stats.
class FriendDetail {
  final String friendId;
  final String nickname;
  final String tag;
  final bool sharingEnabled;
  final int? todaySleepMins;
  final int? todayAvgHr;
  final int? todayScore;
  final int? todaySpikes;
  final int? todaySleepDebt;

  /// Community revamp (Option A, Nov 19, 2026): GAME stats, shown
  /// to confirmed friends even when [sharingEnabled] is false —
  /// only the health stats above sit behind the sharing gate.
  /// Non-nullable with an honest 0 default: 0 streak / 0 gems are
  /// real values, unlike the nullable health stats' "·" rendering.
  final int gemBalance;
  final int currentStreak;

  const FriendDetail({
    required this.friendId,
    required this.nickname,
    required this.tag,
    required this.sharingEnabled,
    this.todaySleepMins,
    this.todayAvgHr,
    this.todayScore,
    this.todaySpikes,
    this.todaySleepDebt,
    this.gemBalance = 0,
    this.currentStreak = 0,
  });

  /// Parses the `data` object of a `FriendDetailResponse`. Null when
  /// the payload isn't detail-shaped. Never throws.
  static FriendDetail? fromJson(dynamic raw) {
    if (raw is! Map<String, dynamic>) return null;
    try {
      return FriendDetail(
        friendId: '${raw['friendId'] ?? ''}',
        nickname: '${raw['nickname'] ?? ''}',
        tag: '${raw['tag'] ?? ''}',
        sharingEnabled: raw['sharingEnabled'] == true,
        todaySleepMins: TabsBackend._asInt(raw['todaySleepMins']),
        todayAvgHr: TabsBackend._asInt(raw['todayAvgHr']),
        todayScore: TabsBackend._asInt(raw['todayScore']),
        todaySpikes: TabsBackend._asInt(raw['todaySpikes']),
        todaySleepDebt: TabsBackend._asInt(raw['todaySleepDebt']),
        gemBalance:
            TabsBackend._asInt(raw['gemBalance'] ?? raw['gem_balance']) ??
                0,
        currentStreak: TabsBackend._asInt(raw['currentStreak']) ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

typedef _BackendSessionKey = ({String baseUrl, int generation, String token});
typedef _RequestSession = ({int generation, String token});

/// Round 31 — internal outcome of the single-flight refresh.
/// Never leaves this file; callers of the backend only see the
/// retried response or their normal failure result.
sealed class _RefreshOutcome {
  const _RefreshOutcome();
}

/// Refresh succeeded (or a concurrent caller already rotated the
/// token) — retry with the current bearer if the generation still matches.
class _RefreshSucceeded extends _RefreshOutcome {
  const _RefreshSucceeded();
}

class _RefreshTemporary extends _RefreshOutcome {
  const _RefreshTemporary();
}

/// Definitive refresh failure — the session has already been
/// cleared and [TabsBackend.onSessionExpired] fired by the wrapper.
class _RefreshDefinitive extends _RefreshOutcome {
  const _RefreshDefinitive();
}
,
    );
    final detail = [
      'HTTP $code',
      if (code >= 200 && code < 300) 'missing_download_url',
      if (error is String && knownErrors.contains(error)) error,
      if (requestId != null && uuid.hasMatch(requestId)) 'Request $requestId',
    ];
    return (url: null, diagnostic: detail.join(' · '));
  }

  /// Reports a completed share of the Wrapped deck's final
  /// (closing) card (`POST /api/wrapped/:year/share`, jot-server
  /// PR #138). The body is empty on purpose: the server derives
  /// the user, cycle and card from the session and the stored
  /// deck, and ignores any client-supplied amount, id or flag. It
  /// answers 200 `{granted: 50}` on the first final-card report
  /// and 200 `{granted: 0}` for every later one.
  ///
  /// One attempt, no app-level retry (the server's idempotency is
  /// only a backstop). Returns the granted amount on HTTP 200, or
  /// null on any failure. Callers treat it as failure-silent: the
  /// reward is a bonus and never surfaces an error.
  Future<int?> postWrappedShare(int year) async {
    final result =
        await _postJsonWithStatus('/api/wrapped/$year/share', const {});
    if (result.statusCode != 200) return null;
    final granted = result.body?['granted'];
    return granted is num ? granted.toInt() : null;
  }

  /// Round 48 — push coach sessions, mirroring native
  /// `SyncManager.syncCoachSessions` → `POST api/sync/coach_sessions`
  /// with `SyncCoachSessionsRequest{sessions}` (JotApi.kt). Callers
  /// send ONLY the sessions they created/changed (native syncs its
  /// unsynced rows the same way).
  ///
  /// Round 57 — true only when the server's `{synced: n}` accounts
  /// for EVERY row sent, not merely on HTTP 200. The pre-Round-57
  /// status-only check trusted any 200: the original server handler
  /// silently skipped messages whose session check failed while
  /// still returning 200, so a chat could report "saved" with rows
  /// missing. The restored handler counts rows already stored by an
  /// idempotent retry, so an exact match is the honest success test.
  /// A 200 without a usable `synced` count fails closed.
  Future<bool> syncCoachSessions(
      List<Map<String, dynamic>> sessions) async {
    final res = await _postJsonMap(
        '/api/sync/coach_sessions', {'sessions': sessions});
    return _syncedAll(res, sessions.length);
  }

  /// Round 48 — push coach messages, mirroring native
  /// `SyncManager.syncCoachMessages` → `POST api/sync/coach_messages`
  /// with `SyncCoachMessagesRequest{messages}` (JotApi.kt). True
  /// only on the same Round 57 full-batch verification as
  /// [syncCoachSessions].
  Future<bool> syncCoachMessages(
      List<Map<String, dynamic>> messages) async {
    final res = await _postJsonMap(
        '/api/sync/coach_messages', {'messages': messages});
    return _syncedAll(res, messages.length);
  }

  /// Round 57 — whether a sync response body proves the server holds
  /// all [sent] rows of the batch. Tolerant of a string count (the
  /// server serializes int8 values as JSON strings elsewhere in its
  /// payloads); null/missing/partial counts are failures.
  static bool _syncedAll(Map<String, dynamic>? res, int sent) {
    if (res == null) return false;
    final synced = _asInt(res['synced']);
    return synced != null && synced == sent;
  }

  /// Round 48 — delete a coach session server-side, mirroring native
  /// `CoachHistoryViewModel.deleteSession` / `CoachViewModel.
  /// deleteCurrentSession` → `DELETE api/sync/coach_sessions/{id}`
  /// (JotApi.kt). True on HTTP 200.
  Future<bool> deleteCoachSession(String id) =>
      _delete('/api/sync/coach_sessions/${Uri.encodeComponent(id)}');

  /// Round 48 — AI title for a new coach session, mirroring native
  /// `LogRepository.generateCoachTitle` → `POST api/ai/coach/title`
  /// with `TitleRequest{firstMessage}` → `TitleResponse{title}`
  /// (JotApi.kt). Null on any failure (native falls back to "Chat").
  Future<String?> fetchCoachTitle(String firstMessage) async {
    final res = await postAi('/api/ai/coach/title', {
      'firstMessage': firstMessage,
    });
    final title = res?['title'];
    if (title is String && title.trim().isNotEmpty) return title.trim();
    return null;
  }

  /// Round 48 — classify a coach-proposed note into a log category,
  /// mirroring native `LogRepository.handleCoachNote` →
  /// `GeminiService.classifyCoachNoteCategory` →
  /// `POST api/ai/classify-coach-note` with
  /// `ClassifyAndCleanRequest{noteText, categories}` (JotApi.kt).
  /// Returns the category id, or null on any failure (native falls
  /// back to category 7, "General").
  Future<String?> classifyCoachNote(
      String noteText, Map<String, String> categories) async {
    final res = await postAi('/api/ai/classify-coach-note', {
      'noteText': noteText,
      'categories': categories,
    });
    final result = res?['result'];
    if (result is Map<String, dynamic>) {
      // GAP-18: category ids are strings (the request's category
      // map is keyed by the string id, so the classifier echoes
      // that form — a UUID for new-scheme categories, the decimal
      // string for legacy ones).
      final raw = result['categoryId'];
      if (raw is num) return '${raw.toInt()}';
      if (raw is String && raw.isNotEmpty) return raw;
    }
    return null;
  }

  /// Dec 2026 speak screen — `POST api/ai/parse-voice-log`.
  ///
  /// Sends the finished transcript and the user's own category list, and
  /// gets back the fields the confirm sheet shows. Returns null on any
  /// failure; the screen then shows the raw transcript with the fields
  /// blank, so a failed parse never costs the user what they said.
  Future<VoiceLogParse?> parseVoiceLog(
      String transcript, Map<String, String> categories) async {
    final res = await postAi('/api/ai/parse-voice-log', {
      'transcript': transcript,
      'categories': categories,
    });
    final result = res?['result'];
    if (result is! Map<String, dynamic>) return null;
    return VoiceLogParse.fromJson(result, fallbackText: transcript);
  }

  /// Round 48 — push knowledge documents, mirroring native
  /// `SyncManager.syncDocuments` → `POST api/sync/documents` with
  /// `SyncDocumentsRequest{documents}` (JotApi.kt).
  ///
  /// Round 65 — upgraded to the Round 57 verified pattern: true
  /// only when the restored handler's `{synced: n}` accounts for
  /// EVERY row sent. The handler counts rows an idempotent retry
  /// already stored, so an exact match is the honest success test;
  /// a 200 without a usable count (or a partial count) fails
  /// closed — the pre-R65 status-only check could report a save
  /// the server never stored.
  Future<bool> syncDocuments(List<Map<String, dynamic>> documents) async {
    final result = await syncDocumentsDetailed(documents);
    return result != null;
  }

  /// Docfix (Oct 2026) — [syncDocuments] plus the server's additive
  /// import-dedupe report. The fixed sync/documents handler strips
  /// whitespace-wrapped base64 at the boundary and dedupes by
  /// content: when a sent row's bytes are byte-identical to a
  /// document already stored under a different id, the row is NOT
  /// stored again; it still counts toward `synced`, and the
  /// response carries `deduplicated: {sentId: canonicalId}` so the
  /// client adopts the existing row. Returns null when the batch is
  /// not fully accounted for (the [syncDocuments] failure rule);
  /// otherwise the deduplicated map (empty when nothing deduped,
  /// and also empty against a pre-fix server that never sends it).
  Future<Map<String, String>?> syncDocumentsDetailed(
      List<Map<String, dynamic>> documents) async {
    final res =
        await _postJsonMap('/api/sync/documents', {'documents': documents});
    if (!_syncedAll(res, documents.length)) return null;
    final deduped = <String, String>{};
    final raw = res?['deduplicated'];
    if (raw is Map) {
      for (final e in raw.entries) {
        final from = '${e.key}';
        final to = '${e.value}';
        if (from.isNotEmpty && to.isNotEmpty) deduped[from] = to;
      }
    }
    return deduped;
  }

  /// Docfix (Oct 2026) — strips ALL whitespace (spaces, tabs, CR,
  /// LF) from a base64 payload. Native-era uploads stored
  /// CRLF-wrapped base64 (android.util.Base64.DEFAULT wraps at 76
  /// columns) and Gemini rejects wrapped data outright; the server
  /// now strips at every boundary too, and the client mirrors it
  /// (defense in depth) so a legacy wrapped row still extracts.
  static String stripBase64Whitespace(String data) =>
      data.replaceAll(RegExp(r'\s+'), '');

  /// Round 65 — delete one knowledge document, mirroring native
  /// `LogRepository.deleteDocument` → `DELETE api/sync/documents/{id}`
  /// (JotApi.kt). True on HTTP 200.
  Future<bool> deleteDocument(String id) =>
      _delete('/api/sync/documents/${Uri.encodeComponent(id)}');

  /// Round 65 — fetch one document's base64 file data, mirroring
  /// native's restore read `GET api/sync/documents/{id}` decoded as
  /// `AiResponse<String>` (JotApi.kt). The restored handler carries
  /// the bytes under BOTH `result` (the field native reads) and
  /// `fileData`; either is accepted. Null on any failure.
  Future<String?> fetchDocumentData(String id) async {
    final res =
        await _getJson('/api/sync/documents/${Uri.encodeComponent(id)}');
    if (res == null) return null;
    final result = res['result'];
    if (result is String && result.isNotEmpty) {
      return stripBase64Whitespace(result);
    }
    final fileData = res['fileData'];
    if (fileData is String && fileData.isNotEmpty) {
      return stripBase64Whitespace(fileData);
    }
    return null;
  }

  /// Round 65 — extraction, mirroring native
  /// `GeminiService.processDocumentFile` → `POST api/ai/process-document`
  /// with `ProcessDocumentRequest{mimeType, base64Data}` (JotApi.kt)
  /// → `AiResponse<String>.result`: the Gemini transcription of the
  /// document, produced server-side. Returns the text (possibly
  /// empty when nothing readable was found), or null on any failure
  /// (transport, non-200, malformed body) — callers surface the
  /// failure as an honest extraction state, never a fake ready.
  Future<String?> processDocument(String mimeType, String base64Data) async {
    final res = await postAi('/api/ai/process-document', {
      'mimeType': mimeType,
      // Docfix: never send whitespace-wrapped base64 (see
      // [stripBase64Whitespace]) — Gemini rejects it with a 500.
      'base64Data': stripBase64Whitespace(base64Data),
    });
    final result = res?['result'];
    return result is String ? result : null;
  }

  /// Authenticated POST returning the decoded JSON body on HTTP 200,
  /// null on any failure (transport, non-200, malformed body).
  Future<Map<String, dynamic>?> _postJsonMap(
      String path, Map<String, dynamic> body) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ));
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Round 18 — authenticated POST to an `api/ai/*` endpoint with a JSON
  /// body → decoded JSON object, or null on any failure. Used by the
  /// AI-backed tools (food checker, tips, coach). The token is used
  /// only in the header; never logged.
  /// Designed Report package (Mason's server lane, Dec 1,
  /// 2026): the report-preferences endpoints.
  /// `GET /api/report-preferences` →
  /// `{focusLabels: string[]|null, theme: 'light'|'dark'}`.
  /// Null on any failure.
  Future<({List<String>? focusLabels, String theme})?>
      fetchReportPreferences() async {
    final body = await _getJson('/api/report-preferences');
    if (body == null) return null;
    final rawLabels = body['focusLabels'];
    return (
      focusLabels: rawLabels is List
          ? [for (final e in rawLabels) e.toString()]
          : null,
      theme: body['theme'] == 'dark' ? 'dark' : 'light',
    );
  }

  /// `PUT /api/report-preferences` with either field optional:
  /// focusLabels null/[] clears the saved focus (inference
  /// resumes); theme saves the PDF theme choice. True on HTTP
  /// 200.
  Future<bool> saveReportPreferences({
    List<String>? focusLabels,
    bool clearFocus = false,
    String? theme,
  }) async {
    final payload = <String, dynamic>{};
    if (clearFocus) {
      payload['focusLabels'] = null;
    } else if (focusLabels != null) {
      payload['focusLabels'] = focusLabels;
    }
    if (theme != null) payload['theme'] = theme;
    final response = await _sendAuthed((token) => _client.put(
          Uri.parse('$_baseUrl/api/report-preferences'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(payload),
        ));
    return response?.statusCode == 200;
  }

  Future<Map<String, dynamic>?> postAi(
      String path, Map<String, dynamic> body) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ));
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Round 66 — status-carrying variant of [postAi] for the clinical
  /// report call (`POST /api/ai/report`, native
  /// `GeminiService.getMedicalReportSummaryFromSnapshot`): native
  /// captures the HTTP status + the server's `error`/`message` field
  /// so its failure-reason mapping can tell a 401 from a 429 from a
  /// 5xx. Returns `(statusCode: null, ...)` when no HTTP response
  /// arrived, with `transportFailure` classifying why: the shared
  /// transport timeout, a genuine no-response transport failure, or
  /// no stored session (no request attempted). The server error
  /// text is returned for INTERNAL mapping only — callers must map
  /// it to a plain-language reason and never render it (native
  /// `AiFailureReasons` reads only the status).
  Future<
      ({
        int? statusCode,
        Map<String, dynamic>? body,
        String? serverError,
        AiTransportFailure? transportFailure,
      })> postAiDetailed(String path, Map<String, dynamic> body,
          {Duration? timeoutOverride}) async {
    // This call — and only this call — runs on the dedicated
    // [aiRequestTimeout] budget (60s, native's per-attempt cap);
    // the shared 20s [requestTimeout] is unchanged for every
    // other call. Its timeout (and every other no-response
    // outcome) is CLASSIFIED instead of collapsed to a bare null
    // (Juno Ruling 3). [timeoutOverride] is a test seam.
    //
    // R-1 F2: the body is encoded BEFORE dispatch, outside the
    // transport try/catch. Previously jsonEncode ran inside the
    // send closure, so an encode throw was caught as a transport
    // no-response and recorded as "no connection" — a local
    // failure wearing a network label. An encode throw now
    // returns the preDispatch classification and no request is
    // attempted.
    final String encodedBody;
    try {
      encodedBody = jsonEncode(body);
    } catch (_) {
      return (
        statusCode: null,
        body: null,
        serverError: null,
        transportFailure: AiTransportFailure.preDispatch,
      );
    }
    final sent = await _sendAuthedDetailed(
      (token) => _client.post(
        Uri.parse('$_baseUrl$path'),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
        body: encodedBody,
      ),
      timeout: timeoutOverride ?? aiRequestTimeout,
    );
    final response = sent.response;
    if (response == null) {
      return (
        statusCode: null,
        body: null,
        serverError: null,
        transportFailure: sent.failure,
      );
    }
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      if (d is Map<String, dynamic>) decoded = d;
    } catch (_) {
      decoded = null;
    }
    if (response.statusCode == 200) {
      return (
        statusCode: 200,
        body: decoded,
        serverError: null,
        transportFailure: null,
      );
    }
    // Native error extraction (GeminiService): `error`, else
    // `message`, else the raw body.
    String? serverError;
    if (decoded != null) {
      final e = decoded['error'] ?? decoded['message'];
      if (e != null) serverError = '$e';
    }
    serverError ??= response.body.isEmpty ? null : response.body;
    return (
      statusCode: response.statusCode,
      body: null,
      serverError: serverError,
      transportFailure: null,
    );
  }

  /// VC 100131 (Round 3) — report-result pickup:
  /// `GET /api/ai/report/result/:generationId`, through the SAME
  /// authed detailed machinery as the report POST (in-flight
  /// refresh awaited, one refresh + resend on 401), so its
  /// session semantics match the POST exactly. Owner-scoped
  /// server-side by the JWT: another account's identity answers
  /// identically to a nonexistent one.
  ///
  /// This method NEVER throws and NEVER returns a generation
  /// failure for a pickup-side problem: any transport failure
  /// talking to the pickup endpoint maps to [PickupUnreachable],
  /// which callers treat as "pickup is best-effort recovery,
  /// fall through to a POST" — never as a user-visible failure.
  Future<ReportPickupOutcome> fetchReportPickup(String generationId) async {
    final sent = await _sendAuthedDetailed(
      (token) => _client.get(
        Uri.parse('$_baseUrl/api/ai/report/result/$generationId'),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
      ),
      timeout: aiRequestTimeout,
    );
    final response = sent.response;
    if (response == null) return const PickupUnreachable();
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      if (d is Map<String, dynamic>) decoded = d;
    } catch (_) {
      decoded = null;
    }
    final bodyStatus = decoded?['status'];
    // Mapping: HTTP status first, body `status` field second.
    switch (response.statusCode) {
      case 200:
        // Deploy-B combined serve: the body may carry BOTH a
        // compat `result` string (v2 markup — required by the
        // old VC 100212 pickup parser) AND top-level
        // `computedMetrics`. Extract the object FIRST and carry
        // it on the PickupReady in both branches below: a
        // combined pickup is a unified report whose narrative
        // happens to be present, not a legacy narrative-only
        // row. Legacy result-only rows (no object) behave
        // exactly as before.
        final rawMetrics = decoded?['computedMetrics'];
        final Map<String, dynamic>? metrics =
            rawMetrics is Map<String, dynamic>
                ? rawMetrics
                : rawMetrics is Map
                    ? rawMetrics.cast<String, dynamic>()
                    : null;
        final result = decoded?['result'];
        if (result is String && result.trim().isNotEmpty) {
          return PickupReady(result,
              completedAt: _parsePickupCompletedAt(decoded?['completedAt']),
              computedMetrics: metrics);
        }
        // Unified envelope serve (deploy B): the body carries
        // `computedMetrics` and NO narrative `result` — that is
        // a complete unified report, not an unusable response.
        if (metrics != null) {
          return PickupReady('',
              completedAt: _parsePickupCompletedAt(decoded?['completedAt']),
              computedMetrics: metrics);
        }
        // A 200 without a usable narrative or envelope is an
        // unusable pickup response, not a generation outcome:
        // fall through to a POST rather than inventing a failure.
        return const PickupUnreachable();
      case 202:
        final hint = decoded?['retryAfterMs'];
        return PickupRunning(
            retryAfterMs: hint is num ? hint.toInt() : null);
      case 410:
        return const PickupExpired();
      case 404:
        return const PickupNotFound();
    }
    // Body `status` second, for any other HTTP status.
    if (bodyStatus == 'expired') return const PickupExpired();
    if (bodyStatus == 'not_found') return const PickupNotFound();
    if (bodyStatus == 'running') {
      final hint = decoded?['retryAfterMs'];
      return PickupRunning(retryAfterMs: hint is num ? hint.toInt() : null);
    }
    // Anything else with an HTTP status IS the stored mapped
    // failure (the stored status + { error }), including the
    // stored cancelled answer (unreachable behind the client's
    // cancel tombstone, mapped here only for completeness).
    final e = decoded?['error'] ?? decoded?['message'];
    return PickupFailed(response.statusCode,
        error: e == null ? null : '$e');
  }

  static DateTime? _parsePickupCompletedAt(Object? raw) {
    if (raw is num) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    }
    if (raw is String) return DateTime.tryParse(raw);
    return null;
  }

  /// VC 100131 (Round 3) — cancel invalidation:
  /// `DELETE /api/ai/report/result/:generationId` (Juno R8-2:
  /// owner-scoped; a running row is marked cancelled and its
  /// completion write is discarded server-side; a ready/failed
  /// row is deleted). Fire-and-forget BY CONTRACT: every outcome
  /// — transport failure, no session, any status — is swallowed.
  /// The client's journal tombstone (written on the Cancel tap
  /// itself) is what guarantees the cancelled identity is never
  /// picked up or re-POSTed, independently of whether this
  /// DELETE landed.
  Future<void> invalidateReportGeneration(String generationId) async {
    try {
      await _sendAuthedDetailed(
        (token) => _client.delete(
          Uri.parse('$_baseUrl/api/ai/report/result/$generationId'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
        ),
      );
    } catch (_) {
      // Best-effort by contract (see above).
    }
  }

  /// Current/best streak from `/api/sync/pull`. Nulls on any failure —
  /// the streak row renders "--".
  Future<({int? current, int? best})> fetchStreak() async {
    // Oct 26, 2026 — reads through the shared TTL pull cache like
    // every other pull view (fetchSyncPull); write paths invalidate
    // or epoch-guard the cache, so the streak cannot go stale past a
    // local write.
    final body = await fetchSyncPull();
    final profile = body?['profile'];
    if (profile is! Map<String, dynamic>) {
      return (current: null, best: null);
    }
    return (
      current: _asInt(profile['currentStreak']),
      best: _asInt(profile['bestStreak']),
    );
  }

  /// The full authoritative streak record from `/api/sync/pull`
  /// (VC 100115): the counters plus the day-level `streakState`
  /// blob. [succeeded] is false ONLY when the pull itself failed —
  /// the streak store's anti-fabrication rule turns on that
  /// distinction (a successful pull with no streak fields is a
  /// confirmed-empty record, not a failure).
  Future<
      ({
        bool succeeded,
        int? current,
        int? best,
        String? stateJson,
        int? purchasedFreezes,
        int? gemBalance
      })> fetchStreakRecord() async {
    final body = await fetchSyncPull();
    if (body == null) {
      return (
        succeeded: false,
        current: null,
        best: null,
        stateJson: null,
        purchasedFreezes: null,
        gemBalance: null
      );
    }
    final profile = body['profile'];
    if (profile is! Map<String, dynamic>) {
      return (
        succeeded: true,
        current: null,
        best: null,
        stateJson: null,
        purchasedFreezes: null,
        gemBalance: null
      );
    }
    final rawState = profile['streakState'];
    return (
      succeeded: true,
      current: _asInt(profile['currentStreak']),
      best: _asInt(profile['bestStreak']),
      stateJson: rawState is String ? rawState : null,
      // The server purchased-freeze column (streak upgrade A2).
      // The server contract names the pull field
      // `purchased_freezes`; the camelCase twin is accepted so
      // either serialization of the profile row parses.
      purchasedFreezes: _asInt(
          profile['purchased_freezes'] ?? profile['purchasedFreezes']),
      // Gems (Nov 19, 2026; jot-server PR #41): the pull profile
      // carries `gem_balance` — the ONE balance source for the
      // Home pill and the buy surface. The camelCase twin is
      // accepted like purchasedFreezes above.
      gemBalance:
          _asInt(profile['gem_balance'] ?? profile['gemBalance']),
    );
  }

  /// Status-carrying authenticated POST (the verify-endpoint
  /// shape): returns the HTTP status and decoded body (null body
  /// on transport failure or an unparseable response).
  Future<({int? statusCode, Map<String, dynamic>? body})> _postAuthedWithStatus(
    String path,
    Map<String, dynamic> body,
  ) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ));
    if (response == null) return (statusCode: null, body: null);
    try {
      final decoded = jsonDecode(response.body);
      return (
        statusCode: response.statusCode,
        body: decoded is Map<String, dynamic> ? decoded : null,
      );
    } catch (_) {
      return (statusCode: response.statusCode, body: null);
    }
  }

  /// Gems grant (jot-server PR #41): `POST /api/gems/grant {key}`
  /// → 200 `{gemBalance, amount, alreadyGranted}`. The amount is
  /// derived SERVER-side from the key kind (daily +5, milestone
  /// 7/30/100+ +25/+50/+100, perfect week +20); a replay answers
  /// `alreadyGranted: true` with the current balance and never
  /// double-grants.
  Future<({int? statusCode, Map<String, dynamic>? body})> grantGems(
    String key,
  ) =>
      _postAuthedWithStatus('/api/gems/grant', {'key': key});

  /// Gems spend (jot-server PR #41): `POST /api/gems/spend/freeze
  /// {spendId}` → 200 `{gemBalance, purchasedFreezes,
  /// alreadyGranted}`; 409 `{error: freeze_cap_reached |
  /// insufficient_gems, gemBalance, purchasedFreezes}`. (Before
  /// the Nov 21, 2026 gem-buy rule change the server could also
  /// answer `purchased_already_held`; it no longer returns that
  /// code for gem spends, and [GemService.spendOnFreeze] maps a
  /// legacy answer to a silent re-sync.) The spendId is
  /// client-generated, unique per user intent; a replayed
  /// spendId is a replay, never a double charge.
  Future<({int? statusCode, Map<String, dynamic>? body})> spendGemsOnFreeze(
    String spendId,
  ) =>
      _postAuthedWithStatus('/api/gems/spend/freeze', {'spendId': spendId});

  /// Dev gems grant (DEV GEMS package, Nov 27, 2026):
  /// `POST /api/gems/dev-grant {grantId}` → 200 `{granted: 1000,
  /// balance, replayed}`; 403 when the account is not a dev
  /// account (the server credits nothing and writes no ledger
  /// row). The server credits exactly 1,000 gems through the gem
  /// ledger, marked `dev_grant`. The grantId is client-generated,
  /// unique per deliberate tap; a replayed grantId is a replay,
  /// never a double grant. Raw status + body out;
  /// [GemService.devGrant] owns the interpretation and the
  /// balance adoption.
  Future<({int? statusCode, Map<String, dynamic>? body})> devGrantGems(
    String grantId,
  ) =>
      _postAuthedWithStatus('/api/gems/dev-grant', {'grantId': grantId});

  /// Chests inventory (CHESTS package, Nov 26, 2026):
  /// `GET /api/chests` → 200 `{chests: [{id, tier, createdAt}],
  /// counts: {daily, streak, mega, total}}` (unopened only; tier
  /// strings lowercase). Raw body out; [ChestService] owns parsing.
  /// Null on any failure — the caller keeps its last inventory.
  Future<Map<String, dynamic>?> fetchChestsRaw() => _getJson('/api/chests');

  /// Open one chest (CHESTS package, Nov 26, 2026):
  /// `POST /api/chests/:id/open` — ONE idempotent call: the server
  /// rolls the 3 tap outcomes, grants the gems in the same
  /// transaction, and returns the recorded script
  /// `{tapOutcomes, finalTier, gemsGranted, newBalance}` (finalTier
  /// lowercase). A replay (retry, double-tap) returns the SAME
  /// recorded outcome and grants nothing twice; an unknown or
  /// other-user chest answers 404 `chest_not_found`, which surfaces
  /// here as null. Raw body out; null on failure.
  Future<Map<String, dynamic>?> openChestRaw(String chestId) =>
      _postJsonMap('/api/chests/${Uri.encodeComponent(chestId)}/open', const {});

  /// XP and levels (CHEST SET package, Dec 22, 2026):
  /// `GET /api/xp` → `{level, xpTotal, xpIntoLevel, xpForNextLevel,
  /// bonusLevels}`. Raw body out; null on failure.
  Future<Map<String, dynamic>?> fetchXpRaw() => _getJson('/api/xp');

  /// Award XP for one key: `POST /api/xp/award {key}`. The amount
  /// is derived server-side from the key — a client-supplied amount
  /// is ignored — and a replay of the same key never awards twice.
  /// 409 `award_not_ready` means the server has not seen the
  /// evidence yet and the key must be RETRIED later, not dropped;
  /// it surfaces here through the status code.
  Future<({int? statusCode, Map<String, dynamic>? body})> awardXpRaw(
    String key,
  ) => _postAuthedWithStatus('/api/xp/award', {'key': key});

  /// Gem Store purchase (Nov 27, 2026; Otto's fixed contract):
  /// `POST /api/store/purchase {itemId, idempotencyKey}` → 200
  /// `{balance, cosmetics}`; 409 `{error: 'insufficient_gems',
  /// balance, cosmetics}`. The idempotency key is minted once per
  /// user purchase attempt (see CosmeticsService): a retry with
  /// the same key replays the recorded outcome, never a second
  /// debit. Status-carrying shape like the gems spend — the
  /// service owns outcome mapping; raw body out.
  Future<({int? statusCode, Map<String, dynamic>? body})> purchaseStoreItem({
    required String itemId,
    required String idempotencyKey,
  }) => _postAuthedWithStatus('/api/store/purchase', {
    'itemId': itemId,
    'idempotencyKey': idempotencyKey,
  });

  /// Gem Store equip (Nov 27, 2026): `POST /api/store/equip
  /// {slot, itemId}` → 200 `{cosmetics}`. [itemId] is null only
  /// for the shades slot (the None / unequip path). Status-
  /// carrying shape; the service owns outcome mapping.
  Future<({int? statusCode, Map<String, dynamic>? body})> equipStoreItem({
    required String slot,
    required String? itemId,
  }) => _postAuthedWithStatus('/api/store/equip', {
    'slot': slot,
    'itemId': itemId,
  });

  /// Push one settled streak record to the profile (VC 100115):
  /// counters + day-level blob in a single partial profile push —
  /// the server's COALESCE upsert means no other field is touched.
  ///
  /// [purchasedFreezes] is sent ONLY when the settle being pushed
  /// consumed a purchased freeze (streak upgrade A2): the body
  /// then carries `purchased_freezes` with the decreased count,
  /// which the server applies only when the pushed blob justifies
  /// the decrease. It is never sent otherwise — an increase on
  /// this route is ignored by the server by design.
  Future<bool> pushStreakRecord(int current, int best, String stateJson,
      {int? purchasedFreezes}) {
    return postSyncProfile({
      'currentStreak': current,
      'bestStreak': best,
      'streakState': stateJson,
      'purchased_freezes': ?purchasedFreezes,
    });
  }

  /// Verify one streak-freeze purchase with the server (streak
  /// upgrade D9/A9; contract in BRIEF-SERVER.md):
  /// `POST /api/streak/purchase/verify` `{productId, purchaseToken,
  /// orderId}` → 200 `{purchasedFreezes}` (plus `alreadyGranted:
  /// true` on a replayed token — idempotent, never a double grant),
  /// 409 `{error: 'purchased_already_held'}` when a purchased freeze
  /// is already held, other 4xx with a stable error code on any
  /// verification failure (no grant). Returns the HTTP status and
  /// decoded body (null body on transport failure). The purchase
  /// token travels only in the request body over HTTPS — never
  /// logged.
  Future<({int? statusCode, Map<String, dynamic>? body})>
      verifyStreakFreezePurchase({
    required String productId,
    required String purchaseToken,
    required String orderId,
  }) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/streak/purchase/verify'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'productId': productId,
            'purchaseToken': purchaseToken,
            'orderId': orderId,
          }),
        ));
    if (response == null) return (statusCode: null, body: null);
    try {
      final decoded = jsonDecode(response.body);
      return (
        statusCode: response.statusCode,
        body: decoded is Map<String, dynamic> ? decoded : null,
      );
    } catch (_) {
      return (statusCode: response.statusCode, body: null);
    }
  }

  /// Log-entry timestamps (epoch ms) from `/api/sync/pull` `entries`.
  Future<List<int>> fetchLogEntries() async {
    // Shared TTL pull cache; see fetchStreak. Both the Today count and
    // the Weekly chart use the same timestamp inclusion rules.
    final body = await fetchSyncPull();
    final entries = body?['entries'];
    return entries is List
        ? OfflineSyncSnapshot.logTimestamps(entries)
        : const [];
  }

  /// Habits from `GET /api/habits` → `{"habits": [...]}`.
  /// Empty list on any failure — see [fetchHabitsOrNull] for the
  /// failure-distinguishing variant.
  Future<List<HabitDto>> fetchHabits() async =>
      await fetchHabitsOrNull() ?? const [];

  /// Round 48 (Vera R47 ledger) — nullable variant of [fetchHabits]:
  /// returns null when the fetch itself failed (no token, transport
  /// error, non-200, malformed body, or a body whose `habits` is
  /// not a list), and the parsed list — possibly empty — only when
  /// the server actually answered. Callers that already hold a list
  /// (the Habits screen's post-write refresh) use this to tell
  /// "the server has no habits" apart from "the refresh failed",
  /// so a failed refresh preserves the on-screen list instead of
  /// blanking it to the empty state until the next load.
  /// Oct 26, 2026 — `GET /api/habits` gets the same treatment as the
  /// sync pull: a STATIC session-keyed TTL cache + single-flight. It
  /// previously had neither, so every Habits-screen entry, Today
  /// Summary build, and repository read paid its own round-trip.
  /// Failures (null) are never cached — a failed read must not blank
  /// habits for the TTL window. Every successful habit write
  /// ([logHabit], [createHabit], [deleteHabit]) invalidates.
  static final Map<_BackendSessionKey, _HabitSnapshot> _habitsCacheBySession =
      {};
  static final Map<_BackendSessionKey, Future<List<HabitDto>?>>
      _habitsInFlight = {};

  static final Map<_BackendSessionKey, Future<List<HabitDto>>>
      _habitsReconciling = {};
  static int _habitsMutationEpoch = 0;

  /// Expires the shared read and detaches any earlier GET. Keep the last
  /// snapshot for reconciliation when the next server list arrives.
  void invalidateHabits() {
    _habitsInFlight.clear();
    _habitsMutationEpoch++;
  }

  /// Last reconciled list, including accepted check-ins, for the mounted
  /// Habits tab to apply without issuing another GET after its write.
  Future<List<HabitDto>?> lastKnownHabits() async =>
      _habitsCacheBySession[await _sessionKey()]?.habits;

  /// Display-only, encrypted last-known roster. Never seed reconciliation
  /// or a server write from this snapshot.
  Future<List<HabitDto>?> readHabitsDisplaySnapshot() async {
    if (!OfflineSyncSnapshot.instance.isEnabled) return null;
    try {
      return await _sessionStore.withCredentials((generation) async {
        if (generation == null || !_matchesExpectedGeneration(generation)) {
          return null;
        }
        final owner = (await readEmail())?.trim().toLowerCase();
        final token = await readToken();
        if (owner == null || owner.isEmpty || token == null ||
            token.trim().isEmpty) {
          return null;
        }
        final key = (baseUrl: _baseUrl, generation: generation, token: token);
        final habits = _habitsCacheBySession[key]?.habits ??
            await OfflineSyncSnapshot.instance.habits(owner: owner);
        if (habits == null) return null;
        return HabitLogOutbox.instance.overlay(habits, owner: owner);
      });
    } catch (_) {
      return null;
    }
  }

  /// Apply the pending local completion overlay to an answered roster.
  Future<List<HabitDto>> overlayHabitDisplay(List<HabitDto> habits) async {
    if (!HabitLogOutbox.instance.isEnabled) return habits;
    try {
      return await _sessionStore.withCredentials((generation) async {
        if (generation == null || !_matchesExpectedGeneration(generation)) {
          return habits;
        }
        final owner = await readEmail();
        if ((await readToken())?.trim().isNotEmpty != true) return habits;
        return HabitLogOutbox.instance.overlay(habits, owner: owner);
      });
    } catch (_) {
      return habits;
    }
  }

  /// Only stage a check-in to an existing, saved habit for the exact
  /// authenticated owner. A failed transport does not mean a refusal.
  Future<bool> stageHabitDisplayCheckIn(PendingHabitLog log,
      ({String owner, int generation}) session) async {
    if (!HabitLogOutbox.instance.isEnabled ||
        !OfflineSyncSnapshot.instance.isEnabled) {
      return false;
    }
    try {
      return await _sessionStore.withCredentials((generation) async {
        if (generation != session.generation ||
            (await readEmail())?.trim().toLowerCase() != session.owner ||
            (await readToken())?.trim().isNotEmpty != true) {
          return false;
        }
        final saved = await OfflineSyncSnapshot.instance.habits(
            owner: session.owner);
        if (saved == null || !saved.any((habit) => habit.id == log.habitId)) {
          return false;
        }
        return HabitLogOutbox.instance.stage(log, owner: session.owner);
      });
    } catch (_) {
      return false;
    }
  }

  Future<void> _saveHabitDisplaySnapshot(List<HabitDto> habits,
      int generation, int epoch) async {
    if (!persistOfflineSnapshot || !OfflineSyncSnapshot.instance.isEnabled) {
      return;
    }
    try {
      await _sessionStore.withCredentials((current) async {
        if (current != generation || epoch != _habitsMutationEpoch) return;
        final owner = (await readEmail())?.trim().toLowerCase();
        if (owner == null || owner.isEmpty ||
            (await readToken())?.trim().isNotEmpty != true) {
          return;
        }
        await OfflineSyncSnapshot.instance.saveHabits([
          for (final h in habits)
            {'id': h.id, 'title': h.title, 'logs': h.logs,
              'target_time': h.targetTime, 'color': h.color,
              'created_at': h.createdAt?.toIso8601String()},
        ], owner: owner);
      });
    } catch (_) {}
  }

  Future<void> _changeSavedHabitRoster(
      int generation, int epoch,
      List<HabitDto> Function(List<HabitDto>) change) async {
    if (!persistOfflineSnapshot || !OfflineSyncSnapshot.instance.isEnabled) {
      return;
    }
    try {
      await _sessionStore.withCredentials((current) async {
        if (current != generation || epoch != _habitsMutationEpoch) return;
        final owner = (await readEmail())?.trim().toLowerCase();
        if (owner == null || owner.isEmpty ||
            (await readToken())?.trim().isNotEmpty != true) {
          return;
        }
        final saved = await OfflineSyncSnapshot.instance.habits(owner: owner);
        if (saved == null || epoch != _habitsMutationEpoch) return;
        await OfflineSyncSnapshot.instance.saveHabits([
          for (final h in change(saved))
            {'id': h.id, 'title': h.title, 'logs': h.logs,
              'target_time': h.targetTime, 'color': h.color,
              'created_at': h.createdAt?.toIso8601String()},
        ], owner: owner);
      });
    } catch (_) {}
  }

  /// Test-only: clears the shared pull/habits caches so suites that
  /// reuse one session token across cases stay isolated.
  @visibleForTesting
  static void debugResetSharedCaches() {
    _refreshBlockedUntil.clear();
    _syncPullCacheBySession.clear();
    _syncPullInFlight.clear();
    _habitsCacheBySession.clear();
    _habitsInFlight.clear();
    _habitsReconciling.clear();
    _habitsMutationEpoch++;
  }

  /// Display readers don't paint an older response that arrives after a
  /// local write. The existing nullable API still returns its requested
  /// same-session snapshot to its original caller without caching it.
  Future<List<HabitDto>?> fetchHabitsDisplayFresh() async {
    final epoch = _habitsMutationEpoch;
    final habits = await fetchHabitsOrNull();
    return epoch == _habitsMutationEpoch ? habits : null;
  }

  Future<List<HabitDto>?> fetchHabitsOrNull() async {
    final key = await _sessionKey();
    if (key == null) return _fetchHabitsUncached();
    final entry = _habitsCacheBySession[key];
    final epoch = _habitsMutationEpoch;
    if (entry != null &&
        entry.epoch == epoch &&
        DateTime.now().difference(entry.at) < syncPullTtl) {
      return entry.habits;
    }
    final inFlight = _habitsInFlight[key];
    if (inFlight != null) return inFlight;
    // A write may invalidate a GET while it is re-creating a habit.
    // Let that POST settle before starting a new pull that could re-create it.
    final reconciling = _habitsReconciling[key];
    if (reconciling != null) {
      await reconciling;
      return fetchHabitsOrNull();
    }

    late final Future<List<HabitDto>?> future;
    future = (() async {
      final pulled = await _fetchHabitsUncached(generation: key.generation);
      if (pulled == null || await _sessionKey() != key) return null;
      // Preserve the original in-flight caller's same-session snapshot,
      // but never reconcile or stamp it after a newer mutation.
      if (epoch != _habitsMutationEpoch) return pulled;
      final replacements = <String, String>{...?entry?.replacements};
      var result = pulled;
      if (entry != null) {
        final reconciliation = _reconcileHabits(
            entry.habits, pulled, replacements, key, epoch);
        _habitsReconciling[key] = reconciliation;
        try {
          result = await reconciliation;
        } finally {
          if (identical(_habitsReconciling[key], reconciliation)) {
            _habitsReconciling.remove(key);
          }
        }
      }
      if (await _sessionKey() != key) return null;
      if (epoch != _habitsMutationEpoch) return pulled;
      _habitsCacheBySession[key] = _HabitSnapshot(result, DateTime.now(),
          epoch, replacements);
      unawaited(_saveHabitDisplaySnapshot(result, key.generation, epoch));
      return result;
    })().whenComplete(() {
      if (identical(_habitsInFlight[key], future)) _habitsInFlight.remove(key);
    });
    return _habitsInFlight[key] = future;
  }

  Future<List<HabitDto>> _reconcileHabits(
    List<HabitDto> previous,
    List<HabitDto> pulled,
    Map<String, String> replacements,
    _BackendSessionKey key,
    int epoch,
  ) async {
    final token = key.token;
    final claimed = previous.map((habit) => habit.id).toSet();
    var habits = pulled;
    for (final local in previous) {
      if (epoch != _habitsMutationEpoch) break;
      if (local.title.trim().isEmpty ||
          habits.any((habit) => habit.id == local.id)) {
        continue;
      }
      final matches = habits.where((habit) =>
          !claimed.contains(habit.id) &&
          habit.title == local.title &&
          habit.targetTime == local.targetTime &&
          habit.color == local.color);
      HabitDto? replacement;
      if (matches.length == 1) {
        replacement = matches.single;
      } else {
        final sent = await _postHabit(local.title, local.targetTime, local.color,
            sessionToken: token, generation: key.generation);
        final id = _createdHabitId(sent.response);
        if (id == null) continue;
        final verified = await _fetchHabitsUncached(
            sessionToken: token, generation: key.generation);
        if (verified == null) continue;
        replacement = _verifiedHabit(verified, habits, id,
            local.title, local.targetTime, local.color);
        habits = verified;
      }
      if (replacement != null) {
        final id = replacement.id;
        claimed.add(id);
        replacements.updateAll((_, value) => value == local.id ? id : value);
        replacements[local.id] = id;
      }
    }
    final ids = habits.map((habit) => habit.id).toSet();
    replacements.removeWhere((_, target) => !ids.contains(target));
    return habits;
  }

  /// Offline-streak package: writes the answered pull's offline
  /// fields to [OfflineSyncSnapshot]. Fire-and-forget; never throws.
  void _saveOfflineSnapshot(
      Map<String, dynamic> body, int generation, int epoch) {
    if (!persistOfflineSnapshot || !OfflineSyncSnapshot.instance.isEnabled) {
      return;
    }
    unawaited(() async {
      try {
        await _sessionStore.withCredentials((current) async {
          if (current != generation || epoch != _pullMutationEpoch) return;
          final owner = await readEmail();
          if (owner == null) return;
          await OfflineSyncSnapshot.instance.savePull(body, owner: owner);
        });
      } catch (_) {}
    }());
  }

  /// Off switch for the offline snapshot writes (tests that count
  /// storage traffic). Production leaves it on.
  @visibleForTesting
  static bool persistOfflineSnapshot = true;

  Future<List<HabitDto>?> _fetchHabitsUncached(
      {String? sessionToken, int? generation}) async {
    final body = await _getJson('/api/habits',
        sessionToken: sessionToken, expectedGeneration: generation);
    if (body == null) return null;
    final habits = body['habits'];
    if (habits is! List) return null;
    final out = <HabitDto>[];
    for (final h in habits) {
      if (h is Map<String, dynamic> && _habitId(h['id']).isNotEmpty) {
        try {
          out.add(HabitDto.fromJson(h));
        } catch (_) {
          // Skip malformed habit rows — never fail the whole metric.
        }
      }
    }
    return out;
  }

  /// Manual BP logs from `profile.manualBloodPressureLogs` — a JSON string
  /// of `[{systolic, diastolic, timeEpochMs, ...}]`. Tolerates null, blank,
  /// and malformed content (→ empty); never throws.
  Future<List<BpRecord>> fetchManualBpLogs() async {
    final parsed = await _manualBpSource();
    return parsed.records;
  }

  /// Snapshot reads must distinguish a failed pull from a confirmed empty list.
  Future<List<BpRecord>?> fetchConfirmedManualBpLogs() async {
    final parsed = await _manualBpSource();
    return parsed.sourceParsed ? parsed.records : null;
  }

  /// VC 100132 (Problem 3) — Juno Round 4 Ruling 2's approved
  /// clean-empty signal for manual BP: true ONLY when the sync
  /// pull succeeded AND its profile carried a
  /// `manualBloodPressureLogs` field that parsed successfully
  /// (a JSON string decoding to a list, or a list directly).
  /// [fetchManualBpLogs] folds every other outcome — failed pull,
  /// missing profile, absent/blank field, malformed JSON — into
  /// the same empty list, so without this signal a clean empty
  /// is indistinguishable from an unreadable source and the
  /// report collector must keep calling empty a retrieval
  /// failure (Ruling 2, R2-2). Never throws.
  Future<bool> manualBpSourceParsed() async =>
      (await _manualBpSource()).sourceParsed;

  /// The one manual-BP pull parse: the records plus whether the
  /// source field was present in a successful pull and parsed.
  /// (The pull itself is the shared TTL-cached fetch, so calling
  /// both public methods costs no extra network fetch.)
  Future<({List<BpRecord> records, bool sourceParsed})>
      _manualBpSource() async {
    // Shared TTL pull cache; see fetchStreak.
    final body = await fetchSyncPull();
    final profile = body?['profile'];
    if (profile is! Map<String, dynamic>) {
      return (records: const <BpRecord>[], sourceParsed: false);
    }
    final raw = profile['manualBloodPressureLogs'];
    List<dynamic>? list;
    if (raw is String) {
      if (raw.trim().isEmpty) {
        return (records: const <BpRecord>[], sourceParsed: false);
      }
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List) list = decoded;
      } catch (_) {
        return (records: const <BpRecord>[], sourceParsed: false);
      }
    } else if (raw is List) {
      list = raw;
    }
    if (list == null) {
      return (records: const <BpRecord>[], sourceParsed: false);
    }
    final out = <BpRecord>[];
    for (final item in list) {
      if (item is Map<String, dynamic>) {
        try {
          out.add(BpRecord.fromJson(item));
        } catch (_) {
          // Skip malformed rows — never fail the whole metric.
        }
      }
    }
    return (records: out, sourceParsed: true);
  }

  void close() => _client.close();

  // ── Round 19 — Quick Log ─────────────────────────────────────────
  //
  // Native source of truth for every one of these is the sync pull
  // (`GET /api/sync/pull`, native `SyncManager.pullAllData()`):
  // - membership: the pull's `isUnlimited`/`isAdmin` fields (server
  //   `src/routes/sync.js`: isUnlimited = isAdmin || users.is_unlimited;
  //   isAdmin = ADMIN_EMAILS.contains(email) || users.is_admin). Native
  //   writes both into DataStore and gates AI features on isUnlimited.
  // - categories: the pull's `categories[]` — native inserts them into
  //   the local DB on every pull, so the server set is authoritative
  //   (includes the user's customized categories).
  // - entries: the pull's `entries[]` (his ~580), ordered timestamp DESC
  //   by the server.
  //
  // AI suggestions: `POST /api/ai/suggestions`
  // `{category, recentEntries, userContext, knowledgeBase, weatherContext}`
  // → `{result: [...]}` (native `GeminiService.getSuggestions` via
  // Retrofit `JotApi.getSuggestions`).
  //
  // Entry writes: `POST /api/sync/entries` `{entries: [...]}` — server
  // upserts on `(user_id, local_id)`; new rows use max(existing id)+1,
  // mirroring the local autoincrement ids native inserts carry.

  /// Round 19 — admin flag from the sync pull. False when unknown.
  Future<bool> fetchIsAdmin() async {
    final body = await fetchSyncPull();
    return body?['isAdmin'] == true;
  }

  /// Bandit has a dedicated membership endpoint in newer servers.
  /// Scope both the status request and the compatibility sync pull to
  /// the same authenticated generation; a rotated token is acceptable.
  Future<int?> captureMembershipSessionGeneration() async {
    try {
      return (await _readRequestSession())?.generation;
    } catch (_) {
      return null;
    }
  }

  Future<bool> isMembershipSessionCurrent(int generation) async =>
      await captureMembershipSessionGeneration() == generation;

  /// Pin a Wrapped export to the session which presented its deck. Old
  /// installs may not have a stored account ID yet; when there is one,
  /// a mismatched deck must never be uploaded under the current token.
  Future<int?> captureWrappedExportSession(String payloadOwner) async {
    try {
      return await _sessionStore.withCredentials((generation) async {
        if (generation == null || !_matchesExpectedGeneration(generation)) {
          return null;
        }
        final token = await _sessionStore.readToken();
        final owner = (await _sessionStore.readUserId() ?? '').trim();
        if (token == null || token.trim().isEmpty ||
            payloadOwner.trim().isEmpty ||
            (owner.isNotEmpty && owner != payloadOwner.trim())) {
          return null;
        }
        return generation;
      });
    } catch (_) {
      return null;
    }
  }

  Future<({bool? allowed, bool fallbackAllowed, String? message})>
      fetchBanditMembershipProbe(int generation) async {
    final response = await _sendAuthedDetailed(
      (token) => _client.get(Uri.parse('$_baseUrl/api/membership/status'),
          headers: {'Authorization': 'Bearer $token'}),
      expectedGeneration: generation,
    );
    if (!await isMembershipSessionCurrent(generation)) {
      return (allowed: null, fallbackAllowed: false,
          message: 'Your Tabs session changed. Open Bandit again.');
    }
    final status = response.response?.statusCode;
    if (status == 200) {
      try {
        final body = jsonDecode(response.response!.body);
        if (body is Map<String, dynamic>) {
          if (body['isAdmin'] == true || body['isUnlimited'] == true) {
            return (allowed: true, fallbackAllowed: false, message: null);
          }
          if (body['isUnlimited'] == false &&
              (body['isAdmin'] == null || body['isAdmin'] == false)) {
            return (allowed: false, fallbackAllowed: false, message: null);
          }
        }
      } catch (_) {}
    }
    if (status == 401 || status == 403) {
      return (allowed: null, fallbackAllowed: false,
          message: 'Tabs could not verify this session. Try again.');
    }
    return (allowed: null, fallbackAllowed: true,
        message: status == 429
            ? 'Tabs is receiving too many requests. Try again shortly.'
            : 'Tabs could not verify membership right now. Try again.');
  }

  /// Round 19 — the membership gate native uses for AI features.
  /// `fetchIsUnlimited` (round 18) already reads the pull's
  /// `isUnlimited`, which the server computes as
  /// `isAdmin || users.is_unlimited` — so admins are covered.
  Future<({bool isUnlimited, bool isAdmin})> fetchMembership() async =>
      await fetchMembershipOrNull() ??
      (isUnlimited: false, isAdmin: false);

  /// Nullable variant of [fetchMembership] (the
  /// [fetchHabitsOrNull] house idiom): returns null when the
  /// fetch itself failed (no usable sync pull), and the parsed
  /// membership only when the server actually answered. Callers
  /// that must tell "membership unknown" apart from "known
  /// non-member" — the Patterns tri-state gate (H1-05P) — use
  /// this so a failed fetch never masquerades as a non-member.
  Future<({bool isUnlimited, bool isAdmin})?> fetchMembershipOrNull() async {
    final body = await fetchSyncPull();
    if (body == null) return null;
    final isAdmin = body['isAdmin'] == true;
    final isUnlimited = body['isUnlimited'] == true || isAdmin;
    return (isUnlimited: isUnlimited, isAdmin: isAdmin);
  }

  /// Round 19 — full log-entry rows from the sync pull. Malformed rows
  /// are skipped; never throws.
  Future<List<QuickLogEntry>> fetchLogEntryDtos() async {
    // F4 (Home First-Paint package, Nov 24, 2026): the parse is
    // memoized on the pull cache entry — the ~580-row entries[]
    // walk is paid ONCE per pull body, not once per consumer
    // (PROFILE.md §4.1). Each call returns a SHALLOW COPY of the
    // memoized list, so a consumer mutating its list cannot
    // corrupt the shared parse.
    final entry = await _fetchSyncPullEntry();
    if (entry == null) return const [];
    final memo = entry.parsedEntries;
    if (memo != null) return List<QuickLogEntry>.of(memo);
    final entries = entry.body['entries'];
    if (entries is! List) return const [];
    final out = <QuickLogEntry>[];
    for (final e in entries) {
      if (e is Map<String, dynamic>) {
        try {
          out.add(QuickLogEntry.fromJson(e));
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    entry.parsedEntries = out;
    return List<QuickLogEntry>.of(out);
  }

  /// Round 19 — the account's real category set from the sync pull.
  /// Empty (never hardcoded) when unreachable — the UI shows an honest
  /// empty/error state instead of a fallback list.
  Future<List<QuickLogCategory>> fetchLogCategories() async =>
      await fetchLogCategoriesOrNull() ?? const [];

  /// H1-01 — failure-distinguishing variant of [fetchLogCategories],
  /// mirroring [fetchHabitsOrNull] and the `fetchLogEntryDtosOrNull`
  /// extension: returns null when the sync pull itself failed (null
  /// body) or carries no usable `categories` list, and the parsed
  /// list — possibly genuinely empty — only when the server actually
  /// answered. Callers that persist state derived from the pull (the
  /// correlation refresher) use this to tell "the server has no
  /// categories" apart from "the pull failed", so a failed pull can
  /// never be recomputed over as an empty account.
  Future<List<QuickLogCategory>?> fetchLogCategoriesOrNull() async {
    final body = await fetchSyncPull();
    if (body == null) return null;
    final categories = body['categories'];
    if (categories is! List) return null;
    final out = <QuickLogCategory>[];
    for (final c in categories) {
      if (c is Map<String, dynamic>) {
        try {
          out.add(QuickLogCategory.fromJson(c));
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// Round 19 — AI insights from the sync pull (with `entryId`, so the
  /// original entry can be linked — native's history tab shows it).
  Future<List<QuickLogInsight>> fetchLogInsights() async {
    final body = await fetchSyncPull();
    final insights = body?['insights'];
    if (insights is! List) return const [];
    final out = <QuickLogInsight>[];
    for (final i in insights) {
      if (i is Map<String, dynamic>) {
        try {
          out.add(QuickLogInsight.fromJson(i));
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// Round 19 — `POST /api/sync/entries` `{entries: [...]}`.
  /// Returns true on 200.
  ///
  /// Daily Summary race (Nov 20, 2026): a successful post bumps
  /// the entries-mutation epoch (see [_entriesMutationEpoch]) —
  /// every sync pull that started before this post is discarded
  /// on landing / never cached as fresh, on every instance, so
  /// no reader can allocate an entry id or derive plan state
  /// from a snapshot that predates this write.
  Future<bool> postLogEntries(List<QuickLogEntry> entries) async {
    final ok = await _postJson(
      '/api/sync/entries',
      {'entries': entries.map((e) => e.toSyncJson()).toList()},
    );
    if (ok) _entriesMutationEpoch++;
    return ok;
  }

  /// Package B — [postLogEntries] with the failure class kept (see
  /// [HabitWriteOutcome]). Used only by the Habits screen's
  /// completion-entry mirror; any 2xx is success and bumps the
  /// entries-mutation epoch exactly like [postLogEntries].
  Future<HabitWriteOutcome> postLogEntriesDetailed(
      List<QuickLogEntry> entries) async {
    final outcome = await _postJsonClassified(
      '/api/sync/entries',
      {'entries': entries.map((e) => e.toSyncJson()).toList()},
    );
    if (outcome == HabitWriteOutcome.success) _entriesMutationEpoch++;
    return outcome;
  }

  /// Round 19 — `POST /api/sync/categories` with the FULL category list.
  /// The server deletes any server-side categories missing from the
  /// payload, so callers must always send the complete set (this is how
  /// both add and delete are performed — the server has no single-row
  /// category DELETE route).
  Future<bool> postLogCategories(List<QuickLogCategory> categories) {
    return _postJson(
      '/api/sync/categories',
      {
        'categories': categories.map((c) => c.toSyncJson()).toList(),
        // GAP-18: the server's delete-missing pass runs only
        // when the client asserts the payload is its complete,
        // fully-loaded list (the S2-01 gate). Every caller of
        // this method sends exactly that (see the doc above),
        // so assert it — without the assertion a category
        // deletion never reaches the server and the row
        // resurrects on the next pull.
        'complete': true,
      },
    );
  }

  /// Round 19 — `DELETE /api/sync/entries/{localId}`.
  ///
  /// A successful delete mutates the pull's entries view exactly
  /// as a post does, so it bumps the same entries-mutation epoch:
  /// a pull that started before the delete must never resurrect
  /// the deleted row as fresh state.
  Future<bool> deleteLogEntry(String id) async {
    final ok = await _delete('/api/sync/entries/$id');
    if (ok) {
      _entriesMutationEpoch++;
      // Water intake (Dec 5, 2026): a confirmed delete removes the
      // entry's derived drink (see LogEntryOutbox.deletionListeners).
      LogEntryOutbox.reportDeleted(id);
    }
    return ok;
  }

  /// Package B — [deleteLogEntry] with the failure class kept (see
  /// [HabitWriteOutcome]). Used only by the Habits screen's
  /// un-check mirror; any 2xx is success, with the same side
  /// effects as [deleteLogEntry].
  Future<HabitWriteOutcome> deleteLogEntryDetailed(String id) async {
    final sent = await _sendAuthedDetailed((token) => _client.delete(
          Uri.parse('$_baseUrl/api/sync/entries/$id'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    // A 404 means the entry is already gone: the delete's goal holds.
    final outcome = sent.response?.statusCode == 404
        ? HabitWriteOutcome.success
        : _classifyHabitWrite(sent.response);
    if (outcome == HabitWriteOutcome.success) {
      _entriesMutationEpoch++;
      LogEntryOutbox.reportDeleted(id);
    }
    return outcome;
  }

  /// Water intake (Dec 5, 2026) — push changed Tabs-day totals via
  /// `POST /api/water/daily-totals` with `{"days": [...]}` →
  /// `{ok, upserted}` (SPEC server contract). Row shape is
  /// `WaterDayTotal.toServerRow`. True only when the body proves the
  /// batch landed: `ok` true and, when present, `upserted` accounting
  /// for every row (the verified-count pattern from
  /// [postDailyScores]). False keeps the days dirty for a retry.
  Future<bool> postWaterDailyTotals(List<Map<String, dynamic>> days) async {
    if (days.isEmpty) return true;
    final res = await _postJsonMap('/api/water/daily-totals', {'days': days});
    if (res == null || res['ok'] != true) return false;
    final upserted = _asInt(res['upserted']);
    if (upserted != null) return upserted == days.length;
    return true;
  }

  /// Round 19 — AI chip suggestions via the real backend endpoint.
  /// `category` and each recent entry are sent as the native DTO shapes;
  /// `knowledgeBase` is always `""` (native omits it from chip
  /// suggestions to stay under the TPM limit). Returns the chip list,
  /// or null on any failure (caller shows the honest error state).
  Future<List<String>?> postSuggestions({
    required QuickLogCategory category,
    required List<QuickLogEntry> recentEntries,
    required String userContext,
    String? weatherContext,
  }) async {
    final res = await postAi('/api/ai/suggestions', {
      'category': category.toSyncJson(),
      'recentEntries': recentEntries.map((e) => e.toSyncJson()).toList(),
      'userContext': userContext,
      'knowledgeBase': '',
      'weatherContext': weatherContext,
    });
    final result = res?['result'];
    if (result is! List) return null;
    return result.map((c) => '$c').toList();
  }

  /// Round 32 — AI category generation for onboarding's setup step,
  /// mirroring native `GeminiService.generateCategories`
  /// (GeminiService.kt:65-95) → `POST /api/ai/generate-categories`
  /// with `{"userContext": ...}` (JotApi.kt:616-617,
  /// `GenerateCategoriesRequest`), returning the `result` name list.
  /// Null on any failure — the caller falls back to native's default
  /// category names, exactly as native does.
  Future<List<String>?> generateCategories(String userContext) async {
    final res = await postAi('/api/ai/generate-categories', {
      'userContext': userContext,
    });
    final result = res?['result'];
    if (result is! List) return null;
    return result.map((c) => '$c').toList();
  }

  // ── Round 29 — Settings ──────────────────────────────────────────
  //
  // Native evidence (data/remote/JotApi.kt):
  // - `POST api/sync/profile` (:665-666) with `SyncProfileRequest`
  //   (:219-261, every field nullable). Native `SyncManager.
  //   pushProfileData` sends the profile fields the Settings setters
  //   mutate (userContext, age/heightCm/weightKg/gender,
  //   autoAiSuggestions, shareDataWithFriends, hrSpikeAlertsEnabled,
  //   spikeThreshold, hrDeltaEnabled, spikeDeltaThreshold,
  //   habitReminderEnabled, projectReminderEnabled,
  //   eventReminderEnabled, eventCounters, counterHistory,
  //   professionalUpdates, knowledgeBase, medications, conditions).
  //   Only the changed keys are sent here; omitted keys stay untouched
  //   server-side (native sync comments rely on the same COALESCE
  //   behaviour for null fields).
  // - `POST api/auth/update-nickname` (:577-578) `{nickname}` →
  //   `{success, nickname, tag, error}` (:478-488).
  // - `POST api/auth/logout` (:586-587) `{refreshToken}` (:178).
  // - `DELETE api/auth/delete-account` (:580-581) → GenericResponse.

  /// Round 29 — partial profile push via `POST /api/sync/profile`.
  ///
  /// Counter-mutation durability (Oct 2026): a successful push bumps
  /// the app-wide profile-mutation epoch (see [_profileMutationEpoch])
  /// — any sync pull that started before this push is discarded on
  /// landing and re-issued once, and every TTL-cached pull body from
  /// before this push becomes unservable on every instance.
  Future<bool> postSyncProfile(Map<String, dynamic> fields) async =>
      (await _postProfileMutation(fields))?.statusCode == 200;

  /// Freeze exactly the request body, and only update display snapshots
  /// from the generation and owner whose server accepted that mutation.
  Future<http.Response?> _postProfileMutation(
      Map<String, dynamic> fields) async {
    final String encoded;
    try {
      encoded = jsonEncode(fields);
    } catch (_) {
      return null;
    }
    ({String owner, int generation})? session;
    if (persistOfflineSnapshot && OfflineSyncSnapshot.instance.isEnabled &&
        fields.keys.any((k) => OfflineSyncSnapshot.profileKeys.contains(k) ||
            k == 'userLists')) {
      try {
        session = await captureCoachActionSession();
      } catch (_) {}
    }
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/sync/profile'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: encoded,
        ), expectedGeneration: session?.generation);
    if (response?.statusCode == 200) {
      final mutation = ++_profileMutationEpoch;
      final captured = session;
      if (captured != null) {
        bool accepted = true;
        try {
          final body = jsonDecode(response!.body);
          if (body is Map && body['success'] == false) accepted = false;
        } catch (_) {}
        if (accepted) {
          unawaited(_applyConfirmedProfileSnapshot(
              jsonDecode(encoded) as Map<String, dynamic>, captured, mutation));
        }
      }
    }
    return response;
  }

  Future<void> _applyConfirmedProfileSnapshot(
      Map<String, dynamic> fields,
      ({String owner, int generation}) session, int mutation) async {
    try {
      await _sessionStore.withCredentials((current) async {
        if (current != session.generation ||
            mutation != _profileMutationEpoch ||
            (await readEmail())?.trim().toLowerCase() != session.owner ||
            (await readToken())?.trim().isNotEmpty != true) {
          return;
        }
        await OfflineSyncSnapshot.instance.applyConfirmedProfileFields(
            fields, owner: session.owner);
      });
    } catch (_) {}
  }

  /// GAP-9 (Juno §2) — error-carrying variant of [postSyncProfile]:
  /// on a non-200 the server's `error` string is returned so the
  /// caller can surface it VERBATIM (a length rejection must never
  /// be replaced with a generic "sync failed", and the local field
  /// keeps the user's text — only the push is refused). Success
  /// semantics are identical to [postSyncProfile] (HTTP 200, epoch
  /// bump).
  Future<({bool ok, String? serverError})> postSyncProfileDetailed(
      Map<String, dynamic> fields) async {
    final response = await _postProfileMutation(fields);
    if (response?.statusCode == 200) {
      return (ok: true, serverError: null);
    }
    String? serverError;
    if (response != null) {
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map && decoded['error'] != null) {
          serverError = '${decoded['error']}';
        }
      } catch (_) {
        // Not a JSON error body — the caller falls back to its
        // generic failure surface.
      }
    }
    return (ok: false, serverError: serverError);
  }

  /// Phase 1, item 2a — append-only medication change events via
  /// `POST /api/sync/medication-events` with `{"events": [...]}`
  /// (spec §2.6). Insert-only server-side (ON CONFLICT DO
  /// NOTHING on the client-supplied event id — replays are
  /// harmless). Callers emit after a successful profile push
  /// through the durable H1-07 outbox, which keeps the events
  /// queued whenever this returns false (see
  /// `medication_change_events.dart` /
  /// `medication_change_event_outbox.dart`).
  ///
  /// D-T04 — delivery is NOT keyed on the HTTP status alone: a
  /// 200 whose body explicitly reports `success: false` is a
  /// server refusal, not a delivery, and returns false so the
  /// outbox keeps the events queued (the old `_postJson` path
  /// dropped them as delivered). The check lives HERE, at the
  /// backend seam, because the outbox only ever sees this
  /// method's bool (its poster typedef carries no body) — and it
  /// matches how the sibling contracts already read the
  /// `success` field ([postDailyScores] requires it true;
  /// [fetchMedicationChangeEvents] rejects `success != true`).
  /// A 200 body with NO `success` field keeps the long-standing
  /// true-on-200 semantics (pinned by the contract test in
  /// medication_change_capture_test.dart); non-200 / transport
  /// failure is false as before.
  Future<bool> postMedicationChangeEvents(
      List<MedicationChangeEvent> events) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/sync/medication-events'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'events': events.map((e) => e.toJson()).toList(),
          }),
        ));
    if (response == null || response.statusCode != 200) return false;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic> &&
          decoded.containsKey('success')) {
        return decoded['success'] == true;
      }
    } catch (_) {
      // No readable body: fall through to true-on-200.
    }
    return true;
  }

  /// Phase 1, items 2b + 3 — THE read path for the append-only
  /// medication change events: `GET /api/sync/medication-events`
  /// → `{success: true, events: [...]}` OLDEST FIRST, each event
  /// in the client contract shape (see [MedicationChangeEvent]),
  /// ONLY the caller's events. Unified at the VC 100109 combine
  /// (both branches had grown a copy): NULL on any failure
  /// (transport, non-200, `success != true`, or a body without a
  /// usable `events` list) so a caller can tell a failed fetch
  /// from a genuinely empty history — item 3's Z5 degrades to its
  /// declared form on null instead of mistaking a failure for
  /// "no changes captured" (spec §4.5: failures land in
  /// degradation, never in falsified content), and item 2b's
  /// timeline screen now maps null to its load-failure state
  /// (the H1-06 fix, reversing the VC 100109 combine's
  /// `?? const []` mapping — a failed fetch must not render as
  /// a genuinely empty history). Malformed event rows are
  /// skipped; never throws.
  Future<List<MedicationChangeEvent>?> fetchMedicationChangeEvents() async {
    final body = await _getJson('/api/sync/medication-events');
    if (body == null || body['success'] != true) return null;
    final raw = body['events'];
    if (raw is! List) return null;
    final out = <MedicationChangeEvent>[];
    for (final e in raw) {
      if (e is Map<String, dynamic>) {
        try {
          out.add(MedicationChangeEvent.fromJson(e));
        } catch (_) {
          // Skip malformed rows — never fail the whole list.
        }
      }
    }
    return out;
  }

  /// Daily Score sync (Oct 28, 2026) — push a batch of Daily
  /// Score records via `POST /api/sync/daily-scores` with
  /// `{"scores": [...]}` → `{success, inserted, replaced,
  /// ignored}`. Server write rules: `auto` inserts only when no
  /// row exists; `manual_refresh` replaces an `auto` row or an
  /// older `manual_refresh` row (see `daily_score_sync.dart`).
  ///
  /// True only when the server's body proves the batch landed:
  /// `success` must be true, and when the body carries the full
  /// count triple, inserted + replaced + ignored must account
  /// for EVERY record sent (the Round 57 verified-count pattern —
  /// a 200 that silently skipped rows must not clear the local
  /// pending queue). Callers (the sync queue's flush) treat false
  /// as "keep queued and retry on the next trigger".
  Future<bool> postDailyScores(List<DailyScoreSyncRecord> scores) async {
    final res = await _postJsonMap('/api/sync/daily-scores', {
      'scores': scores.map((s) => s.toJson()).toList(),
    });
    if (res == null || res['success'] != true) return false;
    final inserted = _asInt(res['inserted']);
    final replaced = _asInt(res['replaced']);
    final ignored = _asInt(res['ignored']);
    if (inserted != null && replaced != null && ignored != null) {
      return inserted + replaced + ignored == scores.length;
    }
    return true;
  }

  /// Device diagnostics (Dec 19, 2026): `POST /api/device-diagnostics`
  /// with `{snapshot}` (codes, counts and times only; see
  /// DeviceDiagnosticsUpload). True on 201. Never throws.
  Future<bool> postDeviceDiagnostics(Map<String, dynamic> snapshot) async {
    try {
      final response = await _sendAuthed((token) => _client.post(
            Uri.parse('$_baseUrl/api/device-diagnostics'),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'snapshot': snapshot}),
          ));
      return response?.statusCode == 201;
    } catch (_) {
      return false;
    }
  }

  /// Daily biometrics sync (MCP spike-data package, Nov 23, 2026)
  /// — push a batch of daily biometrics rows via
  /// `POST /api/sync/daily-biometrics` with `{"days": [...]}` →
  /// `{synced: n}`. The server merge-upserts (COALESCE per field:
  /// a sent non-null fills/overwrites, a null/absent field never
  /// erases), so re-sending the store's series is idempotent and
  /// never shrinks server data. Row shape is
  /// [DailyBiometrics.toJson] (the store blob and the sync payload
  /// share one shape), spike-summary fields included.
  ///
  /// True only when the server's body proves the batch landed:
  /// when the body carries `synced`, it must account for EVERY
  /// row sent (the verified-count pattern from [postDailyScores]
  /// — a 200 that silently skipped rows must not read as synced).
  Future<bool> postDailyBiometrics(List<DailyBiometrics> days) =>
      postDailyBiometricsRows([for (final d in days) d.toJson()]);

  /// S2 (Spikes input send, Dec 12, 2026) — the same POST over
  /// pre-built per-day wire rows: [DailyBiometrics.toJson] plus
  /// the optional `spikeHighMs` field where the caller holds a
  /// clean input (`spike_input.dart`; the key is omitted, never
  /// `[]`, on days without one). Same verified-count rule.
  Future<bool> postDailyBiometricsRows(
          List<Map<String, dynamic>> rows) async =>
      (await postDailyBiometricsRowsWithOutcome(rows)).ok;

  /// Watch freeze diagnosis (Dec 19, 2026): the same POST as
  /// [postDailyBiometricsRows], but it also says WHY a send did
  /// not land, so the Heart read diagnostics card can show it.
  /// The watch summary reads only the server's copy of today's
  /// row, so a send the server keeps refusing freezes the watch
  /// at its last stamp — twice now (Dec 17, Dec 18) with no way
  /// to see the cause from the phone.
  ///
  /// [code]: `sent`, `http_<status>`, `timeout`, `no_response`,
  /// `no_session`, `bad_body` or `count_mismatch`. [reason]: for a
  /// refused batch, the field and date the server named
  /// (`hrvRmssdMs 2026-12-18`), never a health value; null
  /// otherwise.
  Future<({bool ok, String code, String? reason})>
      postDailyBiometricsRowsWithOutcome(
          List<Map<String, dynamic>> rows) async {
    if (rows.isEmpty) return (ok: true, code: 'sent', reason: null);
    final sent = await _sendAuthedDetailed((token) => _client.post(
          Uri.parse('$_baseUrl/api/sync/daily-biometrics'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'days': rows}),
        ));
    final response = sent.response;
    if (response == null) {
      final code = switch (sent.failure) {
        AiTransportFailure.timeout => 'timeout',
        AiTransportFailure.noSession => 'no_session',
        _ => 'no_response',
      };
      return (ok: false, code: code, reason: null);
    }
    Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      decoded = null;
    }
    if (response.statusCode != 200) {
      final error = decoded is Map ? decoded['error'] : null;
      return (
        ok: false,
        code: 'http_${response.statusCode}',
        reason: error is String ? biometricsRefusalReason(error) : null,
      );
    }
    if (decoded is! Map) return (ok: false, code: 'bad_body', reason: null);
    final synced = _asInt(decoded['synced']);
    if (synced != null && synced != rows.length) {
      return (ok: false, code: 'count_mismatch', reason: null);
    }
    return (ok: true, code: 'sent', reason: null);
  }

  /// The field and date out of a daily-biometrics refusal
  /// (`"hrvRmssdMs for 2026-12-18 is out of range (max 500)"` →
  /// `hrvRmssdMs 2026-12-18`). The server's messages carry limits,
  /// never the refused value, but only the field and date are
  /// kept. An unrecognised message maps to `other`.
  @visibleForTesting
  static String biometricsRefusalReason(String error) {
    final named = RegExp(r'^(\w+) for (\d{4}-\d{2}-\d{2})\b')
        .firstMatch(error);
    if (named != null) return '${named.group(1)} ${named.group(2)}';
    if (error.startsWith('each day needs a valid date')) return 'date';
    if (error.startsWith('days batch too large')) return 'batch_size';
    if (error.startsWith('days must be an array')) return 'days';
    return 'other';
  }

  /// Daily biometrics sync (MCP spike-data package, Nov 23, 2026)
  /// — the caller's server rows via `GET /api/sync/daily-biometrics`
  /// → `{days: [...]}`, date-ascending, same field names as the
  /// POST body. Malformed rows are skipped; an empty list on any
  /// failure (the caller's honest outcome: nothing to merge).
  Future<List<DailyBiometrics>> fetchDailyBiometrics() async {
    final body = await _getJson('/api/sync/daily-biometrics');
    final days = body?['days'];
    if (days is! List) return const [];
    final out = <DailyBiometrics>[];
    for (final raw in days) {
      final row = DailyBiometrics.fromJson(raw);
      if (row != null && row.hasAnyValue) out.add(row);
    }
    return out;
  }

  /// Daily Score sync (Oct 28, 2026) — the caller's server scores
  /// via `GET /api/sync/daily-scores` → `{success, scores: [...]}`,
  /// date-ascending. Malformed rows are skipped; an empty list on
  /// any failure (the caller's honest outcome: nothing to merge).
  Future<List<DailyScoreSyncRecord>> fetchDailyScores() async {
    final body = await _getJson('/api/sync/daily-scores');
    final scores = body?['scores'];
    if (scores is! List) return const [];
    final out = <DailyScoreSyncRecord>[];
    for (final raw in scores) {
      final record = DailyScoreSyncRecord.fromJson(raw);
      if (record != null) out.add(record);
    }
    return out;
  }

  /// Round 29 — nickname update. Returns the decoded body on HTTP 200
  /// (callers check `success`), null on any failure.
  Future<Map<String, dynamic>?> updateNickname(String nickname) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/update-nickname'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'nickname': nickname}),
        ));
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// VC 100134 Package C — submit the emailed 6-digit code:
  /// `POST /api/auth/verify-email` with `{code: <string>}`. The
  /// code travels ONLY in the request body (Vera R32), as a JSON
  /// string, so leading zeros survive end to end (Vera R2/R38:
  /// "001234" is sent as the string "001234", never a number).
  /// Authenticated via [_sendAuthed]: a user can sit on the code
  /// screen past the access token's life, so the 401→refresh
  /// wrapper is load-bearing here. Per the server contract a
  /// wrong/expired/burned code is a 400 — never a 401 — so a 401
  /// seen here is the stale-token case the wrapper already handled.
  /// The server's error string is deliberately NOT surfaced:
  /// every definitive non-200 below 500 maps to the single
  /// [VerifyEmailRejected] outcome (no oracle).
  Future<VerifyEmailOutcome> verifyEmailCode(String code) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/verify-email'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'code': code}),
        ));
    if (response == null) return const VerifyEmailUnreachable();
    if (response.statusCode == 200) return const VerifyEmailSuccess();
    if (response.statusCode >= 500) return const VerifyEmailUnreachable();
    return const VerifyEmailRejected();
  }

  /// VC 100134 Package C — request a fresh code:
  /// `POST /api/auth/resend-verification` (authenticated, no body
  /// fields — the server reads the destination from the account
  /// row, Vera R17). 200 → sent (an already-verified account is a
  /// silent 200 no-op server-side, same shape). 429 → cooldown,
  /// adopting the server's `retryAfterSeconds` when present
  /// (defaulting to the 60s cooldown).
  Future<ResendVerificationOutcome> resendVerificationCode() async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/resend-verification'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(const <String, dynamic>{}),
        ));
    if (response == null) return const ResendVerificationUnreachable();
    if (response.statusCode == 200) return const ResendVerificationSent();
    if (response.statusCode == 429) {
      var seconds = 60;
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) {
          final raw = decoded['retryAfterSeconds'];
          final parsed = raw is num
              ? raw.toInt()
              : raw is String
                  ? int.tryParse(raw)
                  : null;
          if (parsed != null && parsed > 0) seconds = parsed;
        }
      } catch (_) {
        // Unparseable 429 body — the 60s default governs.
      }
      return ResendVerificationCooldown(seconds);
    }
    if (response.statusCode >= 500) {
      return const ResendVerificationUnreachable();
    }
    return const ResendVerificationFailed();
  }

  /// Round 29 — server logout (revokes the refresh token), mirroring
  /// native `SettingsViewModel.logout` step 1. Best-effort: native
  /// proceeds with local cleanup even when this call fails, so callers
  /// treat the result as informational.
  Future<bool> logoutAccount() async {
    String? refresh;
    try {
      // Bounded (logout-sync fix): a wedged secure-storage channel
      // must degrade this best-effort revoke to "not revoked",
      // never park sign-out — see [logoutStorageTimeout].
      refresh = await _sessionStore
          .readRefreshToken()
          .timeout(logoutStorageTimeout);
    } catch (_) {
      refresh = null;
    }
    if (refresh == null || refresh.isEmpty) return false;
    // Round 31 — logout is a PUBLIC auth endpoint in the native
    // interceptor: it must NOT go through the 401→refresh path.
    // Bounded as a whole (logout-sync fix): the no-refresh leg's
    // own token read is unbounded and its POST allows 20 s; the
    // wrap caps both at [logoutRequestTimeout]. A timeout is a
    // failed revoke — the caller proceeds with the local wipe
    // exactly as for any other revoke failure.
    try {
      return await _postJson('/api/auth/logout', {'refreshToken': refresh},
              allowRefresh: false)
          .timeout(logoutRequestTimeout);
    } catch (_) {
      return false;
    }
  }

  /// Round 29 — permanent account deletion, mirroring native
  /// `LogRepository.deleteAccountData()` step 1. True only on HTTP 200;
  /// callers must NOT clear the local session on failure (native keeps
  /// the account and surfaces the error).
  Future<bool> deleteAccount() => _delete('/api/auth/delete-account');

  // ── Takeover Phase 2 — Play Billing endpoints ────────────────────
  //
  // Server side is COMPLETE and authoritative (P0-billing §3); these
  // are thin client wrappers over the two existing routes — no
  // server change exists or is needed:
  // - `POST /api/billing/verify` `{productId, purchaseToken,
  //   quantity}` → `{success, isUnlimited}` or an error body. A
  //   purchase token verifies EXACTLY ONCE server-side (double-credit
  //   guard), so callers get the raw status + body, not a bool: the
  //   "already been processed" error is a distinct, meaningful state
  //   for the billing module (see billing_service.dart).
  // - `POST /api/billing/sync-subscriptions` `{activeTokens}` →
  //   `{success, isUnlimited}` — the restore/revoke reconciliation.
  //   An empty token list REVOKES server-side, so this must only be
  //   called with the store's real owned-purchase tokens.

  /// Verify one Play purchase with the server. Returns the HTTP
  /// status and decoded body (null body on transport failure or an
  /// undecodable response). The purchase token travels only in the
  /// request body over HTTPS — never logged.
  Future<({int? statusCode, Map<String, dynamic>? body})>
      verifyBillingPurchase({
    required String productId,
    required String purchaseToken,
    int quantity = 1,
  }) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/billing/verify'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({
            'productId': productId,
            'purchaseToken': purchaseToken,
            'quantity': quantity,
          }),
        ));
    if (response == null) return (statusCode: null, body: null);
    try {
      final decoded = jsonDecode(response.body);
      return (
        statusCode: response.statusCode,
        body: decoded is Map<String, dynamic> ? decoded : null,
      );
    } catch (_) {
      return (statusCode: response.statusCode, body: null);
    }
  }

  /// Reconcile subscription state with the server from the store's
  /// currently owned purchase tokens. Returns the server's
  /// `isUnlimited`, or null when the call failed (unknown — NOT the
  /// same as "not premium").
  Future<bool?> syncBillingSubscriptions(List<String> activeTokens) async {
    final body = await _postJsonMap('/api/billing/sync-subscriptions', {
      'activeTokens': activeTokens,
    });
    if (body == null || body['success'] != true) return null;
    return body['isUnlimited'] == true;
  }

  /// Round 30 — link a Google account, mirroring native
  /// `SettingsViewModel.connectGoogleAccount` (SettingsViewModel.kt:
  /// 218-241) → `POST api/auth/link-google` (JotApi.kt:589-590) with
  /// `LinkGoogleRequest{idToken}` (JotApi.kt:133). Returns the decoded
  /// `GenericResponse` body ({success, message, error}, JotApi.kt:
  /// 146-150) on HTTP 200, null on any transport failure. The ID token
  /// is sent only in this request body — never logged. Native fails
  /// closed: local connected state changes only when the body reports
  /// success, and the caller enforces that.
  ///
  /// Round 31 fix pass (Vera SHOULD-FIX 2): routes through
  /// [_sendAuthed] like every other authenticated call, so an
  /// expired access token refreshes and retries once instead of
  /// failing silently. Non-401 semantics unchanged: decoded body on
  /// HTTP 200, null on anything else.
  Future<Map<String, dynamic>?> linkGoogle(String idToken) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/link-google'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'idToken': idToken}),
        ));
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Round 30 — disconnect the linked Google account, mirroring
  /// native `SettingsViewModel.disconnectGoogleAccount`
  /// (SettingsViewModel.kt:243-263) → `POST api/auth/disconnect-google`
  /// (JotApi.kt:592-593). Returns the decoded `GenericResponse` body
  /// on HTTP 200, null on any transport failure. Native treats the
  /// disconnect as done only when the body carries no error (the
  /// server refuses to remove the last usable sign-in method), and
  /// preserves local state otherwise — the caller enforces that.
  ///
  /// Round 31 fix pass (Vera SHOULD-FIX 2): routes through
  /// [_sendAuthed] like [linkGoogle] — an expired access token
  /// refreshes and retries once. Non-401 semantics unchanged.
  Future<Map<String, dynamic>?> disconnectGoogle() async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/disconnect-google'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(const <String, dynamic>{}),
        ));
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Sign in with Apple — link an Apple account to the signed-in
  /// account, mirroring [linkGoogle]: `POST api/auth/link-apple`
  /// with `{"idToken": ...}`, routed through [_sendAuthed] (401 →
  /// refresh → retry-once). Returns the decoded body on HTTP 200.
  /// The identity token is sent only in this request body — never
  /// logged.
  ///
  /// CONTRACT DIVERGENCE from Google (flagged for Vera): Google's
  /// link/disconnect endpoints report errors inside a 200 body, so
  /// [linkGoogle]/[disconnectGoogle] decode ONLY on 200 and return
  /// null otherwise. The Apple endpoints return link/disconnect
  /// errors as NON-200 (400/401/409) with `{success: false, error}`
  /// bodies — so this method (and [disconnectApple]) decodes the
  /// body on error statuses too and returns it whenever it decodes
  /// to a JSON object. Without that, the server's refusal text
  /// (e.g. the 409 "already connected to another Tabs account")
  /// could never reach the caller. Null remains the outcome for
  /// transport failure / no session / an undecodable body.
  Future<Map<String, dynamic>?> linkApple(String idToken) async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/link-apple'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'idToken': idToken}),
        ));
    if (response == null) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Sign in with Apple — disconnect the linked Apple account,
  /// mirroring [disconnectGoogle]: `POST api/auth/disconnect-apple`.
  /// Same contract divergence as [linkApple]: the body is decoded
  /// on error statuses too, because the 409 refusal ("Set or reset
  /// a password before disconnecting your only sign-in method")
  /// arrives as a NON-200 `{success: false, error}` body and the
  /// disconnect dialog must show it while local state is preserved
  /// (the caller enforces that, exactly like Google).
  Future<Map<String, dynamic>?> disconnectApple() async {
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl/api/auth/disconnect-apple'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(const <String, dynamic>{}),
        ));
    if (response == null) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Authenticated POST with a JSON body → true on HTTP 200.
  /// Token used only in the header; never logged.
  ///
  /// Round 31 — routes through the 401→refresh→retry-once path
  /// unless [allowRefresh] is false (public auth endpoints such as
  /// logout, which native never intercepts).
  Future<bool> _postJson(String path, Map<String, dynamic> body,
      {bool allowRefresh = true}) async {
    if (!allowRefresh) {
      final token = await _sessionStore.readToken();
      if (token == null || token.trim().isEmpty) return false;
      try {
        final response = await _client
            .post(
              Uri.parse('$_baseUrl$path'),
              headers: {
                'Authorization': 'Bearer $token',
                'Content-Type': 'application/json',
              },
              body: jsonEncode(body),
            )
            .timeout(requestTimeout);
        return response.statusCode == 200;
      } catch (_) {
        return false;
      }
    }
    final response = await _sendAuthed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ));
    return response?.statusCode == 200;
  }

  /// Package B — authenticated POST with a JSON body, classified
  /// into a [HabitWriteOutcome] instead of a 200-only bool. The
  /// body is encoded before dispatch: an encode throw is a
  /// pre-dispatch fault (no answer), never a refusal.
  Future<HabitWriteOutcome> _postJsonClassified(
      String path, Map<String, dynamic> body) async {
    final String encodedBody;
    try {
      encodedBody = jsonEncode(body);
    } catch (_) {
      return HabitWriteOutcome.noAnswer;
    }
    final sent = await _sendAuthedDetailed((token) => _client.post(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: encodedBody,
        ));
    return _classifyHabitWrite(sent.response);
  }

  /// The ruling's line: no response → no answer; any 2xx →
  /// success; a 401 (every 401 here has already been through the
  /// refresh path and could not be cleared) → no answer; any other
  /// status → refused.
  static HabitWriteOutcome _classifyHabitWrite(http.Response? response) {
    if (response == null) return HabitWriteOutcome.noAnswer;
    final status = response.statusCode;
    if (status >= 200 && status <= 299) return HabitWriteOutcome.success;
    if (status == 401) return HabitWriteOutcome.noAnswer;
    return HabitWriteOutcome.refused;
  }

  /// Authenticated DELETE → true on HTTP 200.
  Future<bool> _delete(String path) async {
    final response = await _sendAuthed((token) => _client.delete(
          Uri.parse('$_baseUrl$path'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    return response?.statusCode == 200;
  }

  /// Authenticated DELETE with a JSON body → true on HTTP 200
  /// (the push-token unregister: the server needs WHICH token to
  /// remove — one account can hold several devices' tokens).
  Future<bool> _deleteJson(String path, Map<String, dynamic> body) async {
    final response = await _sendAuthed((token) => _client.delete(
          Uri.parse('$_baseUrl$path'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode(body),
        ));
    return response?.statusCode == 200;
  }

  /// Authenticated GET → decoded JSON object, or null on any failure.
  /// The token is used only here, in the header; never logged anywhere.
  Future<Map<String, dynamic>?> _getJson(
    String path, {
    String? sessionToken,
    int? expectedGeneration,
    Duration timeout = requestTimeout,
  }) async {
    final response = await _sendAuthed(
      (token) {
        if (sessionToken != null && token != sessionToken) {
          throw StateError('Habit session changed');
        }
        return _client.get(
          Uri.parse('$_baseUrl$path'),
          headers: {'Authorization': 'Bearer $token'},
        );
      },
      expectedGeneration: expectedGeneration,
      timeout: timeout,
    );
    if (response == null || response.statusCode != 200) return null;
    try {
      final decoded = jsonDecode(response.body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Labs (DRAFT, Dec 2026) — the ONE passthrough the Labs API client
  /// (labs_api.dart) needs: an authed JSON request through the shared
  /// 401 → refresh → retry-once path ([_sendAuthed]). Returns null on
  /// no session / transport failure; otherwise the status and the
  /// decoded object body (null when the body is not a JSON object).
  /// [path] must carry ids only — never an analyte name or any lab
  /// text (server request logs record the URL). The body is never
  /// logged here.
  Future<({int status, Map<String, dynamic>? body})?> labsJsonRequest(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final uri = Uri.parse('$_baseUrl$path');
    final response = await _sendAuthed((token) {
      final headers = <String, String>{
        'Authorization': 'Bearer $token',
        if (body != null) 'Content-Type': 'application/json',
      };
      final encoded = body == null ? null : jsonEncode(body);
      switch (method) {
        case 'POST':
          return _client.post(uri, headers: headers, body: encoded);
        case 'PUT':
          return _client.put(uri, headers: headers, body: encoded);
        case 'DELETE':
          return _client.delete(uri, headers: headers);
        default:
          return _client.get(uri, headers: headers);
      }
    });
    if (response == null) return null;
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      if (d is Map<String, dynamic>) decoded = d;
    } catch (_) {}
    return (status: response.statusCode, body: decoded);
  }

  /// Clinical records transport: fixed own-account route family only.
  /// JSON DELETE must carry the same revision body as PATCH.
  Future<({int status, Map<String, dynamic>? body})?> clinicalEventsJsonRequest(
    String method,
    String path, {
    required int generation,
    Map<String, dynamic>? body,
  }) async {
    if (!const {'GET', 'POST', 'PATCH', 'PUT', 'DELETE'}.contains(method) ||
        !(path == '/api/clinical-events' ||
          path.startsWith('/api/clinical-events/') ||
          path.startsWith('/api/clinical-events?'))) {
      throw ArgumentError('Invalid clinical request');
    }
    final uri = Uri.parse('$_baseUrl$path');
    final encoded = body == null ? null : jsonEncode(body);
    final response = await _sendAuthed((token) {
      final headers = <String, String>{
        'Authorization': 'Bearer $token',
        if (encoded != null) 'Content-Type': 'application/json',
      };
      return switch (method) {
        'POST' => _client.post(uri, headers: headers, body: encoded),
        'PATCH' => _client.patch(uri, headers: headers, body: encoded),
        'PUT' => _client.put(uri, headers: headers, body: encoded),
        'DELETE' => _client.delete(uri, headers: headers, body: encoded),
        _ => _client.get(uri, headers: headers),
      };
    }, expectedGeneration: generation);
    if (response == null) return null;
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      if (d is Map<String, dynamic>) decoded = d;
    } catch (_) {}
    return (status: response.statusCode, body: decoded);
  }

  /// Upcoming Appointments route (`/api/appointments`). Same shape and
  /// session discipline as [clinicalEventsJsonRequest]; kept separate
  /// so each path allowlist stays exact.
  Future<({int status, Map<String, dynamic>? body})?> appointmentsJsonRequest(
    String method,
    String path, {
    required int generation,
    Map<String, dynamic>? body,
  }) async {
    if (!const {'GET', 'POST', 'PATCH', 'PUT', 'DELETE'}.contains(method) ||
        !(path == '/api/appointments' ||
            path.startsWith('/api/appointments/') ||
            path.startsWith('/api/appointments?'))) {
      throw ArgumentError('Invalid appointments request');
    }
    final uri = Uri.parse('$_baseUrl$path');
    final encoded = body == null ? null : jsonEncode(body);
    final response = await _sendAuthed((token) {
      final headers = <String, String>{
        'Authorization': 'Bearer $token',
        if (encoded != null) 'Content-Type': 'application/json',
      };
      return switch (method) {
        'POST' => _client.post(uri, headers: headers, body: encoded),
        'PATCH' => _client.patch(uri, headers: headers, body: encoded),
        'PUT' => _client.put(uri, headers: headers, body: encoded),
        'DELETE' => _client.delete(uri, headers: headers, body: encoded),
        _ => _client.get(uri, headers: headers),
      };
    }, expectedGeneration: generation);
    if (response == null) return null;
    Map<String, dynamic>? decoded;
    try {
      final d = jsonDecode(response.body);
      if (d is Map<String, dynamic>) decoded = d;
    } catch (_) {}
    return (status: response.statusCode, body: decoded);
  }

  /// A local explicit unverified flag refuses dispatch; the actual server
  /// route also requires verified email and is the capability authority.
  Future<({String owner, int generation})?> captureClinicalSession() =>
      _sessionStore.withCredentials((generation) async {
        if (generation == null || !_matchesExpectedGeneration(generation) ||
            await _sessionStore.readEmailVerified() == false) {
          return null;
        }
        final token = await _sessionStore.readToken();
        final owner = (await _sessionStore.readEmail())?.trim().toLowerCase();
        if (token == null || token.trim().isEmpty || owner == null ||
            owner.isEmpty) {
          return null;
        }
        return (owner: owner, generation: generation);
      });

  static int? _asInt(dynamic v) {
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }
}

/// The 14 shareable category keys (taxonomy v2, Shared Home
/// package, Dec 6, 2026), in Juno's signed order (the original 8
/// from build-mcp-sharing/JUNO-COPY.md §a2 keep their relative
/// order; the v2 entries slot into taxonomy position per
/// build-shared-home/JUNO-RULING.md). Stable server strings
/// (jot-server `CATEGORY_KEYS`); the server re-sorts any payload
/// into this order, and the app renders category lists in this
/// order too (Juno's {categories} slot rule).
const List<String> dataShareCategoryKeys = [
  'medications',
  'sleep',
  'daily_scores',
  'heart_rate_spikes',
  'resting_heart_rate',
  'hrv',
  'blood_pressure',
  'water',
  'habits',
  'streak',
  'badges_and_gems',
  'log_entries',
  'summaries',
  'reports',
];

/// Friend data sharing — one grant row from
/// `GET /api/data-shares/outgoing|incoming` (or the `share`
/// object a create/transition answers with). The other party is
/// nested under `recipient` (outgoing) or `sharer` (incoming);
/// the create/transition answers carry flat ids instead, which
/// parse with empty names (the screen re-fetches lists after a
/// write, so display rows always come from the list endpoints).
class DataShareDto {
  final String id;

  /// The other party's user id (recipient for outgoing, sharer
  /// for incoming).
  final String otherId;
  final String otherNickname;
  final String otherTag;

  /// Category keys (subset of [dataShareCategoryKeys]).
  final List<String> categories;

  /// pending | accepted | declined | revoked.
  final String status;
  final DateTime? createdAt;

  /// When the recipient responded (accept/decline) — the
  /// "since" date of an accepted share.
  final DateTime? respondedAt;

  const DataShareDto({
    required this.id,
    required this.otherId,
    required this.otherNickname,
    required this.otherTag,
    required this.categories,
    required this.status,
    this.createdAt,
    this.respondedAt,
  });

  bool get isPending => status == 'pending';
  bool get isAccepted => status == 'accepted';

  DataShareDto copyWith(
      {List<String>? categories, String? status, DateTime? respondedAt}) {
    return DataShareDto(
      id: id,
      otherId: otherId,
      otherNickname: otherNickname,
      otherTag: otherTag,
      categories: categories ?? this.categories,
      status: status ?? this.status,
      createdAt: createdAt,
      respondedAt: respondedAt ?? this.respondedAt,
    );
  }

  /// Tolerant parse; null for a row with no id. [outgoing]
  /// selects which nested party object to read.
  static DataShareDto? fromJson(Map<String, dynamic> json,
      {required bool outgoing}) {
    final rawId = json['id'];
    if (rawId == null) return null;
    final partyKey = outgoing ? 'recipient' : 'sharer';
    final party = json[partyKey];
    String otherId = '';
    String nickname = '';
    String tag = '';
    if (party is Map<String, dynamic>) {
      otherId = '${party['id'] ?? ''}';
      nickname = '${party['nickname'] ?? ''}';
      tag = '${party['tag'] ?? ''}';
    } else {
      // Flat create/transition shape: {recipientId} / {sharerId}.
      final flat = json[outgoing ? 'recipientId' : 'sharerId'];
      if (flat != null) otherId = '$flat';
    }
    final rawCats = json['categories'];
    final cats = <String>[];
    if (rawCats is List) {
      for (final c in rawCats) {
        if (c is String && dataShareCategoryKeys.contains(c)) {
          cats.add(c);
        }
      }
    }
    // Render order is Juno's §a2 order regardless of payload order.
    cats.sort((a, b) => dataShareCategoryKeys
        .indexOf(a)
        .compareTo(dataShareCategoryKeys.indexOf(b)));
    return DataShareDto(
      id: rawId.toString(),
      otherId: otherId,
      otherNickname: nickname,
      otherTag: tag,
      categories: cats,
      status: '${json['status'] ?? ''}',
      createdAt: AiConnectionDto._parseTimestamp(json['created_at']),
      respondedAt: AiConnectionDto._parseTimestamp(json['responded_at']),
    );
  }
}

/// Friend data sharing — one last-read row from
/// `GET /api/data-shares/last-read`: the latest successful shared
/// read of my data by one friend's AI, for one category.
class ShareLastReadDto {
  final String recipientId;
  final String nickname;
  final String tag;

  /// Category key (one of [dataShareCategoryKeys]).
  final String category;
  final DateTime? readAt;

  const ShareLastReadDto({
    required this.recipientId,
    required this.nickname,
    required this.tag,
    required this.category,
    this.readAt,
  });

  static ShareLastReadDto? fromJson(Map<String, dynamic> json) {
    final rawId = json['recipient_id'];
    final rawCat = json['category'];
    if (rawId == null || rawCat is! String || rawCat.isEmpty) {
      return null;
    }
    return ShareLastReadDto(
      recipientId: rawId.toString(),
      nickname: '${json['nickname'] ?? ''}',
      tag: '${json['tag'] ?? ''}',
      category: rawCat,
      readAt: AiConnectionDto._parseTimestamp(json['read_at']),
    );
  }
}

/// Round 18 — friend row from `GET /api/friends/list`.
/// Mirrors native `FriendDto`.
class FriendDto {
  final String id;
  final String nickname;
  final String tag;
  final String status;
  final int level;

  /// Community revamp (Option A, Nov 19, 2026): GAME stats from
  /// `GET /api/friends/list` — the server change is additive
  /// (`gemBalance` / `currentStreak` aliases on the joined profile
  /// row), so both default to 0 when the deployed server does not
  /// send them yet. Streak and gems are visible to confirmed
  /// friends; they are NOT gated by the health-data sharing opt-in.
  final int gemBalance;
  final int currentStreak;

  /// Profile picture (Nov 23, 2026): the friend's picked avatar id
  /// (`avatar_01`..`avatar_15`) from the friends list row's
  /// `avatarId` key. Null when the row carries no usable id — the
  /// row then renders its initials fallback, exactly as before.
  final String? avatarId;

  const FriendDto({
    required this.id,
    required this.nickname,
    required this.tag,
    required this.status,
    required this.level,
    this.gemBalance = 0,
    this.currentStreak = 0,
    this.avatarId,
  });

  factory FriendDto.fromJson(Map<String, dynamic> json) {
    final rawAvatarId = json['avatarId'];
    return FriendDto(
      id: '${json['id'] ?? ''}',
      nickname: '${json['nickname'] ?? ''}',
      tag: '${json['tag'] ?? ''}',
      status: '${json['status'] ?? ''}',
      // Tolerant: server numbers may arrive as strings.
      level: TabsBackend._asInt(json['level']) ?? 0,
      gemBalance:
          TabsBackend._asInt(json['gemBalance'] ?? json['gem_balance']) ??
              0,
      currentStreak: TabsBackend._asInt(json['currentStreak']) ?? 0,
      // Tolerant, mirroring the rest of this parser: only a
      // non-empty string is a picture id; anything else is none.
      avatarId: (rawAvatarId is String && rawAvatarId.trim().isNotEmpty)
          ? rawAvatarId
          : null,
    );
  }

  FriendDto copyWith({
    int? gemBalance,
    int? currentStreak,
    int? level,
    String? avatarId,
  }) {
    return FriendDto(
      id: id,
      nickname: nickname,
      tag: tag,
      status: status,
      level: level ?? this.level,
      gemBalance: gemBalance ?? this.gemBalance,
      currentStreak: currentStreak ?? this.currentStreak,
      avatarId: avatarId ?? this.avatarId,
    );
  }
}

/// MCP v1.1 — one AI connection row from `GET /api/api-tokens`.
/// Metadata only: the payload carries no secret material, and
/// [tokenPrefix] is deliberately NOT modelled — this app never
/// displays any part of a connection's credential.
class AiConnectionDto {
  final String id;
  final String name;
  final DateTime? connectedAt;
  final DateTime? lastUsedAt;

  const AiConnectionDto({
    required this.id,
    required this.name,
    this.connectedAt,
    this.lastUsedAt,
  });

  /// Tolerant parse (additive v1.1 fields are ignored). Returns
  /// null for a revoked row — the Connect an AI screen lists only
  /// connections that can still read — and for a row with no id.
  /// Revocation arrives either as the v1 `revoked_at` timestamp
  /// or a boolean `revoked` flag; both are honoured.
  static AiConnectionDto? fromJson(Map<String, dynamic> json) {
    if (json['revoked'] == true || json['revoked_at'] != null) {
      return null;
    }
    final rawId = json['id'];
    if (rawId == null) return null;
    final rawName = json['name'];
    return AiConnectionDto(
      id: rawId.toString(),
      name: (rawName is String && rawName.trim().isNotEmpty)
          ? rawName
          : 'Unknown app',
      connectedAt: _parseTimestamp(json['created_at']),
      lastUsedAt: _parseTimestamp(json['last_used_at']),
    );
  }

  /// ISO-8601 string or epoch (seconds or milliseconds) →
  /// device-local time; anything else is null (the row still
  /// renders, just without that line).
  static DateTime? _parseTimestamp(dynamic v) {
    if (v is String) {
      final parsed = DateTime.tryParse(v);
      return parsed?.toLocal();
    }
    if (v is num) {
      final n = v.toInt();
      if (n > 100000000000) {
        return DateTime.fromMillisecondsSinceEpoch(n).toLocal();
      }
      if (n > 1000000000) {
        return DateTime.fromMillisecondsSinceEpoch(n * 1000).toLocal();
      }
    }
    return null;
  }
}

/// Round 18 — friend notification from `GET /api/friends/notifications`.
/// Mirrors native `FriendNotificationDto`.
class FriendNotificationDto {
  final int id;
  final String type;
  final String message;
  final bool isRead;
  final String createdAt;
  final String? senderNickname;
  final String? senderTag;

  /// Round 48 — the pending friend request's id when [type] is
  /// `friend_request` (native `FriendNotificationDto.friendRequestId`,
  /// JotApi.kt). Round 18's port dropped this field, which is why
  /// accept/decline was impossible; native renders the buttons only
  /// when it is non-null.
  final int? friendRequestId;

  /// Profile picture id (`avatar_01`..`avatar_15`) of the sender when
  /// present on the notification row (`senderAvatarId`).
  final String? senderAvatarId;

  const FriendNotificationDto({
    required this.id,
    required this.type,
    required this.message,
    required this.isRead,
    required this.createdAt,
    this.senderNickname,
    this.senderTag,
    this.friendRequestId,
    this.senderAvatarId,
  });

  factory FriendNotificationDto.fromJson(Map<String, dynamic> json) {
    final rawAvatarId = json['senderAvatarId'] ?? json['avatarId'];
    return FriendNotificationDto(
      // Tolerant: server numbers may arrive as strings.
      id: TabsBackend._asInt(json['id']) ?? 0,
      type: '${json['type'] ?? ''}',
      message: '${json['message'] ?? ''}',
      isRead: json['isRead'] == true,
      createdAt: '${json['createdAt'] ?? ''}',
      senderNickname: json['senderNickname']?.toString(),
      senderTag: json['senderTag']?.toString(),
      friendRequestId: TabsBackend._asInt(json['friendRequestId']),
      senderAvatarId:
          (rawAvatarId is String && rawAvatarId.trim().isNotEmpty)
              ? rawAvatarId
              : null,
    );
  }

  FriendNotificationDto copyWith({bool? isRead, String? senderAvatarId}) {
    return FriendNotificationDto(
      id: id,
      type: type,
      message: message,
      isRead: isRead ?? this.isRead,
      createdAt: createdAt,
      senderNickname: senderNickname,
      senderTag: senderTag,
      friendRequestId: friendRequestId,
      senderAvatarId: senderAvatarId ?? this.senderAvatarId,
    );
  }
}

/// Friend Streaks (Design §4, Nov 23, 2026) — partner metadata nested
/// inside [FriendStreakIncomingDto] and [FriendStreakPairDto].
class FriendStreakPartnerDto {
  final String userId;
  final String nickname;
  final String tag;
  final String? avatarId;

  const FriendStreakPartnerDto({
    required this.userId,
    required this.nickname,
    required this.tag,
    this.avatarId,
  });

  factory FriendStreakPartnerDto.fromJson(Map<String, dynamic> json) {
    final rawAvatarId = json['avatarId'] ?? json['avatar_id'];
    return FriendStreakPartnerDto(
      userId: '${json['userId'] ?? json['id'] ?? ''}',
      nickname: '${json['nickname'] ?? ''}',
      tag: '${json['tag'] ?? ''}',
      avatarId: (rawAvatarId is String && rawAvatarId.trim().isNotEmpty)
          ? rawAvatarId
          : null,
    );
  }

  FriendStreakPartnerDto copyWith({
    String? userId,
    String? nickname,
    String? tag,
    String? avatarId,
  }) {
    return FriendStreakPartnerDto(
      userId: userId ?? this.userId,
      nickname: nickname ?? this.nickname,
      tag: tag ?? this.tag,
      avatarId: avatarId ?? this.avatarId,
    );
  }
}

/// Friend Streaks (Design §4) — one incoming invite row from
/// `GET /api/friends/streaks` (`incoming[]`).
class FriendStreakIncomingDto {
  final String pairId;
  final FriendStreakPartnerDto partner;
  final String? createdAt;

  const FriendStreakIncomingDto({
    required this.pairId,
    required this.partner,
    this.createdAt,
  });

  String get userId => partner.userId;
  String get nickname => partner.nickname;
  String get tag => partner.tag;
  String? get avatarId => partner.avatarId;

  factory FriendStreakIncomingDto.fromJson(Map<String, dynamic> json) {
    final rawPartner = json['partner'];
    final partner = rawPartner is Map<String, dynamic>
        ? FriendStreakPartnerDto.fromJson(rawPartner)
        : FriendStreakPartnerDto.fromJson(json);
    final rawCreated = json['createdAt'] ?? json['created_at'];
    return FriendStreakIncomingDto(
      pairId: '${json['pairId'] ?? json['id'] ?? ''}',
      partner: partner,
      createdAt: rawCreated?.toString(),
    );
  }

  FriendStreakIncomingDto copyWith({
    String? pairId,
    FriendStreakPartnerDto? partner,
    String? createdAt,
  }) {
    return FriendStreakIncomingDto(
      pairId: pairId ?? this.pairId,
      partner: partner ?? this.partner,
      createdAt: createdAt ?? this.createdAt,
    );
  }
}

/// Friend Streaks (Design §4) — one active pair view from
/// `GET /api/friends/streaks` (`pairs[]`).
class FriendStreakPairDto {
  final String pairId;
  final FriendStreakPartnerDto partner;
  final String status;
  final int count;
  final int best;
  final bool viewerFinishedToday;
  final bool partnerFinishedToday;
  final String statusKind;
  final bool freezeKeptAlive;
  final bool viewerNudgedToday;

  const FriendStreakPairDto({
    required this.pairId,
    required this.partner,
    this.status = 'active',
    this.count = 0,
    this.best = 0,
    this.viewerFinishedToday = false,
    this.partnerFinishedToday = false,
    this.statusKind = '',
    this.freezeKeptAlive = false,
    this.viewerNudgedToday = false,
  });

  String get userId => partner.userId;
  String get nickname => partner.nickname;
  String get tag => partner.tag;
  String? get avatarId => partner.avatarId;

  factory FriendStreakPairDto.fromJson(Map<String, dynamic> json) {
    final rawPartner = json['partner'];
    final partner = rawPartner is Map<String, dynamic>
        ? FriendStreakPartnerDto.fromJson(rawPartner)
        : FriendStreakPartnerDto.fromJson(json);
    return FriendStreakPairDto(
      pairId: '${json['pairId'] ?? json['id'] ?? ''}',
      partner: partner,
      status: '${json['status'] ?? 'active'}',
      count: TabsBackend._asInt(json['count']) ?? 0,
      best: TabsBackend._asInt(json['best']) ?? 0,
      viewerFinishedToday: json['viewerFinishedToday'] == true,
      partnerFinishedToday: json['partnerFinishedToday'] == true,
      statusKind: '${json['statusKind'] ?? ''}',
      freezeKeptAlive: json['freezeKeptAlive'] == true,
      viewerNudgedToday: json['viewerNudgedToday'] == true,
    );
  }

  FriendStreakPairDto copyWith({
    String? pairId,
    FriendStreakPartnerDto? partner,
    String? status,
    int? count,
    int? best,
    bool? viewerFinishedToday,
    bool? partnerFinishedToday,
    String? statusKind,
    bool? freezeKeptAlive,
    bool? viewerNudgedToday,
  }) {
    return FriendStreakPairDto(
      pairId: pairId ?? this.pairId,
      partner: partner ?? this.partner,
      status: status ?? this.status,
      count: count ?? this.count,
      best: best ?? this.best,
      viewerFinishedToday: viewerFinishedToday ?? this.viewerFinishedToday,
      partnerFinishedToday: partnerFinishedToday ?? this.partnerFinishedToday,
      statusKind: statusKind ?? this.statusKind,
      freezeKeptAlive: freezeKeptAlive ?? this.freezeKeptAlive,
      viewerNudgedToday: viewerNudgedToday ?? this.viewerNudgedToday,
    );
  }
}

/// Friend Streaks (Design §4) — full response envelope from
/// `GET /api/friends/streaks`:
/// `{ incoming: [...], outgoingPending: [friendId...], pairs: [pairView...] }`.
class FriendStreaksDto {
  final List<FriendStreakIncomingDto> incoming;
  final List<String> outgoingPending;

  /// Optional map of `friendId -> pairId` for outgoing pending invites
  /// when the server or a local invite response provides a pairId,
  /// enabling EDIT-mode cancellation via `POST /api/friends/streaks/remove`.
  final Map<String, String> outgoingPendingPairIds;
  final List<FriendStreakPairDto> pairs;

  const FriendStreaksDto({
    this.incoming = const [],
    this.outgoingPending = const [],
    this.outgoingPendingPairIds = const {},
    this.pairs = const [],
  });

  static const FriendStreaksDto empty = FriendStreaksDto();

  factory FriendStreaksDto.fromJson(Map<String, dynamic> json) {
    final incoming = <FriendStreakIncomingDto>[];
    final rawIncoming = json['incoming'];
    if (rawIncoming is List) {
      for (final item in rawIncoming) {
        if (item is Map<String, dynamic>) {
          try {
            incoming.add(FriendStreakIncomingDto.fromJson(item));
          } catch (_) {
            // Skip malformed rows — never fail the whole payload.
          }
        }
      }
    }

    final outgoingPending = <String>[];
    final outgoingPairIds = <String, String>{};
    final rawOutgoing = json['outgoingPending'];
    if (rawOutgoing is List) {
      for (final item in rawOutgoing) {
        if (item is String && item.trim().isNotEmpty) {
          outgoingPending.add(item);
        } else if (item is Map<String, dynamic>) {
          final partner = item['partner'];
          final friendId = '${item['friendId'] ?? item['userId'] ?? (partner is Map ? partner['userId'] : '') ?? ''}';
          final pairId = '${item['pairId'] ?? item['id'] ?? ''}';
          if (friendId.isNotEmpty) {
            outgoingPending.add(friendId);
            if (pairId.isNotEmpty) outgoingPairIds[friendId] = pairId;
          }
        }
      }
    }

    final pairs = <FriendStreakPairDto>[];
    final rawPairs = json['pairs'];
    if (rawPairs is List) {
      for (final item in rawPairs) {
        if (item is Map<String, dynamic>) {
          try {
            final dto = FriendStreakPairDto.fromJson(item);
            // Design §7: ended pairs are never listed in active pairs.
            // History statuses (ended / removed / declined) are not
            // live pairs — the ended notification carries them, and
            // the friend becomes invitable again.
            if (dto.status != 'ended' &&
                dto.status != 'removed' &&
                dto.status != 'declined') {
              pairs.add(dto);
            }
          } catch (_) {
            // Skip malformed rows — never fail the whole payload.
          }
        }
      }
    }

    return FriendStreaksDto(
      incoming: incoming,
      outgoingPending: outgoingPending,
      outgoingPendingPairIds: outgoingPairIds,
      pairs: pairs,
    );
  }

  FriendStreaksDto copyWith({
    List<FriendStreakIncomingDto>? incoming,
    List<String>? outgoingPending,
    Map<String, String>? outgoingPendingPairIds,
    List<FriendStreakPairDto>? pairs,
  }) {
    return FriendStreaksDto(
      incoming: incoming ?? this.incoming,
      outgoingPending: outgoingPending ?? this.outgoingPending,
      outgoingPendingPairIds:
          outgoingPendingPairIds ?? this.outgoingPendingPairIds,
      pairs: pairs ?? this.pairs,
    );
  }
}

/// Round 48 — one friend's shared today stats from
/// `GET /api/friends/data/{friendId}`. Mirrors native
/// `FriendDetailDto` (JotApi.kt). Every stat is nullable: native
/// renders "·" for a missing stat, and [sharingEnabled] false shows
/// the "turned off data sharing" state instead of stats.
class FriendDetail {
  final String friendId;
  final String nickname;
  final String tag;
  final bool sharingEnabled;
  final int? todaySleepMins;
  final int? todayAvgHr;
  final int? todayScore;
  final int? todaySpikes;
  final int? todaySleepDebt;

  /// Community revamp (Option A, Nov 19, 2026): GAME stats, shown
  /// to confirmed friends even when [sharingEnabled] is false —
  /// only the health stats above sit behind the sharing gate.
  /// Non-nullable with an honest 0 default: 0 streak / 0 gems are
  /// real values, unlike the nullable health stats' "·" rendering.
  final int gemBalance;
  final int currentStreak;

  const FriendDetail({
    required this.friendId,
    required this.nickname,
    required this.tag,
    required this.sharingEnabled,
    this.todaySleepMins,
    this.todayAvgHr,
    this.todayScore,
    this.todaySpikes,
    this.todaySleepDebt,
    this.gemBalance = 0,
    this.currentStreak = 0,
  });

  /// Parses the `data` object of a `FriendDetailResponse`. Null when
  /// the payload isn't detail-shaped. Never throws.
  static FriendDetail? fromJson(dynamic raw) {
    if (raw is! Map<String, dynamic>) return null;
    try {
      return FriendDetail(
        friendId: '${raw['friendId'] ?? ''}',
        nickname: '${raw['nickname'] ?? ''}',
        tag: '${raw['tag'] ?? ''}',
        sharingEnabled: raw['sharingEnabled'] == true,
        todaySleepMins: TabsBackend._asInt(raw['todaySleepMins']),
        todayAvgHr: TabsBackend._asInt(raw['todayAvgHr']),
        todayScore: TabsBackend._asInt(raw['todayScore']),
        todaySpikes: TabsBackend._asInt(raw['todaySpikes']),
        todaySleepDebt: TabsBackend._asInt(raw['todaySleepDebt']),
        gemBalance:
            TabsBackend._asInt(raw['gemBalance'] ?? raw['gem_balance']) ??
                0,
        currentStreak: TabsBackend._asInt(raw['currentStreak']) ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

typedef _BackendSessionKey = ({String baseUrl, int generation, String token});
typedef _RequestSession = ({int generation, String token});

/// Round 31 — internal outcome of the single-flight refresh.
/// Never leaves this file; callers of the backend only see the
/// retried response or their normal failure result.
sealed class _RefreshOutcome {
  const _RefreshOutcome();
}

/// Refresh succeeded (or a concurrent caller already rotated the
/// token) — retry with the current bearer if the generation still matches.
class _RefreshSucceeded extends _RefreshOutcome {
  const _RefreshSucceeded();
}

class _RefreshTemporary extends _RefreshOutcome {
  const _RefreshTemporary();
}

/// Definitive refresh failure — the session has already been
/// cleared and [TabsBackend.onSessionExpired] fired by the wrapper.
class _RefreshDefinitive extends _RefreshOutcome {
  const _RefreshDefinitive();
}
