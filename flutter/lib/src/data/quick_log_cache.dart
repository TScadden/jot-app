import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/owner_scoped_storage.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';

/// Round 19c — stale-while-revalidate cache for the Quick Log screen,
/// modeled directly on [HomeDataCache] (round 16).
///
/// Founder's directive: Quick Log must render on the first frame. The
/// last-known categories, recent suggestions, today's entry count, and
/// membership flags render instantly from this cache on every open,
/// and the server refresh runs quietly in the background, merging in
/// without blanking or flashing. A failed refresh keeps the cached
/// values — the screen never falls back to a spinner or a wrong gate
/// state.
///
/// Two layers, same as Home:
/// - **Memory** (process lifetime): synchronous first-frame render on
///   tab switches / re-entry. Outlives the `QuickLogScreen` widget.
/// - **Disk** (flutter_secure_storage, one JSON blob): cold starts
///   show last-known values instead of skeletons. Warmed before the
///   first frame in `main()` via [warmFromDisk].
///
/// Validity rules:
/// - Today's entry count is date-scoped: it applies only when it was
///   computed on the device-local calendar day it claims to count.
///   A new day drops it (the background refresh recomputes it within
///   seconds). The snapshot reports it as not-loaded in that case.
/// - Categories, recent suggestions, and membership persist across
///   days (they move slowly), but the screen still background-refreshes
///   them on EVERY open — persistence is a render seed, never a
///   substitute for the server truth.
///
/// The *absence* of data is cached too: a completed load with an
/// empty category list marks the section loaded, so the UI shows its
/// honest empty state instantly instead of a skeleton.
///
/// Honest-states rule holds: the cache only ever holds real values
/// from the last completed load. It never invents categories,
/// suggestions, counts, or membership.
///
/// Privacy (Juno): cached values live in flutter_secure_storage —
/// Android Keystore-backed EncryptedSharedPreferences, the same
/// encrypted-at-rest store as the auth session and the home cache.
/// Recent-suggestion rows are the user's own on-device log data,
/// already readable by any code in this process; this cache adds no
/// new transmission path.
///
/// Account binding (Round 19c fix, Vera BLOCKING 1): the snapshot is
/// owned by exactly one account and each account's blob has its own
/// key ([storageKeyFor]). When the session account changes,
/// [warmFromDisk] and the login-success hook ([clearIfOwnerMismatch],
/// called from `main.dart`) drop the whole snapshot from memory and
/// load the current account's own; the previous account's blob stays
/// on disk, unread, for its return. The first frame can only show the
/// current account's rows or skeletons — never another account's.
class QuickLogCache {
  /// The key every account shared before blobs were stored per account.
  /// A blob found here moves to its account's key on the first load
  /// that knows the account. Snapshots with no known account still land
  /// here, marked with [unverifiedOwnerField] and never adopted.
  static const String storageKey = 'quick_log_cache_v1';

  /// Where [owner]'s blob lives.
  static String storageKeyFor(String owner) =>
      ownerScopedKey(storageKey, owner);

  static final QuickLogCache instance = QuickLogCache._internal();
  QuickLogCache._internal();

  // Injectable storage (same seam as HomeDataCache): unit tests pass
  // in-memory fakes so no test touches platform channels.
  Future<String?> Function(String key) _read =
      (key) => const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write =
      (key, value) =>
          const FlutterSecureStorage().write(key: key, value: value);
  Future<void> Function(String key) _delete =
      (key) => const FlutterSecureStorage().delete(key: key);

  OwnerScopedStorage get _scoped => OwnerScopedStorage(
        sharedKey: storageKey,
        read: _read,
        write: _write,
        delete: _delete,
      );

  @visibleForTesting
  void debugSetStore({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    Future<void> Function(String key)? delete,
  }) {
    _read = read;
    _write = write;
    if (delete != null) _delete = delete;
  }

  @visibleForTesting
  void debugReset() => _resetMemory();

  /// Bumped whenever the snapshot is dropped, so a disk read that
  /// started before is discarded.
  int _generation = 0;

  /// The account the active-owner record names, once written here.
  String? _recordedActiveOwner;

  void _resetMemory() {
    _generation++;
    _recordedActiveOwner = null;
    _categories = const [];
    _categoriesLoaded = false;
    _recentSuggestions = const [];
    _recentsLoaded = false;
    _todayCount = 0;
    _countDate = null;
    _isUnlimited = false;
    _isAdmin = false;
    _membershipKnown = false;
    _membershipVerifiedAt = null;
    _fetchedAt = null;
    _ownerEmail = null;
  }

  /// The account this snapshot belongs to (normalized session email),
  /// or null when no load has ever been bound to an account.
  String? _ownerEmail;
  String? get ownerEmail => _ownerEmail;

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  /// Binds the cache to [email]. Sections loaded while no account was
  /// known become this account's; another account's never do: they are
  /// dropped from memory first.
  void bindToAccount(String? email) {
    final normalized = _normalizeEmail(email);
    if (normalized == null || normalized == _ownerEmail) return;
    if (_ownerEmail != null) _resetMemory();
    _ownerEmail = normalized;
  }

  /// Login-success / warm-time ownership enforcement (Vera BLOCKING
  /// 1). If the snapshot in memory belongs to a different account than
  /// [email] — or to no recorded account — it is dropped synchronously,
  /// [email]'s own blob is loaded, and true is returned. The previous
  /// account's blob is not touched. A matching owner keeps everything
  /// and returns false. Never throws.
  Future<bool> clearIfOwnerMismatch(String? email) async {
    final expected = _normalizeEmail(email);
    if (expected == null || _ownerEmail == expected) return false;
    final dropped = _ownerEmail != null ||
        _categoriesLoaded ||
        _recentsLoaded ||
        _membershipKnown;
    if (dropped) _resetMemory();
    _ownerEmail = expected;
    await warmFromDisk(currentEmail: expected);
    return dropped;
  }

  List<QuickLogCategory> _categories = const [];
  bool _categoriesLoaded = false;
  List<QuickLogEntry> _recentSuggestions = const [];
  bool _recentsLoaded = false;
  int _todayCount = 0;

  /// Local `yyyy-MM-dd` the cached [_todayCount] was computed for.
  String? _countDate;
  bool _isUnlimited = false;
  bool _isAdmin = false;
  bool _membershipKnown = false;
  DateTime? _membershipVerifiedAt;
  DateTime? _fetchedAt;

  /// Only a recent, actually answered membership check bound to the
  /// signed-in owner. Logging a new entry does not renew membership.
  bool? verifiedMembershipFor(String owner, {DateTime? now}) {
    final email = _normalizeEmail(owner);
    final verifiedAt = _membershipVerifiedAt;
    if (email == null || email != _ownerEmail || !_membershipKnown ||
        verifiedAt == null) {
      return null;
    }
    final age = (now ?? DateTime.now()).difference(verifiedAt);
    if (age.isNegative || age >= const Duration(minutes: 5)) return null;
    return _isUnlimited || _isAdmin;
  }

  /// Synchronous first-frame snapshot for `QuickLogScreen.initState`.
  ///
  /// A section with its loaded flag false means "no cache" — the
  /// caller shows its skeleton. Loaded-but-empty values mean "loaded,
  /// honestly empty" — the caller shows its honest empty state.
  /// Membership with [QuickLogCacheSnapshot.membershipKnown] false
  /// means the gate state is unknown — the caller shows a skeleton,
  /// never a guessed gate (never flashes "Standard Access" at a
  /// member, or the AI tray at a non-member).
  QuickLogCacheSnapshot get snapshot {
    final today = _dayString(DateTime.now());
    final countFresh = _countDate != null && _countDate == today;
    return QuickLogCacheSnapshot(
      categories: _categoriesLoaded ? _categories : const [],
      categoriesLoaded: _categoriesLoaded,
      recentSuggestions: _recentsLoaded ? _recentSuggestions : const [],
      recentsLoaded: _recentsLoaded,
      todayCount: countFresh ? _todayCount : 0,
      todayCountLoaded: countFresh,
      isUnlimited: _isUnlimited,
      isAdmin: _isAdmin,
      membershipKnown: _membershipKnown,
      ownerEmail: _ownerEmail,
    );
  }

  /// Wipes memory and the departing account's blob (logout / session
  /// expiry / account deletion). Other accounts' blobs are not touched.
  /// Never throws.
  Future<void> clear() async {
    final departing = _ownerEmail;
    _resetMemory();
    await _scoped.deleteForSignOut(departing);
  }

  /// Stores one completed Quick Log load. Returns true when the
  /// in-memory snapshot changed (kept for parity with HomeDataCache;
  /// the screen's atomic setState already ran with the same values).
  bool applyLoad({
    required List<QuickLogCategory> categories,
    required List<QuickLogEntry> recentSuggestions,
    required int todayCount,
    required bool isUnlimited,
    required bool isAdmin,
    DateTime? now,
    String? ownerEmail,
  }) {
    final at = now ?? DateTime.now();
    final newOwner = _normalizeEmail(ownerEmail);
    final changed = !_categoriesLoaded ||
        !_listEqual(_categories, categories, (c) => c.toSyncJson()) ||
        !_recentsLoaded ||
        !_listEqual(
            _recentSuggestions, recentSuggestions, _entryJson) ||
        _countDate != _dayString(at) ||
        _todayCount != todayCount ||
        !_membershipKnown ||
        _isUnlimited != isUnlimited ||
        _isAdmin != isAdmin ||
        (newOwner != null && newOwner != _ownerEmail);
    bindToAccount(newOwner);
    _categories = categories;
    _categoriesLoaded = true;
    _recentSuggestions = recentSuggestions;
    _recentsLoaded = true;
    _todayCount = todayCount;
    _countDate = _dayString(at);
    _isUnlimited = isUnlimited;
    _isAdmin = isAdmin;
    _membershipKnown = true;
    _membershipVerifiedAt = newOwner == null ? null : at;
    _fetchedAt = at;
    return changed;
  }

  /// Stores a partial update after a local mutation the screen already
  /// knows the outcome of (save / repeat-from-recent): today's count
  /// (and recents, when the caller recomputed them) update in place so
  /// the next open seeds the fresh numbers, not the pre-mutation ones.
  void applyCounts({
    required int todayCount,
    List<QuickLogEntry>? recentSuggestions,
    DateTime? now,
  }) {
    _todayCount = todayCount;
    _countDate = _dayString(now ?? DateTime.now());
    if (recentSuggestions != null) {
      _recentSuggestions = recentSuggestions;
      _recentsLoaded = true;
    }
    _fetchedAt = now ?? DateTime.now();
  }

  /// Persists the current memory state to disk. No-op when nothing
  /// has ever loaded. Never throws — storage failures keep the memory
  /// cache and are silently dropped.
  Future<void> persist() async {
    if (!_categoriesLoaded && !_recentsLoaded && !_membershipKnown) {
      return;
    }
    final owner = _ownerEmail;
    final generation = _generation;
    try {
      final payload = jsonEncode(_toJson());
      if (owner == null) {
        if (await _scoped.canWriteUnverified()) {
          await _write(storageKey, payload);
        }
        return;
      }
      await _write(storageKeyFor(owner), payload);
      if (generation == _generation &&
          _recordedActiveOwner != owner &&
          await _scoped.recordActiveOwner(owner) &&
          generation == _generation) {
        _recordedActiveOwner = owner;
      }
    } catch (_) {
      // Memory cache stays; disk just won't have this refresh.
    }
  }

  /// Cold-start warm: reads the disk blob into memory, applying the
  /// validity rules. Call once before `runApp()`. Never throws — a
  /// missing or corrupt cache starts empty.
  ///
  /// Sections already loaded in memory are left alone (warm is only
  /// meant to fill an empty cache).
  ///
  /// Account binding (Vera BLOCKING 1): when [currentEmail] (the
  /// stored session account) is known, only that account's own blob is
  /// loaded. With no account known, the last active account's is; the
  /// login-success hook enforces ownership again before any screen can
  /// mount.
  Future<void> warmFromDisk({DateTime? now, String? currentEmail}) async {
    final at = now ?? DateTime.now();
    final expected = _normalizeEmail(currentEmail);
    if (expected != null && _ownerEmail != null && _ownerEmail != expected) {
      _resetMemory();
      _ownerEmail = expected;
    }
    final generation = _generation;
    final LoadedOwnerBlob loaded;
    try {
      loaded = await _scoped.loadActive(expected ?? _ownerEmail);
    } catch (_) {
      return;
    }
    // The account changed while this read ran; its own warm decides.
    final owner = loaded.owner;
    if (generation != _generation ||
        (_ownerEmail != null && _ownerEmail != owner)) {
      return;
    }
    final map = OwnerScopedStorage.decode(loaded.value);
    if (map == null || OwnerScopedStorage.ownerOf(map) != owner) return;
    if (owner != null) _ownerEmail = owner;
    try {
      _applyDiskMap(map, at);
    } catch (_) {
      // Malformed blob (wrong types): start empty. Never crash startup.
    }
  }

  void _applyDiskMap(Map<String, dynamic> map, DateTime at) {
    final fetchedAt = DateTime.tryParse(map['fetchedAt'] as String? ?? '');
    if (fetchedAt == null) return;

    if (!_categoriesLoaded && map['categoriesLoaded'] == true) {
      _categories = _parseList(
          map['categories'], (m) => QuickLogCategory.fromJson(m));
      _categoriesLoaded = true;
    }
    if (!_recentsLoaded && map['recentsLoaded'] == true) {
      _recentSuggestions =
          _parseList(map['recents'], (m) => QuickLogEntry.fromJson(m));
      _recentsLoaded = true;
    }
    if (!_membershipKnown && map['membershipKnown'] == true) {
      _isUnlimited = map['isUnlimited'] == true;
      _isAdmin = map['isAdmin'] == true;
      _membershipKnown = true;
      final verifiedAt = map['membershipVerifiedAt'];
      _membershipVerifiedAt = verifiedAt is String ? DateTime.tryParse(verifiedAt) : null;
    }
    // Today's count is date-scoped: only a count computed today
    // (device-local) seeds the first frame.
    final countDate = map['countDate'] as String?;
    if (countDate != null && countDate == _dayString(at)) {
      _todayCount = (map['todayCount'] as num?)?.toInt() ?? 0;
      _countDate = countDate;
    }
    if (_categoriesLoaded || _recentsLoaded || _membershipKnown) {
      _fetchedAt = fetchedAt;
    }
  }

  static List<T> _parseList<T>(
      dynamic raw, T Function(Map<String, dynamic>) fromJson) {
    if (raw is! List) return <T>[];
    final out = <T>[];
    for (final item in raw) {
      if (item is Map<String, dynamic>) {
        try {
          out.add(fromJson(item));
        } catch (_) {
          // Skip malformed rows — never fail the whole cache.
        }
      }
    }
    return out;
  }

  Map<String, dynamic> _toJson() => {
        'ownerEmail': _ownerEmail,
        if (_ownerEmail == null) unverifiedOwnerField: true,
        'fetchedAt': _fetchedAt?.toIso8601String(),
        'categoriesLoaded': _categoriesLoaded,
        'categories': _categories.map((c) => c.toSyncJson()).toList(),
        'recentsLoaded': _recentsLoaded,
        // Entry rows round-trip through _entryJson/fromJson. (Not
        // toSyncJson: that stamps a fresh updatedAt on every call,
        // which would defeat the equality check in applyLoad.)
        'recents': _recentSuggestions.map(_entryJson).toList(),
        'todayCount': _todayCount,
        'countDate': _countDate,
        'membershipKnown': _membershipKnown,
        'isUnlimited': _isUnlimited,
        'membershipVerifiedAt': _membershipVerifiedAt?.toIso8601String(),
        'isAdmin': _isAdmin,
      };

  /// Stable serializer for a log entry (no volatile fields).
  static Map<String, dynamic> _entryJson(QuickLogEntry e) => {
        'id': e.id,
        'categoryId': e.categoryId,
        'body': e.body,
        'chips': e.chips,
        'manualText': e.manualText,
        'timestamp': e.timestamp,
      };

  static bool _listEqual<T>(
      List<T> a, List<T> b, Map<String, dynamic> Function(T) toJson) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (jsonEncode(toJson(a[i])) != jsonEncode(toJson(b[i]))) {
        return false;
      }
    }
    return true;
  }

  static String _dayString(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}

/// First-frame snapshot handed to `QuickLogScreen.initState`. See
/// [QuickLogCache.snapshot] for the loaded-flag contract.
class QuickLogCacheSnapshot {
  final List<QuickLogCategory> categories;
  final bool categoriesLoaded;
  final List<QuickLogEntry> recentSuggestions;
  final bool recentsLoaded;
  final int todayCount;
  final bool todayCountLoaded;
  final bool isUnlimited;
  final bool isAdmin;
  final bool membershipKnown;

  /// Account that owns this snapshot (normalized session email), or
  /// null when the cache was never bound to an account.
  final String? ownerEmail;

  const QuickLogCacheSnapshot({
    required this.categories,
    required this.categoriesLoaded,
    required this.recentSuggestions,
    required this.recentsLoaded,
    required this.todayCount,
    required this.todayCountLoaded,
    required this.isUnlimited,
    required this.isAdmin,
    required this.membershipKnown,
    this.ownerEmail,
  });
}
