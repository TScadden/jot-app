import 'dart:async';
import 'dart:convert';

/// Serializes account deletion against previously started writes. A failed
/// disk erase stays quarantined in this process instead of adopting old data.
class WorkoutDeletionBarrier {
  final Set<Future<void>> _writes = {};
  Future<bool>? _erasure;
  bool _blocked = false;

  bool get blocked => _blocked;

  Future<void> trackWrite(Future<void> Function() write) {
    final pending = Future.sync(write);
    _writes.add(pending);
    return pending.whenComplete(() {
      _writes.remove(pending);
    });
  }

  Future<bool> ready() async {
    final erasure = _erasure;
    if (erasure != null) await erasure;
    return !_blocked;
  }

  Future<bool> erase({
    required String owner,
    required String? currentOwner,
    required void Function() resetMemory,
    required Future<String?> Function() read,
    required Future<void> Function() delete,
    required Future<void> Function() writeEmpty,
  }) {
    if (_erasure != null) return _erasure!;
    if (currentOwner != null && currentOwner != owner && !_blocked) {
      return Future.value(true);
    }
    _blocked = true;
    resetMemory();
    final future = _eraseDisk(
      owner: owner,
      read: read,
      delete: delete,
      writeEmpty: writeEmpty,
    ).then((ok) {
      _blocked = !ok;
      _erasure = null;
      return ok;
    });
    _erasure = future;
    return future;
  }

  Future<bool> _eraseDisk({
    required String owner,
    required Future<String?> Function() read,
    required Future<void> Function() delete,
    required Future<void> Function() writeEmpty,
  }) async {
    // Wait for writes from the deleted account before erasing; otherwise
    // an old platform-channel callback can resurrect a removed route.
    for (final pending in _writes.toList()) {
      try {
        await pending;
      } catch (_) {}
    }
    try {
      final raw = await read();
      if (raw == null || raw.isEmpty) return true;
      Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        // An invalid blob cannot be assigned to any account.
      }
      final diskOwner = decoded is Map ? decoded['ownerEmail'] : null;
      if (diskOwner is String && diskOwner.trim().toLowerCase() != owner) {
        return true; // never wipe a different account’s bound disk blob
      }
      try {
        await delete();
      } catch (_) {
        // Some storage implementations can still overwrite a failed delete.
        await writeEmpty();
      }
      final after = await read();
      return after == null || after.isEmpty;
    } catch (_) {
      return false;
    }
  }
}
