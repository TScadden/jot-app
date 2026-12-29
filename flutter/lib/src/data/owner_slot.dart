import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:tabs_lab/src/data/encrypted_file_cache.dart' show CacheFence;

/// Marks a blob this build wrote while no account was known. Such a
/// blob can hold a departed account's late writes, so no account ever
/// adopts it. A blob with neither an owner nor this mark was left by an
/// earlier build, and the first known account adopts it.
const String unverifiedOwnerField = 'unverifiedOwner';

/// One stored value with the fence it was read or committed under. The
/// fence is null when the storage has none (plain secure storage, and
/// the plain fakes tests inject).
typedef SlotRecord = ({String? value, CacheFence? fence});

/// The storage seams of the store that owns a slot.
typedef OwnerSlotIo = ({
  Future<String?> Function(String key) read,
  Future<void> Function(String key, String value) write,
  Future<void> Function(String key) delete,
  Future<({String? value, CacheFence fence})?> Function(String key)?
  snapshotFor,
  Future<CacheFence?> Function(String key, String value, CacheFence fence)?
  writeFenced,

  /// Deletes only while the record still carries the fence, and returns
  /// the fence left behind. Null when refused or failed.
  Future<CacheFence?> Function(String key, CacheFence fence)? deleteFenced,
});

/// How an attempt to park a blob ended. After [superseded] the slot has
/// to be read again; nothing newer was overwritten.
enum _Parking { parked, superseded, failed }

/// Keeps every account's copy of a store that used to hold one blob
/// under one shared key and delete it when the account changed.
///
/// [key] is the ACTIVE slot: it holds the blob of the account that was
/// last active on this device. A cold start paints from it before the
/// session resolves, exactly as before. Every other account's blob is
/// parked, byte for byte, under a key of its own.
///
/// [claim] makes an account active. A blob in the slot that names
/// another account is parked first, and the write is read back. Only
/// then is the slot replaced by the claiming account's parked blob, or
/// emptied when it has none. If the parking cannot be confirmed the slot
/// is left alone and [unsettled] is set; the owning store must not write
/// to the slot until a later claim succeeds.
class OwnerSlot {
  OwnerSlot(this.key, this.io, {this.adoptUnowned = true});

  final String key;

  /// Read on every operation, so seams injected later take effect.
  final OwnerSlotIo Function() io;

  /// Whether an earlier build's blob without an owner goes to the first
  /// account that claims the slot. When false it is discarded.
  final bool adoptUnowned;

  /// The slot may still hold another account's only copy.
  bool unsettled = false;

  /// The slot holds nothing worth keeping, so the next account to be
  /// bound may have a parked blob that has not been brought back yet.
  bool disposable = false;

  Future<void>? _tail;

  void debugReset() {
    unsettled = false;
    disposable = false;
    _tail = null;
    _mutations.remove(key);
  }

  /// For the owning store's test hook that swaps its storage: an
  /// operation still waiting on the old storage (parked in an earlier
  /// test's fake clock) must not hold up the new one.
  void debugStorageReplaced() {
    _tail = null;
    _mutations.remove(key);
  }

  static String? normalize(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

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
    return raw is String ? normalize(raw) : null;
  }

  /// Where [owner]'s blob waits while another account is active. The
  /// address is hashed so it never appears in a key.
  static String parkedKey(String key, String owner) =>
      '${key}_owner_${sha256.convert(utf8.encode(owner.trim().toLowerCase()))}';

  /// Makes [owner] the active account and returns its record (a null
  /// value when it has none). Returns null when the slot could not be
  /// settled; nothing was lost and the claim can be repeated.
  ///
  /// [known] is the slot's content when the caller has just read it.
  Future<SlotRecord?> claim(String owner, {SlotRecord? known}) =>
      _serial(() async {
        SlotRecord? record;
        try {
          record = await _claim(owner, known);
        } catch (_) {
          // An unreadable record is unknown, never absent.
        }
        unsettled = record == null;
        if (record != null) disposable = false;
        return record;
      });

  Future<SlotRecord?> _claim(String owner, SlotRecord? known) async {
    // A fenced replace is refused when another engine committed after
    // our read. Reading again picks up what it wrote.
    for (var attempt = 0; attempt < 3; attempt++) {
      final slot = attempt == 0 && known != null ? known : await _load(key);
      final raw = slot.value;
      final blob = decode(raw);
      final holder = ownerOf(blob);
      if (blob != null) {
        if (holder == owner) return slot;
        if (holder != null) {
          final outcome = await _park(holder, slot);
          if (outcome == _Parking.failed) return null;
          if (outcome == _Parking.superseded) continue;
        } else if (adoptUnowned && blob[unverifiedOwnerField] != true) {
          final adopted = await _stamp(owner, blob, slot);
          if (adopted == null) continue;
          return adopted;
        }
      }
      final parked = await _load(parkedKey(key, owner));
      final next = ownerOf(decode(parked.value)) == owner ? parked.value : null;
      if (next == null && (raw == null || raw.isEmpty)) {
        return (value: null, fence: slot.fence);
      }
      final replaced = await _replace(next, slot);
      if (replaced == null) continue;
      if (next != null) await _discardParked(owner, parked.fence);
      return replaced;
    }
    return null;
  }

  /// Sign-out: deletes [departing]'s data and nobody else's. Another
  /// account's blob found in the slot is parked for it first.
  ///
  /// Always verify, even if the caller believes it owns the active slot.
  /// Never retry against a different record during sign-out. That record
  /// may already belong to the next session.
  Future<void> release(String? departing, {bool verify = false}) {
    disposable = true;
    return _serial(() async {
      var emptied = false;
      try {
        final slot = await _load(key);
        emptied = await _emptyFor(departing, slot);
      } catch (_) {
        // Unknown state cannot authorize deletion.
      }
      if (departing != null) {
        await _deleteQuietly(parkedKey(key, departing));
      }
      unsettled = !emptied;
      disposable = emptied;
    });
  }

  Future<bool> _emptyFor(String? departing, SlotRecord slot) async {
    final holder = ownerOf(decode(slot.value));
    if (departing != null &&
        holder != null &&
        holder != departing &&
        await _park(holder, slot) != _Parking.parked) {
      return false;
    }
    if (slot.value == null && slot.fence == null) return true;
    final fence = slot.fence;
    final seams = io();
    if (fence == null) return _deleteMatching(slot.value);
    final remove = seams.deleteFenced;
    if (remove != null) return await remove(key, fence) != null;
    return await seams.writeFenced?.call(key, '', fence) != null;
  }

  // Plain storage has one writer isolate. Serialize the comparison and
  // delete with all its active writes, including ordinary store saves.
  static final _mutations = <String, Future<void>>{};

  Future<T> _exclusive<T>(Future<T> Function() op) {
    final prior = _mutations[key];
    final result = prior == null ? op() : prior.then((_) => op());
    late final Future<void> tail;
    tail = result.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_mutations[key], tail)) _mutations.remove(key);
    });
    _mutations[key] = tail;
    return result;
  }

  Future<void> writeActive(String value) =>
      _exclusive(() => io().write(key, value));

  Future<bool> _deleteMatching(String? expected) => _exclusive(() async {
    final seams = io();
    if (await seams.read(key) != expected) return false;
    await seams.delete(key);
    return await seams.read(key) == null;
  });

  /// Account deletion: removes [owner]'s parked copy, if any, and
  /// reports whether it is gone.
  Future<bool> forget(String owner) => _serial(() async {
    final parked = parkedKey(key, owner);
    try {
      final before = (await _load(parked)).value;
      if (before == null || before.isEmpty) return true;
      await _deleteQuietly(parked);
      final after = (await _load(parked)).value;
      return after == null || after.isEmpty;
    } catch (_) {
      return false;
    }
  });

  /// Reads one record. Throws when the disk state is unknown.
  Future<SlotRecord> _load(String at) async {
    final seams = io();
    final snapshotFor = seams.snapshotFor;
    if (snapshotFor == null) return (value: await seams.read(at), fence: null);
    final snap = await snapshotFor(at);
    if (snap == null) throw StateError('storage state unavailable');
    return (value: snap.value, fence: snap.fence);
  }

  /// Copies [slot], [holder]'s blob as the caller read it from the slot,
  /// to [holder]'s parked key.
  ///
  /// The caller's read can be out of date: another engine may since have
  /// saved more for [holder] and parked that. So the order here matters.
  /// The parked record's fence is taken first, then the slot must still
  /// carry the caller's fence, and only then is the parked key written,
  /// under the fence taken first. A newer copy parked before that fence
  /// was taken had to move the slot, which the check sees; one parked
  /// after it refuses the write.
  ///
  /// Storage without fences belongs to one engine, and gets a plain
  /// write.
  Future<_Parking> _park(String holder, SlotRecord slot) async {
    final at = parkedKey(key, holder);
    final raw = slot.value!;
    try {
      final fence = slot.fence;
      if (fence == null) {
        return await _exclusive(() async {
          if (await io().read(key) != raw) return _Parking.superseded;
          await io().write(at, raw);
          return (await _load(at)).value == raw
              ? _Parking.parked
              : _Parking.failed;
        });
      }
      final parkedFence = (await _load(at)).fence;
      if (await _load(key) != slot) return _Parking.superseded;
      final writeFenced = io().writeFenced;
      if (writeFenced != null && parkedFence != null) {
        // Refused and failed look the same here; the caller's few
        // retries tell them apart.
        if (await writeFenced(at, raw, parkedFence) == null) {
          return _Parking.superseded;
        }
      } else {
        await io().write(at, raw);
      }
      return (await _load(at)).value == raw
          ? _Parking.parked
          : _Parking.superseded;
    } catch (_) {
      return _Parking.failed;
    }
  }

  /// Removes [owner]'s parked copy once it is back in the slot. With
  /// fences, only the copy that was read: another engine may already
  /// have switched again and parked a newer one there. A copy left
  /// behind is harmless, since the slot wins and the next parking
  /// replaces it.
  Future<void> _discardParked(String owner, CacheFence? fence) async {
    final at = parkedKey(key, owner);
    if (fence == null) return _deleteQuietly(at);
    try {
      await io().deleteFenced?.call(at, fence);
    } catch (_) {}
  }

  /// Records [owner] on an ownerless blob, so no later account can
  /// adopt it too. Null when the write did not land, because it failed
  /// or because another engine changed the slot.
  Future<SlotRecord?> _stamp(
    String owner,
    Map<String, dynamic> blob,
    SlotRecord slot,
  ) async {
    final value = jsonEncode({...blob, 'ownerEmail': owner});
    final writeFenced = io().writeFenced;
    final fence = slot.fence;
    if (writeFenced != null && fence != null) {
      final committed = await writeFenced(key, value, fence);
      if (committed == null) return null;
      final saved = await _load(key);
      return saved.value == value && saved.fence == committed ? saved : null;
    }
    // Read back, because a write can fail without throwing
    // (EncryptedFileCache.write). One that throws ends the claim
    // unsettled as well.
    return _writeMatching(slot.value, value);
  }

  /// Puts [next] in the slot, or empties it. Null when it did not land.
  Future<SlotRecord?> _replace(String? next, SlotRecord slot) async {
    final fence = slot.fence;
    final writeFenced = io().writeFenced;
    if (writeFenced != null && fence != null) {
      // Emptying goes through a fenced empty write, so it is refused
      // when a commit landed since our read.
      final committed = await writeFenced(key, next ?? '', fence);
      if (committed == null) return null;
      if (next != null) {
        final saved = await _load(key);
        return saved.value == next && saved.fence == committed ? saved : null;
      }
      // The delete is conditional too: a commit landing after the empty
      // write refuses it, and the claim then reads what landed. Storage
      // that cannot delete conditionally keeps the empty record, which
      // every reader treats as missing.
      final deleteFenced = io().deleteFenced;
      if (deleteFenced == null) return (value: null, fence: committed);
      final deleted = await deleteFenced(key, committed);
      return deleted == null ? null : (value: null, fence: deleted);
    }
    if (next == null) {
      if (!await _deleteMatching(slot.value)) return null;
      return (value: null, fence: null);
    }
    return _writeMatching(slot.value, next);
  }

  Future<SlotRecord?> _writeMatching(String? expected, String value) =>
      _exclusive(() async {
        final seams = io();
        if (await seams.read(key) != expected) return null;
        await seams.write(key, value);
        return await seams.read(key) == value
            ? (value: value, fence: null)
            : null;
      });

  Future<void> _deleteQuietly(String at) async {
    try {
      await io().delete(at);
    } catch (_) {}
  }

  /// Runs slot changes one at a time. An idle slot starts at once, and a
  /// finished tail is dropped rather than kept (see
  /// HealthHistoryStore._chainDisk for why that matters across zones).
  Future<T> _serial<T>(Future<T> Function() op) {
    final prior = _tail;
    final result = prior == null ? op() : prior.then((_) => op());
    late final Future<void> tail;
    tail = result.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      if (identical(_tail, tail)) _tail = null;
    });
    _tail = tail;
    return result;
  }
}
