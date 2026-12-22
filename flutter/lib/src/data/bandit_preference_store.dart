import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';

/// This is only for preferences explicitly approved by the account owner.
class BanditPreference {
  const BanditPreference({required this.id, required this.text});

  final String id;
  final String text;
}

typedef VerifyBanditPreferenceOwner = Future<bool> Function();

class BanditPreferenceStore {
  BanditPreferenceStore._(this._read, this._write, this._delete);

  factory BanditPreferenceStore.withStorage({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
    required Future<void> Function(String key) delete,
  }) => BanditPreferenceStore._(read, write, delete);

  static final BanditPreferenceStore instance = BanditPreferenceStore.withStorage(
    read: (key) => const FlutterSecureStorage().read(key: key),
    write: (key, value) => const FlutterSecureStorage().write(key: key, value: value),
    delete: (key) => const FlutterSecureStorage().delete(key: key),
  );

  static const _key = 'bandit_saved_preferences_v1';
  static const maxLength = 160;
  static const maxCount = 20;

  final Future<String?> Function(String key) _read;
  final Future<void> Function(String key, String value) _write;
  final Future<void> Function(String key) _delete;
  int _epoch = 0;
  bool _deviceWipePending = false;
  Future<void> _tail = Future<void>.value();

  /// Serialize the storage read, fence checks and write. A failed operation
  /// must not leave subsequent clears or reads blocked behind its error.
  Future<T> _serialized<T>(Future<T> Function() work) {
    final result = _tail.then((_) => work());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  static String normalizeText(String input) =>
      input.replaceAll(RegExp(r'[\u0000-\u001F\u007F]+'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();

  Future<void> _verify(
    String owner,
    VerifyBanditPreferenceOwner verifyOwner,
    int epoch,
  ) async {
    if (owner.isEmpty || epoch != _epoch || !await verifyOwner() || epoch != _epoch) {
      throw StateError('No current preference session');
    }
  }

  Future<Map<String, Object?>> _load() async {
    final raw = await _read(_key);
    if (raw == null) return <String, Object?>{};
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid preferences');
    }
    return Map<String, Object?>.of(decoded);
  }

  List<BanditPreference> _preferences(Map<String, Object?> all, String owner) {
    final raw = all[owner];
    if (raw == null) return [];
    if (raw is! List<dynamic>) {
      throw const FormatException('Invalid preferences');
    }
    return [
      for (final item in raw)
        if (item is Map<String, dynamic> &&
            item['id'] is String &&
            item['text'] is String)
          BanditPreference(id: item['id'] as String, text: item['text'] as String),
    ];
  }

  Future<List<BanditPreference>> read(
    String owner, {
    required VerifyBanditPreferenceOwner verifyOwner,
  }) {
    final epoch = _epoch;
    return _serialized(() async {
      await _finishDeviceWipe();
      final normalized = owner.trim().toLowerCase();
      await _verify(normalized, verifyOwner, epoch);
      final result = _preferences(await _load(), normalized);
      await _verify(normalized, verifyOwner, epoch);
      return List.unmodifiable(result);
    });
  }

  Future<void> _mutate(
    String owner,
    VerifyBanditPreferenceOwner verifyOwner,
    void Function(List<BanditPreference>) change,
  ) {
    final epoch = _epoch;
    return _serialized(() async {
      await _finishDeviceWipe();
      final normalized = owner.trim().toLowerCase();
      await _verify(normalized, verifyOwner, epoch);
      final previous = await _load();
      final next = Map<String, Object?>.of(previous);
      final prefs = _preferences(previous, normalized);
      change(prefs);
      if (prefs.isEmpty) {
        next.remove(normalized);
      } else {
        next[normalized] = [
          for (final p in prefs) {'id': p.id, 'text': p.text},
        ];
      }

      await _verify(normalized, verifyOwner, epoch);
      await _persist(next);
      try {
        await _verify(normalized, verifyOwner, epoch);
      } catch (_) {
        // A session change while secure storage was writing should not commit
        // an old screen's mutation. A queued account teardown still runs next.
        if (epoch == _epoch) await _persist(previous);
        rethrow;
      }
    });
  }

  Future<void> _persist(Map<String, Object?> values) =>
      values.isEmpty ? _delete(_key) : _write(_key, jsonEncode(values));

  Future<void> save(
    String owner,
    String text, {
    String? id,
    required VerifyBanditPreferenceOwner verifyOwner,
  }) => _mutate(owner, verifyOwner, (prefs) {
    final value = normalizeText(text);
    if (value.isEmpty || value.length > maxLength) {
      throw ArgumentError('Invalid preference length');
    }
    if (prefs.any((p) => p.id != id && p.text.toLowerCase() == value.toLowerCase())) {
      return;
    }
    if (id != null) {
      final index = prefs.indexWhere((p) => p.id == id);
      if (index < 0) throw StateError('This preference no longer exists');
      prefs[index] = BanditPreference(id: id, text: value);
      return;
    }
    if (prefs.length >= maxCount) throw StateError('Preference limit reached');
    prefs.add(BanditPreference(id: generateUuidV4(), text: value));
  });

  Future<void> delete(
    String owner,
    String id, {
    required VerifyBanditPreferenceOwner verifyOwner,
  }) => _mutate(owner, verifyOwner, (prefs) => prefs.removeWhere((p) => p.id == id));

  Future<void> clear(
    String owner, {
    required VerifyBanditPreferenceOwner verifyOwner,
  }) => _mutate(owner, verifyOwner, (prefs) => prefs.clear());

  Future<void> _finishDeviceWipe() async {
    if (!_deviceWipePending) return;
    final epoch = _epoch;
    await _delete(_key);
    if (epoch == _epoch) _deviceWipePending = false;
  }

  /// Use at account teardown, not when clearing one account's preferences.
  Future<void> clearDevice() {
    _epoch++;
    _deviceWipePending = true;
    return _serialized(_finishDeviceWipe);
  }
}
