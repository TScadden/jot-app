import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path_provider/path_provider.dart';

/// Appointment Prep Automation — the cross-process claim
/// (Package B, Dec 2026; a direct mirror of the Weekly claim in
/// weekly_generation_claim.dart, Vera design ruling 2026-11-24
/// §3–§4, which is deliberately NOT refactored — the two claims
/// evolve independently).
///
/// A per-entry claim file serializes automatic generation
/// across the two engines that can race for a due entry (the
/// WorkManager background isolate and the Progress Reports
/// page-open catch-up). The claim is coordination state only —
/// never data: no record content is ever derived from it, and
/// losing every claim file loses nothing the armed list holds.
///
/// Production backing: one file per entry in app-private
/// storage, `<appSupport>/appointment_prep_claims/claim_<entryId>.json`,
/// content `{token, entryKey, claimedAtMs}`; the token is a
/// fresh [Random.secure] value per acquisition attempt.
///
/// Staleness is judged on the file's filesystem `lastModified`
/// ONLY (never on the content), so a corrupt claim is handled
/// by the same rule as a parseable one: fresh mtime ⇒ a live
/// holder; mtime at least [staleAfter] old ⇒ stealable.
/// Stealing is rename-to-trash → delete trash →
/// exclusive-create; the exclusive create is the sole proof of
/// holding the claim.
abstract class AppointmentPrepClaim {
  /// Attempts to hold the claim for [entryKey] as of [now].
  ///
  /// Returns a handle when this attempt holds the claim, and null
  /// when a fresh claim held by another run already exists (the
  /// caller treats that as `notDue` and releases nothing).
  /// Throws on claim-infrastructure failure — the caller must
  /// FAIL CLOSED (never generate unclaimed).
  Future<AppointmentPrepClaimHandle?> tryAcquire(String entryKey, DateTime now);

  /// The permissive test default: every acquisition succeeds,
  /// verification always passes, release is a no-op.
  factory AppointmentPrepClaim.permissive() = _PermissiveClaim;

  /// A claim backed by a real directory (production passes the
  /// `appointment_prep_claims` directory under application support;
  /// tests pass a real temp directory on workspace disk so
  /// exclusive-create atomicity is exercised against a real
  /// filesystem).
  factory AppointmentPrepClaim.inDirectory(Directory directory) = _FileClaim;

  /// The production claim: the claims directory under the app's
  /// support directory, resolved through path_provider.
  static Future<AppointmentPrepClaim> production() async {
    final support = await getApplicationSupportDirectory();
    return AppointmentPrepClaim.inDirectory(
      Directory('${support.path}/appointment_prep_claims'),
    );
  }

  /// A lazily-resolved production claim, for constructors that
  /// cannot await: the directory is resolved on first
  /// acquisition and cached. A resolution failure throws from
  /// [tryAcquire] — the coordinator's fail-closed path, exactly
  /// like any other claim infrastructure failure.
  factory AppointmentPrepClaim.lazyProduction() = _LazyProductionClaim;

  /// A claim older than this (by file mtime) is stale and
  /// stealable (Vera ruling §4: 10 minutes — the WorkManager
  /// execution ceiling, far beyond a healthy generation).
  static const Duration staleAfter = Duration(minutes: 10);
}

/// A held claim. [verifyStillMine] is the claim-token
/// re-verification performed immediately before the send;
/// [release] is token-checked — it re-reads the file and
/// deletes it ONLY when its token still equals this handle's
/// token, so a run never deletes another run's claim.
class AppointmentPrepClaimHandle {
  final String token;
  final String entryKey;
  final Future<bool> Function() _verify;
  final Future<void> Function() _release;

  AppointmentPrepClaimHandle({
    required this.token,
    required this.entryKey,
    required this._verify,
    required this._release,
  });

  Future<bool> verifyStillMine() => _verify();
  Future<void> release() => _release();
}

String _newToken() {
  final rng = Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

class _LazyProductionClaim implements AppointmentPrepClaim {
  AppointmentPrepClaim? _resolved;

  @override
  Future<AppointmentPrepClaimHandle?> tryAcquire(
    String entryKey,
    DateTime now,
  ) async {
    final claim = _resolved ??= await AppointmentPrepClaim.production();
    return claim.tryAcquire(entryKey, now);
  }
}

class _PermissiveClaim implements AppointmentPrepClaim {
  @override
  Future<AppointmentPrepClaimHandle?> tryAcquire(
    String entryKey,
    DateTime now,
  ) async {
    final token = _newToken();
    return AppointmentPrepClaimHandle(
      token: token,
      entryKey: entryKey,
      verify: () async => true,
      release: () async {},
    );
  }
}

class _FileClaim implements AppointmentPrepClaim {
  _FileClaim(this._directory);

  final Directory _directory;

  File _claimFile(String entryKey) =>
      File('${_directory.path}/claim_$entryKey.json');

  String _content(String token, String entryKey, DateTime now) =>
      jsonEncode({
        'token': token,
        'entryKey': entryKey,
        'claimedAtMs': now.millisecondsSinceEpoch,
      });

  /// Exclusive-create the claim file with [token]. Returns false
  /// when the file already exists; any other failure throws
  /// (claim-infrastructure failure — fail closed).
  Future<bool> _createExclusive(
    File file,
    String token,
    String entryKey,
    DateTime now,
  ) async {
    try {
      final created = await file.create(exclusive: true);
      await created.writeAsString(
        _content(token, entryKey, now),
        flush: true,
      );
      return true;
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode == 17 || // EEXIST (POSIX)
          e.toString().contains('already exists') ||
          e.toString().contains('File exists')) {
        return false;
      }
      // A create that failed after landing leaves a partial file
      // whose fresh mtime reads as a live claim — the honest
      // outcome is still the throw (fail closed); the partial
      // file ages out through the normal staleness rule.
      rethrow;
    }
  }

  @override
  Future<AppointmentPrepClaimHandle?> tryAcquire(
    String entryKey,
    DateTime now,
  ) async {
    // Directory creation is part of the claim infrastructure:
    // a failure here throws and the caller fails closed.
    await _directory.create(recursive: true);
    final file = _claimFile(entryKey);
    final token = _newToken();

    if (await _createExclusive(file, token, entryKey, now)) {
      return _handle(file, token, entryKey);
    }

    // The claim exists. Fresh ⇒ another run owns this entry.
    // Stale ⇒ stealable. Age is mtime ONLY (Vera §4).
    DateTime mtime;
    try {
      mtime = await file.lastModified();
    } on FileSystemException {
      // The holder released between our create attempt and the
      // stat: retry the exclusive create once.
      if (await _createExclusive(file, token, entryKey, now)) {
        return _handle(file, token, entryKey);
      }
      return null;
    }
    if (now.difference(mtime) < AppointmentPrepClaim.staleAfter) {
      return null;
    }

    // Steal (Vera §4, required shape): atomic rename to a unique
    // trash path → delete the trash → exclusive-create. The
    // create is the sole proof of holding; delete-then-create is
    // expressly forbidden.
    final trash = File(
      '${file.path}.trash-$token-${now.millisecondsSinceEpoch}',
    );
    var moved = false;
    try {
      await file.rename(trash.path);
      moved = true;
    } on FileSystemException {
      // Another stealer moved the stale file first (or the
      // holder released it): fall through to the create, which
      // arbitrates.
    }
    if (moved) {
      // Stat→rename window (Vera C1): if the file we actually
      // moved is NOT the stale file we statted (a fresh claim
      // landed at the path in between — its mtime differs from
      // the stale mtime), displacement is permanent: delete the
      // trash and stand down WITHOUT resurrecting the moved
      // claim and WITHOUT an exclusive-create in this branch.
      // The displaced holder then fails its step-9 token check,
      // exactly as ruled (§3).
      DateTime? trashMtime;
      try {
        trashMtime = await trash.lastModified();
      } catch (_) {}
      final mismatched =
          trashMtime != null && trashMtime != mtime;
      try {
        await trash.delete();
      } catch (_) {
        // The trash file is inert either way; the create below
        // is the proof, not the cleanup.
      }
      if (mismatched) {
        return null;
      }
    }
    if (await _createExclusive(file, token, entryKey, now)) {
      return _handle(file, token, entryKey);
    }
    return null;
  }

  AppointmentPrepClaimHandle _handle(File file, String token, String entryKey) {
    Future<String?> readToken() async {
      try {
        final raw = await file.readAsString();
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['entryKey'] == entryKey) {
          final t = decoded['token'];
          if (t is String) return t;
        }
      } catch (_) {}
      return null;
    }

    return AppointmentPrepClaimHandle(
      token: token,
      entryKey: entryKey,
      verify: () async => (await readToken()) == token,
      release: () async {
        // Token-checked release: re-read + compare; never delete
        // another run's claim. Release never throws — it runs in
        // a finally on every exit path.
        try {
          if ((await readToken()) == token) {
            await file.delete();
          }
        } catch (_) {}
      },
    );
  }
}
