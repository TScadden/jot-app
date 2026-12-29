// The OwnerScopedStorage constructor deliberately takes public named
// parameters (read:, write:, ...) and assigns them to private fields:
// callers in other libraries cannot name a private initializing formal.
// ignore_for_file: prefer_initializing_formals
import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:tabs_lab/src/data/encrypted_file_cache.dart' show CacheFence;

/// Marks a blob written while no account was known. It separates such
/// a blob from one an earlier build left under the shared key without
/// an owner: the earlier build's blob is adopted by the first known
/// account, this one is not, because it can hold a departed account's
/// late writes.
const String unverifiedOwnerField = 'unverifiedOwner';

/// What [OwnerScopedStorage.loadActive] found.
typedef LoadedOwnerBlob = ({
  String? owner,
  String? value,
  CacheFence? fence,
  String? lastActive,
});

String? normalizeOwnerEmail(String? email) {
  final e = email?.trim().toLowerCase();
  return (e == null || e.isEmpty) ? null : e;
}

/// The key holding [owner]'s copy of the blob that used to live under
/// [sharedKey]. The address is hashed so it never appears in a key.
String ownerScopedKey(String sharedKey, String owner) {
  final normalized = owner.trim().toLowerCase();
  return '${sharedKey}_owner_${sha256.convert(utf8.encode(normalized))}';
}

/// Per-owner persistence for the stores that used to keep one blob
/// under one shared key and delete it when the account changed.
///
/// Built per operation from a store's own storage seams, so injected
/// test storage keeps working.
class OwnerScopedStorage {
  const OwnerScopedStorage({
    required this.sharedKey,
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    required Future<void> Function(String key) delete,
    Future<({String? value, CacheFence fence})?> Function(String key)?
        snapshotFor,
    Future<CacheFence?> Function(String key, String value, CacheFence fence)?
        writeFenced,
  })  : _read = read,
        _write = write,
        _delete = delete,
        _snapshotFor = snapshotFor,
        _writeFenced = writeFenced;

  final String sharedKey;
  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;
  final Future<void> Function(String key) _delete;
  final Future<({String? value, CacheFence fence})?> Function(String key)?
      _snapshotFor;
  final Future<CacheFence?> Function(
      String key, String value, CacheFence fence)? _writeFenced;

  static Map<String, dynamic>? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  static String? ownerOf(Map<String, dynamic>? blob) {
    final raw = blob?['ownerEmail'];
    return raw is String ? normalizeOwnerEmail(raw) : null;
  }

  /// Reads one record. Throws when the disk state cannot be determined,
  /// so a failed read is never mistaken for an absent record.
  Future<({String? value, CacheFence? fence})> load(String key) async {
    final snapshotFor = _snapshotFor;
    if (snapshotFor == null) return (value: await _read(key), fence: null);
    final snap = await snapshotFor(key);
    if (snap == null) throw StateError('storage state unavailable');
    return (value: snap.value, fence: snap.fence);
  }

  /// Loads [owner]'s record after settling whatever an earlier build
  /// left under the shared key. Throws on a read failure.
  Future<({String? value, CacheFence? fence})> loadForOwner(
    String owner, {
    String? Function(String existing, Map<String, dynamic> shared)? merge,
  }) async {
    final unmoved = await _settleShared(owner, merge);
    final own = await load(ownerScopedKey(sharedKey, owner));
    return unmoved == null ? own : (value: unmoved, fence: own.fence);
  }

  /// Moves the shared blob to the key of the account it belongs to: the
  /// one it records, or [owner] when it records none. The shared copy is
  /// deleted only after the move is confirmed.
  ///
  /// When that account already has a record, [merge] combines the two;
  /// with no [merge] the account's own record stands.
  ///
  /// Returns the blob to serve when it is [owner]'s but could not be
  /// moved. The shared copy then stays and the next load tries again.
  Future<String?> _settleShared(
    String owner,
    String? Function(String existing, Map<String, dynamic> shared)? merge,
  ) async {
    final shared = decode((await load(sharedKey)).value);
    // Absent or undecodable: nothing to adopt, nothing to destroy.
    if (shared == null) return null;
    final recorded = ownerOf(shared);
    if (recorded == null && shared[unverifiedOwnerField] == true) {
      await _deleteQuietly(sharedKey);
      return null;
    }
    final target = recorded ?? owner;
    final key = ownerScopedKey(sharedKey, target);
    final own = await load(key);
    final existing = own.value;
    final stamped = <String, dynamic>{...shared, 'ownerEmail': target};
    final next = existing == null || existing.isEmpty
        ? jsonEncode(stamped)
        : merge?.call(existing, stamped);
    if (next != null &&
        next != existing &&
        !await _commit(key, next, own.fence)) {
      return target == owner ? next : null;
    }
    await _deleteQuietly(sharedKey);
    return null;
  }

  Future<bool> _commit(String key, String value, CacheFence? fence) async {
    try {
      final writeFenced = _writeFenced;
      if (writeFenced != null && fence != null) {
        return await writeFenced(key, value, fence) != null;
      }
      await _write(key, value);
      return await _read(key) == value;
    } catch (_) {
      return false;
    }
  }

  /// Names the account whose record was last active, so a load with no
  /// known account finds the record the shared key used to hand it.
  String get activeOwnerKey => '${sharedKey}_active_owner';

  Future<String?> readActiveOwner() async =>
      normalizeOwnerEmail((await load(activeOwnerKey)).value);

  /// Best-effort: only loads with no known account use the record.
  Future<bool> recordActiveOwner(String owner) async {
    try {
      await _write(activeOwnerKey, owner);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Loads the record to show: [owner]'s, or with no account known the
  /// last active account's. A null `owner` in the result means the value
  /// (if any) is a shared blob nobody is known to own, left untouched.
  ///
  /// `lastActive` is the account that was active before this load.
  /// Throws when the disk state cannot be determined.
  Future<LoadedOwnerBlob> loadActive(
    String? owner, {
    String? Function(String existing, Map<String, dynamic> shared)? merge,
  }) async {
    final recorded = await readActiveOwner();
    var target = owner;
    ({String? value, CacheFence? fence})? own;
    if (target == null && recorded != null) {
      // The record only counts while that account still has data: a
      // signed-out account must not come back as the owner.
      final candidate = await loadForOwner(recorded, merge: merge);
      if (candidate.value?.isNotEmpty ?? false) {
        target = recorded;
        own = candidate;
      }
    }
    var lastActive = recorded;
    if (target == null || recorded == null) {
      // An earlier build's blob may name its own owner.
      final shared = await load(sharedKey);
      final named = ownerOf(decode(shared.value));
      lastActive ??= named;
      target ??= named;
      if (target == null) {
        return (
          owner: null,
          value: shared.value,
          fence: shared.fence,
          lastActive: lastActive,
        );
      }
    }
    own ??= await loadForOwner(target, merge: merge);
    // A record naming someone else is corrected at once, so a later load
    // with no known account cannot find the previous account. A missing
    // record is written by the store's first write.
    if (recorded != target && (recorded != null || owner == null)) {
      await recordActiveOwner(target);
    }
    return (
      owner: target,
      value: own.value,
      fence: own.fence,
      lastActive: lastActive,
    );
  }

  /// Whether a blob with no known owner may be written to the shared
  /// key: only over nothing, or over another such blob. An earlier
  /// build's blob there is still waiting for its account.
  Future<bool> canWriteUnverified() async {
    try {
      final shared = decode((await load(sharedKey)).value);
      return shared == null || shared[unverifiedOwnerField] == true;
    } catch (_) {
      return false;
    }
  }

  /// Sign-out: deletes [departing]'s record (with none known, the last
  /// active account's) and nobody else's. Returns the account cleared.
  Future<String?> deleteForSignOut(String? departing) async {
    var cleared = departing;
    if (cleared == null) {
      try {
        cleared = await readActiveOwner();
      } catch (_) {}
    }
    if (cleared != null) {
      await _deleteQuietly(ownerScopedKey(sharedKey, cleared));
    }
    await deleteSharedFor(cleared);
    await _deleteQuietly(activeOwnerKey);
    return cleared;
  }

  /// Sign-out half for the shared key: removes what an earlier build
  /// left there unless it records an account other than [departing].
  Future<void> deleteSharedFor(String? departing) async {
    if (departing != null) {
      try {
        final recorded = ownerOf(decode((await load(sharedKey)).value));
        if (recorded != null && recorded != departing) return;
      } catch (_) {
        // Unreadable at sign-out: remove it rather than leave the
        // departing account's data behind.
      }
    }
    await _deleteQuietly(sharedKey);
  }

  Future<void> _deleteQuietly(String key) async {
    try {
      await _delete(key);
    } catch (_) {}
  }
}
