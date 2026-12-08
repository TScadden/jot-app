import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Push-Up View (Dec 7, 2026) — the one bit of on-device state
/// the tool needs: whether the camera rationale has been shown.
/// Copied from the Med Scan precedent (ACCEPTANCE D2): Juno's
/// rule is that the rationale appears BEFORE the system
/// camera-permission prompt, on FIRST use only — so the flag is
/// persisted (the [MedScanStore] shape: flutter_secure_storage,
/// injectable read/write for tests). It records that the
/// rationale was shown, nothing else; no frame, scale value, or
/// session data is ever stored here.
class PushUpViewStore {
  static const rationaleSeenKey = 'push_up_view_camera_rationale_seen';

  Future<String?> Function(String key) _read = (key) =>
      const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write = (key, value) =>
      const FlutterSecureStorage().write(key: key, value: value);

  PushUpViewStore();

  PushUpViewStore._(this._read, this._write);

  @visibleForTesting
  factory PushUpViewStore.withStorage({
    required Future<String?> Function(String key) read,
    required Future<void> Function(String key, String value) write,
  }) => PushUpViewStore._(read, write);

  /// True once the camera rationale has been shown (and the
  /// user tapped Continue). A storage failure reads as "not
  /// seen" — showing the rationale again is the safe direction.
  Future<bool> rationaleSeen() async {
    try {
      return await _read(rationaleSeenKey) == 'true';
    } catch (_) {
      return false;
    }
  }

  /// Marks the rationale as shown. Best-effort: a failed write
  /// only means the rationale may show once more.
  Future<void> markRationaleSeen() async {
    try {
      await _write(rationaleSeenKey, 'true');
    } catch (_) {
      // Best-effort — see the doc above.
    }
  }
}
