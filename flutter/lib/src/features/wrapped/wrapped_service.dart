import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:tabs_lab/src/data/tabs_backend.dart';

import 'wrapped_models.dart';

/// Local "viewed" tracking for Wrapped, per (user, year) — DESIGN
/// §2: the in-app moment presents once on first open when a payload
/// exists unviewed; the Home banner persists until viewed; after
/// viewing, quiet permanent entries (drawer + Tools) remain.
///
/// The store is owner-stamped like the app's other account-bound
/// stores: a year's key holds the email that viewed it, so another
/// account on the same device never inherits the viewed state.
class WrappedViewedStore {
  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;

  WrappedViewedStore({
    Future<String?> Function(String key)? read,
    Future<void> Function(String key, String value)? write,
  })  : _read = read ??
            ((key) => const FlutterSecureStorage().read(key: key)),
        _write = write ??
            ((key, value) =>
                const FlutterSecureStorage().write(key: key, value: value));

  static String keyFor(int year) => 'wrapped_viewed_$year';

  static String _norm(String email) => email.trim().toLowerCase();

  Future<bool> isViewed(String email, int year) async {
    try {
      final stored = await _read(keyFor(year));
      return stored != null && _norm(stored) == _norm(email);
    } catch (_) {
      return false;
    }
  }

  Future<void> markViewed(String email, int year) async {
    try {
      await _write(keyFor(year), _norm(email));
    } catch (_) {}
  }
}

/// Fetches the Wrapped payload the app should care about right
/// now and answers the delivery questions (exists? viewed?) for
/// the presenter, the Home banner and the quiet entries.
///
/// Candidate years: the current calendar year first; in January
/// the PREVIOUS year is also a candidate (the NYE payload is for
/// the year that just ended, and it stays available through at
/// least Jan 31 — ACCEPTANCE A-4).
class WrappedService {
  final TabsBackend Function() _backendFactory;
  final WrappedViewedStore viewedStore;
  final DateTime Function() _now;

  WrappedService({
    TabsBackend Function()? backendFactory,
    WrappedViewedStore? viewedStore,
    DateTime Function()? now,
  })  : _backendFactory = backendFactory ?? (() => TabsBackend()),
        viewedStore = viewedStore ?? WrappedViewedStore(),
        _now = now ?? DateTime.now;

  /// Shared clock for the entry UI and deterministic availability tests.
  DateTime get currentTime => _now();

  static List<int> candidateYears(DateTime now) {
    final years = <int>[now.year];
    if (now.month == 1) years.add(now.year - 1);
    return years;
  }

  /// Years whose locally saved video the entry screen may replay
  /// when [fetchAvailable] answers null, newest first. Unlike
  /// [candidateYears], the previous year stays listed after
  /// January: the file is the user's own and has no server window.
  List<int> localReplayYears() {
    final year = _now().year;
    return [year, year - 1];
  }

  /// The newest candidate year's payload with a non-empty deck,
  /// or null when the user has no Wrapped yet. Never throws.
  Future<WrappedPayload?> fetchAvailable() async {
    try {
      final backend = _backendFactory();
      for (final year in candidateYears(_now())) {
        final body = await backend.fetchWrapped(year);
        if (body == null) continue;
        final payload = WrappedPayload.fromJson(body);
        if (payload.cards.isNotEmpty) return payload;
      }
    } catch (_) {}
    return null;
  }

  Future<bool> isViewed(String email, WrappedPayload payload) =>
      viewedStore.isViewed(email, payload.year);

  Future<void> markViewed(String email, WrappedPayload payload) =>
      viewedStore.markViewed(email, payload.year);
}

/// The hold-service half of the presenter pair (the house pattern:
/// StreakCelebrationService / FriendStreakGoesUpService). Holds at
/// most one unviewed payload per process run and hands it to the
/// app-root [WrappedPresenter]; a payload presents exactly once
/// per process, and the persisted viewed stamp stops it across
/// processes.
class WrappedPresentationService {
  WrappedPresentationService._();

  static final WrappedPresentationService instance =
      WrappedPresentationService._();

  WrappedPayload? _pending;
  String? _pendingEmail;
  bool _showing = false;
  final Set<String> _presentedKeys = {};
  void Function()? _presenter;

  WrappedPayload? get pending => _pending;
  String? get pendingEmail => _pendingEmail;
  bool get isShowing => _showing;

  void registerPresenter(void Function() present) {
    _presenter = present;
    if (_pending != null) present();
  }

  void unregisterPresenter(void Function() present) {
    if (_presenter == present) _presenter = null;
  }

  /// Holds [payload] for presentation. No-op when this (email,
  /// year) was already presented this run or is already held.
  void hold(WrappedPayload payload, String email) {
    // Ship-marker reference (keeps tabsWrapped on a live path).
    if (kTabsWrappedMarker.isEmpty) return;
    final key = '${email.trim().toLowerCase()}:${payload.year}';
    if (_presentedKeys.contains(key)) return;
    if (_pending != null) return;
    _pending = payload;
    _pendingEmail = email;
    _presenter?.call();
  }

  void handleResumed() {
    if (_pending != null) _presenter?.call();
  }

  /// Consumes the held payload and runs [show]; the key settles
  /// when the route dismisses — dismissal never re-presents.
  Future<void> presentHeld(
    WrappedPayload payload,
    Future<void> Function() show,
  ) async {
    if (!identical(_pending, payload)) return;
    final email = _pendingEmail ?? '';
    _pending = null;
    _pendingEmail = null;
    _showing = true;
    try {
      await show();
    } finally {
      _showing = false;
      _presentedKeys.add('${email.trim().toLowerCase()}:${payload.year}');
    }
  }

  /// Claims the stage for the wrapped_ready push-tap entry screen
  /// (C-1): while claimed, [isShowing] is true, so the app-root
  /// [WrappedPresenter] declines to present a deck it holds in the
  /// meantime. Returns false — no claim — when the presenter
  /// already holds or is showing the deck.
  bool claimForPushTap() {
    if (_showing || _pending != null) return false;
    _showing = true;
    return true;
  }

  /// Ends a [claimForPushTap] claim. When the entry screen opened
  /// [shown], that (email, year) settles as presented and a hold of
  /// the same deck that landed during the claim is dropped — the
  /// user just saw it. Any other hold is handed to the presenter.
  void releasePushTapClaim({WrappedPayload? shown, String? email}) {
    _showing = false;
    if (shown != null) {
      final who = email?.trim().toLowerCase();
      if (who != null && who.isNotEmpty) {
        _presentedKeys.add('$who:${shown.year}');
      }
      final held = _pending;
      final heldWho = (_pendingEmail ?? '').trim().toLowerCase();
      if (held != null &&
          held.year == shown.year &&
          (who == null || who.isEmpty || heldWho == who)) {
        _pending = null;
        _pendingEmail = null;
      }
    }
    if (_pending != null) _presenter?.call();
  }

  @visibleForTesting
  void debugReset() {
    _pending = null;
    _pendingEmail = null;
    _showing = false;
    _presentedKeys.clear();
    _presenter = null;
  }
}
