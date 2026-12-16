import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:tabs_lab/src/data/cosmetics.dart';
import 'package:tabs_lab/src/data/crash_reporting.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/session_store.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

/// Gem Store cosmetics client state (Nov 27, 2026).
///
/// Mirrors the chest/gem service idiom: server state is the only
/// truth, network seams are typedefs so tests inject fakes, and
/// the production bindings are [TabsBackend] methods.
///
/// Discipline (Otto's contract):
/// - State arrives in the profile sync payload (`cosmetics`) and
///   in purchase/equip responses; [adoptCosmetics] is the single
///   adoption point.
/// - Cold-start hydration (Nov 29, 2026; v2 binding Dec 13, 2026):
///   every adoption is also mirrored to a local, account-bound disk
///   blob, and [hydrateFromDisk] seeds the service from that blob
///   during app init — before Home's first frame, with zero network
///   calls — so the equipped look paints immediately instead of
///   flashing the defaults until a pull lands. v2 binds the blob to
///   the server account ID as primary, keeping email as the legacy
///   fallback for blobs written by older builds (so an email change
///   on the same account never wipes, and a missing ID claim on an
///   ID-bound blob resolves deferred via [_accountIdReader]).
///   Hydration never overrides a server payload: adoptions stay
///   authoritative, and the Home app-open refresh now fires
///   independently of the gems settle chain (see home_screen.dart).
/// - purchase() is NEVER optimistic: ownership/balance change
///   only when the server answers. Each user purchase ATTEMPT
///   gets ONE idempotency key ([newPurchaseAttempt]); a retry of
///   the same attempt reuses the key, so Juno §9's "Try again"
///   can never double-charge — and a retry whose original request
///   actually committed server-side replays into the granted
///   state. A NEW attempt (a later, separate tap after the
///   failure UI was dismissed) mints a fresh key.
/// - The balance always comes from server responses: a purchase
///   response's balance is adopted into [GemService] via
///   [GemService.adoptServerBalance] (the one balance source the
///   pill, the sheet and the store all read).
/// - equip() MAY be optimistic: the equipped selection flips
///   immediately and rolls back if the server call fails (the
///   caller then shows Juno §9's equip failure copy). A
///   successful response's cosmetics are adopted as truth.
/// - Buying equips (Juno §4 #25 / §8): after a verified purchase
///   the purchased item is equipped. The purchase response's
///   cosmetics are adopted first; if they don't already show the
///   item equipped, an equip call follows — the server remains
///   the authority either way.
typedef StorePurchaseCall =
    Future<({int? statusCode, Map<String, dynamic>? body})> Function(
      String itemId,
      String idempotencyKey,
    );
typedef StoreEquipCall =
    Future<({int? statusCode, Map<String, dynamic>? body})> Function(
      String slot,
      String? itemId,
    );
typedef StoreProfilePull = Future<Map<String, dynamic>?> Function();

enum StorePurchaseStatus {
  success,

  /// The server says the item is already owned (409
  /// already_owned — e.g. bought on another device, or an
  /// earlier attempt under a different key committed). The
  /// carried cosmetics/balance were adopted; no debit happened
  /// on this call, so no purchase-success copy fires — the
  /// caller just re-renders from the adopted state.
  alreadyOwned,
  insufficient,
  failed,
}

class StorePurchaseResult {
  final StorePurchaseStatus status;

  /// The server balance after the attempt, when one was carried.
  final int? balance;

  const StorePurchaseResult({required this.status, this.balance});
}

class CosmeticsService extends ChangeNotifier {
  /// Disk key for the locally persisted cosmetics blob (the
  /// cold-start hydration source — see [hydrateFromDisk]).
  static const String storageKey = 'cosmetics_v1';

  /// Shipped-binary marker + persisted-blob source tag (Bandit
  /// cosmetics cold-start fix, Nov 29, 2026; v2 binds the blob to
  /// the server account ID, Dec 13, 2026): written into every
  /// persisted blob by [_persist], so the hydration code path is
  /// identifiable in the shipped AAB's libapp.so strings.
  static const String hydrationSourceTag =
      'cosmetics-hydration-v2-account-id-blob';

  CosmeticsService({
    StorePurchaseCall? purchase,
    StoreEquipCall? equip,
    StoreProfilePull? pullProfile,
    TabsBackend? backend,
    String Function()? keyGen,
    Future<String?> Function()? accountIdReader,
  }) : _purchaseCall = purchase ?? _backendPurchase(backend ?? TabsBackend()),
       _equipCall = equip ?? _backendEquip(backend ?? TabsBackend()),
       _pullProfile = pullProfile ?? _backendPull(backend ?? TabsBackend()),
       _keyGen = keyGen ?? _defaultKeyGen(),
       _accountIdReader = accountIdReader ?? _defaultAccountIdReader;

  CosmeticsService._singleton() : this();

  static final CosmeticsService instance = CosmeticsService._singleton();

  // HomeDataCache-style injectable storage: unit tests pass
  // in-memory fakes so no test touches platform channels.
  Future<String?> Function(String key) _read =
      (key) => const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write =
      (key, value) =>
          const FlutterSecureStorage().write(key: key, value: value);
  Future<void> Function(String key) _delete =
      (key) => const FlutterSecureStorage().delete(key: key);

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

  static String Function() _defaultKeyGen() {
    var counter = 0;
    return () =>
        'store-purchase-${DateTime.now().microsecondsSinceEpoch}-${counter++}';
  }

  static StorePurchaseCall _backendPurchase(TabsBackend backend) =>
      (itemId, key) => backend.purchaseStoreItem(
        itemId: itemId,
        idempotencyKey: key,
      );

  static StoreEquipCall _backendEquip(TabsBackend backend) =>
      (slot, itemId) => backend.equipStoreItem(slot: slot, itemId: itemId);

  static StoreProfilePull _backendPull(TabsBackend backend) =>
      () => backend.fetchSyncPull();

  static Future<String?> _defaultAccountIdReader() async {
    try {
      return await SessionStore().readUserId();
    } catch (_) {
      return null;
    }
  }

  final StorePurchaseCall _purchaseCall;
  final StoreEquipCall _equipCall;
  final StoreProfilePull _pullProfile;
  final String Function() _keyGen;
  final Future<String?> Function() _accountIdReader;

  CosmeticsState _state = CosmeticsState.defaults;
  bool _loaded = false;

  // ── Cold-start hydration (Nov 29, 2026) ─────────────────────
  // The cosmetics half of the locally persisted profile: every
  // server adoption is mirrored to disk (see [_persist]) so the
  // NEXT cold start can seed the equipped look from the blob
  // before Home's first frame — the same account-bound,
  // encrypted-at-rest pattern as GemService / StreakStore. The
  // blob's cosmetics originate from the profile sync payload
  // (the payload that also carries e.g. the manual BP logs);
  // the server stays authoritative — hydration only fills the
  // pre-payload window and any server payload landing later
  // overrides it through the unchanged adoption paths.
  bool _diskLoaded = false;
  String? _ownerEmail;
  String? _claimedOwner;
  String? _ownerAccountId;
  String? _claimedAccountId;

  static String? _normalizeEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  static String? _normalizeAccountId(String? accountId) {
    final id = accountId?.trim();
    return (id == null || id.isEmpty) ? null : id;
  }

  /// Known account IDs take precedence over email changes. An email
  /// claim without an ID requires a matching email to keep a bound look.
  bool get _ownerMismatch {
    if (_ownerAccountId != null && _claimedAccountId != null) {
      return _ownerAccountId != _claimedAccountId;
    }
    return _claimedOwner != null &&
        (_ownerEmail != null || _ownerAccountId != null) &&
        _ownerEmail != _claimedOwner;
  }

  /// In-flight purchase attempts by item id → their idempotency
  /// key. An entry lives from the attempt's first request until
  /// the attempt resolves (success, or the caller abandons it via
  /// [abandonPurchaseAttempt] — the failure UI's "Later").
  final Map<String, String> _attemptKeys = {};

  CosmeticsState get state => _state;
  BanditSelection get equipped => _state.equipped;

  /// True once any server payload (profile pull or a purchase /
  /// equip response) has landed. The store's load-failure state
  /// (Juno §9 #47) keys off this: no payload yet + a failed pull
  /// = the ruled error, never an empty-looking store.
  bool get loaded => _loaded;

  bool owns(CosmeticItem item) => _state.ownsItem(item);
  bool isEquipped(CosmeticItem item) => _state.isEquipped(item);

  /// The single adoption point for server cosmetics payloads
  /// (profile sync, purchase responses, equip responses).
  void adoptCosmetics(Object? raw) {
    if (raw == null) return;
    _state = CosmeticsState.fromPayload(raw);
    _loaded = true;
    notifyListeners();
    // Mirror the adopted look into the local hydration blob so
    // the next cold start paints it without a network wait.
    unawaited(_persist());
  }

  // ── Local persistence + startup hydration ───────────────────

  /// Loads the persisted blob into memory exactly once. Seeds
  /// the equipped look ONLY when no server payload has landed
  /// yet ([_loaded] false) — a payload that already arrived this
  /// session is never overwritten by the older disk image.
  /// Hydration deliberately does NOT set [_loaded]: that flag
  /// means "a server payload landed" (the store's load-failure
  /// state keys off it), and a disk seed is not one.
  ///
  /// Fail-soft by construction (never throws): a storage READ
  /// failure is neither an empty disk nor a corrupt blob (the
  /// C-04 doctrine) — it leaves [_diskLoaded] false so the next
  /// call retries, and leaves state and owner bindings untouched.
  ///
  /// Owner verification (v2, Dec 13, 2026): reads both
  /// `ownerEmail` and `ownerAccountId`. When an ID-bound blob is
  /// loaded before an ID claim has arrived, resolves the persisted
  /// session account ID once via [_accountIdReader] (fail-soft).
  /// An unbound blob (both stamps null) is claimable and restamped
  /// rather than deleted; a mismatched blob is dropped
  /// (memory seed skipped, disk deleted, recovery refresh queued);
  /// an ID-bound blob without a resolved session ID stays on disk
  /// without seeding when the emails do not establish a mismatch.
  Future<void> ensureDiskLoaded() async {
    if (_diskLoaded) return;
    final String? raw;
    try {
      raw = await _read(storageKey);
    } catch (_) {
      return;
    }
    if (_diskLoaded) return;
    try {
      final decoded = raw == null || raw.isEmpty ? null : jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        _diskLoaded = true;
        return;
      }
      final owner = decoded['ownerEmail'];
      final ownerId = decoded['ownerAccountId'];
      final diskEmail = owner is String ? _normalizeEmail(owner) : null;
      final diskId = ownerId is String ? _normalizeAccountId(ownerId) : null;
      if (diskId != null && _claimedAccountId == null) {
        final claimEmail = _claimedOwner;
        String? storedId;
        try {
          storedId = _normalizeAccountId(await _accountIdReader());
        } catch (_) {
          // Fail-soft: leave _claimedAccountId null.
        }
        if (_diskLoaded) return;
        if (_claimedOwner == claimEmail) _claimedAccountId ??= storedId;
        // With no comparable identity, wait for a later claim before
        // painting the blob or using its ID for a new write.
        if (_claimedAccountId == null &&
            (_claimedOwner == null ||
                diskEmail == null ||
                diskEmail == _claimedOwner)) {
          return;
        }
      }
      _diskLoaded = true;
      _ownerEmail = diskEmail;
      _ownerAccountId = diskId;
      if (_ownerEmail == null && _ownerAccountId == null) {
        if (!_loaded) {
          final cosmetics = decoded['cosmetics'];
          if (cosmetics != null) {
            _state = CosmeticsState.fromPayload(cosmetics);
            notifyListeners();
          }
        }
        if (_claimedOwner != null) _ownerEmail = _claimedOwner;
        if (_claimedAccountId != null) _ownerAccountId = _claimedAccountId;
        if (_claimedOwner != null || _claimedAccountId != null) {
          unawaited(_persist());
        }
        return;
      }
      if (_ownerMismatch) {
        _ownerEmail = _claimedOwner;
        _ownerAccountId = _claimedAccountId;
        unawaited(_deleteQuietly());
        _onOwnerWipe();
        return;
      }
      var restamp = false;
      if (_ownerAccountId == null && _claimedAccountId != null) {
        _ownerAccountId = _claimedAccountId;
        restamp = true;
      }
      if (_ownerAccountId != null &&
          _claimedAccountId != null &&
          _ownerAccountId == _claimedAccountId &&
          _claimedOwner != null &&
          _ownerEmail != _claimedOwner) {
        _ownerEmail = _claimedOwner;
        restamp = true;
      }
      if (!_loaded) {
        final cosmetics = decoded['cosmetics'];
        if (cosmetics != null) {
          _state = CosmeticsState.fromPayload(cosmetics);
          notifyListeners();
        }
      }
      if (restamp) {
        unawaited(_persist());
      }
    } catch (_) {
      // A corrupt blob starts from defaults; the next server
      // adoption rewrites it. Never wedge startup on it.
      _diskLoaded = true;
    }
  }

  Future<void> _deleteQuietly() async {
    try {
      await _delete(storageKey);
    } catch (_) {}
  }

  void _onOwnerWipe() {
    if (_loaded) return;
    unawaited(refreshFromProfile());
  }

  /// Startup hydration entry (called from `main()`'s bootstrap
  /// alongside the other account-bound cache warms, BEFORE the
  /// first frame): binds the blob to the stored session account
  /// (account ID primary, email fallback) and seeds the equipped
  /// look from disk. Zero network calls unless a foreign blob is
  /// wiped. Never throws — any failure leaves the defaults
  /// standing and startup proceeds identically.
  Future<void> hydrateFromDisk({
    String? currentEmail,
    String? currentAccountId,
  }) async {
    try {
      final expectedEmail = _normalizeEmail(currentEmail);
      final expectedId = _normalizeAccountId(currentAccountId);
      if (expectedEmail != null || expectedId != null) {
        _claimOwner(expectedEmail, expectedId);
      }
      await ensureDiskLoaded();
    } catch (_) {
      // Hydration is a paint optimization only; defaults stand.
    }
  }

  /// Account binding (GemService / StreakStore parity): called
  /// from the login funnel and the cold-start restore claim with
  /// the current session email (and optional account ID). The
  /// claim + any in-memory wipe happen synchronously, before the
  /// first await. When both [email] and [accountId] normalize to
  /// null (no session), never drops anything. Never throws.
  Future<void> clearIfOwnerMismatch(String? email, {String? accountId}) async {
    final expectedEmail = _normalizeEmail(email);
    final expectedId = _normalizeAccountId(accountId);
    if (expectedEmail == null && expectedId == null) return;
    _claimOwner(expectedEmail, expectedId);
    await ensureDiskLoaded();
  }

  void _claimOwner(String? email, String? accountId) {
    final previousId = _ownerAccountId ?? _claimedAccountId;
    // An email-only claim for another session cannot reuse the old ID.
    if (accountId != null || (email != null && email != _claimedOwner)) {
      _claimedAccountId = accountId;
    }
    if (email != null ||
        (accountId != null && accountId != previousId)) {
      _claimedOwner = email;
    }
    final mismatch = _ownerMismatch;
    if (mismatch || email != null) _ownerEmail = _claimedOwner;
    if (mismatch || accountId != null) _ownerAccountId = _claimedAccountId;
    if (!mismatch) return;

    _state = CosmeticsState.defaults;
    _loaded = false;
    unawaited(_deleteQuietly());
    notifyListeners();
    _onOwnerWipe();
  }

  /// Persists the current state as the hydration blob. Gated on
  /// a completed disk load (the C-02b warm gate): the ensured
  /// load runs first so a partial in-memory image can never
  /// overwrite an unread blob — and so the write is stamped with
  /// the blob's true owner. Skips the write entirely when neither
  /// an owner email nor account ID is known (never writes an
  /// ownerless blob). Never throws; a failed write keeps the
  /// in-memory state and the next adoption retries.
  Future<void> _persist() async {
    try {
      await ensureDiskLoaded();
      if (!_diskLoaded) return;
      final ownerEmail = _ownerEmail ?? _claimedOwner;
      final ownerId = _ownerAccountId ?? _claimedAccountId;
      if (ownerEmail == null && ownerId == null) return;
      await _write(
        storageKey,
        jsonEncode({
          'ownerAccountId': ownerId,
          'ownerEmail': ownerEmail,
          'source': hydrationSourceTag,
          'cosmetics': _state.toPayload(),
        }),
      );
    } catch (_) {
      // In-memory state survives; disk just won't have this one.
    }
  }

  /// Adopt the cosmetics carried by a full profile payload (the
  /// sync pull body or its `profile` map).
  void adoptFromProfilePayload(Map<String, dynamic>? payload) {
    if (payload == null) return;
    final profile = payload['profile'];
    final source = profile is Map<String, dynamic> ? profile : payload;
    if (source.containsKey('cosmetics')) {
      adoptCosmetics(source['cosmetics']);
    }
  }

  /// Pull the profile and adopt its cosmetics. Returns true when
  /// a payload landed (the store's load gate). Never throws.
  Future<bool> refreshFromProfile() async {
    try {
      final body = await _pullProfile();
      if (body == null) return false;
      adoptFromProfilePayload(body);
      return _loaded;
    } catch (e, s) {
      CrashReporting.captureError(
        e,
        stackTrace: s,
        staticMessage: 'cosmetics profile refresh failed',
      );
      return false;
    }
  }

  /// Start (or continue) the purchase attempt for [itemId]:
  /// returns the attempt's idempotency key, minting one only when
  /// no attempt for this item is in flight. Retries of the same
  /// attempt MUST go through here so they reuse the key.
  String purchaseAttemptKey(String itemId) =>
      _attemptKeys.putIfAbsent(itemId, _keyGen);

  /// End the attempt for [itemId] without a purchase (the
  /// failure UI's "Later", or a resolved success): the next
  /// purchase of this item is a new attempt with a fresh key.
  void abandonPurchaseAttempt(String itemId) => _attemptKeys.remove(itemId);

  @visibleForTesting
  String? debugAttemptKey(String itemId) => _attemptKeys[itemId];

  /// Buy [item] with gems. NOT optimistic: state changes only
  /// from the server's answer. On success the response cosmetics
  /// + balance are adopted and the item is equipped (Juno §8 —
  /// via the response itself when the server equips on purchase,
  /// otherwise via a follow-up equip call).
  ///
  /// As-built server outcomes (Mason, jot-server PR #78 —
  /// SERVER-REPORT.md): 200 `{balance, cosmetics,
  /// alreadyPurchased}` (a replayed key returns the recorded
  /// result — the same success path); 400 `insufficient_gems`
  /// `{balance, cosmetics}` → [StorePurchaseStatus.insufficient]
  /// (NOTE: 400 here, unlike the freeze spend's 409); 409
  /// `already_owned` `{balance, cosmetics}` →
  /// [StorePurchaseStatus.alreadyOwned]; 404 `item_not_found`,
  /// 400 `invalid_request` and 500 → [StorePurchaseStatus.failed]
  /// with the attempt key KEPT so the failure UI's "Try again"
  /// retries the same attempt.
  Future<StorePurchaseResult> purchase(CosmeticItem item) async {
    final key = purchaseAttemptKey(item.id);
    ({int? statusCode, Map<String, dynamic>? body}) r;
    try {
      r = await _purchaseCall(item.id, key);
    } catch (e, s) {
      CrashReporting.captureError(
        e,
        stackTrace: s,
        staticMessage: 'store purchase request failed',
      );
      return const StorePurchaseResult(status: StorePurchaseStatus.failed);
    }
    final body = r.body;
    int? balance;
    if (body != null) {
      final b = body['balance'] ?? body['gemBalance'] ?? body['gem_balance'];
      if (b is int) balance = b;
      if (body.containsKey('cosmetics')) adoptCosmetics(body['cosmetics']);
    }
    if (balance != null) GemService.instance.adoptServerBalance(balance);
    if (r.statusCode == 200 && body != null) {
      _attemptKeys.remove(item.id);
      // Buy & Equip (Juno §4 #25, §8): the response cosmetics
      // usually already equip the item; equip explicitly when
      // they don't.
      if (!_state.isEquipped(item)) {
        await equip(item.slot, item);
      }
      return StorePurchaseResult(
        status: StorePurchaseStatus.success,
        balance: balance,
      );
    }
    if (body != null && body['error'] == 'insufficient_gems') {
      _attemptKeys.remove(item.id);
      return StorePurchaseResult(
        status: StorePurchaseStatus.insufficient,
        balance: balance,
      );
    }
    if (body != null && body['error'] == 'already_owned') {
      _attemptKeys.remove(item.id);
      // Owned is owned: complete the Buy & Equip intent from the
      // adopted state, but report alreadyOwned so no purchase
      // success copy fires for a debit that didn't happen here.
      if (!_state.isEquipped(item)) {
        await equip(item.slot, item);
      }
      return StorePurchaseResult(
        status: StorePurchaseStatus.alreadyOwned,
        balance: balance,
      );
    }
    return StorePurchaseResult(
      status: StorePurchaseStatus.failed,
      balance: balance,
    );
  }

  /// Equip [item] in [slot] (null item = clear the slot — the
  /// shades None path). Optimistic: the selection flips now and
  /// rolls back on failure. Returns true when the server
  /// confirmed (its cosmetics, when carried, are adopted as
  /// truth); false on failure, with the pre-call state restored.
  Future<bool> equip(CosmeticSlot slot, CosmeticItem? item) async {
    final before = _state;
    _state = before.copyWith(equipped: before.equipped.withItem(item, slot));
    notifyListeners();
    ({int? statusCode, Map<String, dynamic>? body}) r;
    try {
      r = await _equipCall(slot.wireName, item?.id);
    } catch (e, s) {
      CrashReporting.captureError(
        e,
        stackTrace: s,
        staticMessage: 'store equip request failed',
      );
      _state = before;
      notifyListeners();
      return false;
    }
    if (r.statusCode == 200) {
      final body = r.body;
      if (body != null && body.containsKey('cosmetics')) {
        adoptCosmetics(body['cosmetics']);
      } else {
        // The optimistic flip stands as truth: mirror it into
        // the hydration blob like an adoption would.
        unawaited(_persist());
      }
      return true;
    }
    // Failure (as-built: 400 invalid_slot / item_not_in_slot /
    // invalid_request, 403 not_owned, 500): some error bodies
    // carry the current cosmetics — adopt them as the resync
    // truth; otherwise roll the optimistic flip back.
    final body = r.body;
    if (body != null && body.containsKey('cosmetics')) {
      adoptCosmetics(body['cosmetics']);
    } else {
      _state = before;
      notifyListeners();
    }
    return false;
  }

  @visibleForTesting
  void debugReset() {
    _state = CosmeticsState.defaults;
    _loaded = false;
    _attemptKeys.clear();
    _diskLoaded = false;
    _ownerEmail = null;
    _claimedOwner = null;
    _ownerAccountId = null;
    _claimedAccountId = null;
  }
}
