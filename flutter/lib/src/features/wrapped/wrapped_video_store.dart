import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:tabs_lab/src/data/tabs_environment.dart';
import 'package:path_provider/path_provider.dart';

/// How the Wrapped viewing flow should play a Wrapped video.
enum WrappedVideoSourceKind { localFile, remoteStream }

/// Resolved playback source for a Wrapped video: either a verified
/// on-device file or a remote streaming URL fallback.
class WrappedVideoPlaybackSource {
  final WrappedVideoSourceKind kind;
  final File? file;
  final String? url;

  const WrappedVideoPlaybackSource.local(File this.file)
      : kind = WrappedVideoSourceKind.localFile,
        url = null;

  const WrappedVideoPlaybackSource.remote(String this.url)
      : kind = WrappedVideoSourceKind.remoteStream,
        file = null;

  bool get isLocal => kind == WrappedVideoSourceKind.localFile;
  bool get isRemote => kind == WrappedVideoSourceKind.remoteStream;
}

/// On-device local persistence for Wrapped videos (Dec 28, 2026).
///
/// When a user's Wrapped video lands in the app, this store keeps an
/// app-private copy under `<appSupportDir>/wrapped-videos/` so the
/// user can still watch it after the server's 24-hour link expiry.
///
/// Invariants:
/// - App-private local storage excluded from cloud backup and device
///   transfer (`backup_rules.xml` and `data_extraction_rules.xml`
///   exclude `wrapped-videos/` under the Android `file` domain,
///   matching `offline-run-maps/` and `encrypted-file-cache-v1/`).
/// - Owner-scoped directory segment (SHA-256 prefix, no PII in path)
///   with J-5 ruled filename `tabs-wrapped-{year}.mp4`.
/// - Atomic writes (temp file + flush + rename) so partial writes
///   never leave a corrupt video on disk.
/// - Local-only: never uploads a persisted video anywhere.
/// - Fail-soft: every operation catches storage/IO errors so a
///   persistence failure never breaks streaming or sharing.
/// - Logout / account deletion cleanup via [clear], which bumps a
///   generation fence synchronously so any in-flight save started
///   before sign-out cannot resurrect a deleted copy.
class WrappedVideoStore {
  static const String directoryName = 'wrapped-videos';

  static final WrappedVideoStore instance = WrappedVideoStore();

  final Future<Directory> Function() _defaultDirectoryProvider;
  Future<Directory> Function()? _directoryOverride;
  final http.Client Function() _httpClientFactory;
  final DateTime Function() _now;
  final Random _random = Random.secure();

  int _clearGeneration = 0;

  /// A generation job captures this before its first await. A logout or
  /// account deletion invalidates the lease even before the save starts.
  int get exportGeneration => _clearGeneration;

  WrappedVideoStore({
    Future<Directory> Function()? directoryProvider,
    http.Client Function()? httpClientFactory,
    DateTime Function()? now,
  })  : _defaultDirectoryProvider =
            directoryProvider ?? getApplicationSupportDirectory,
        _httpClientFactory = httpClientFactory ?? (() => TabsEnvironment.apiClient(null)),
        _now = now ?? DateTime.now;

  @visibleForTesting
  void debugSetDirectoryProvider(Future<Directory> Function()? provider) {
    _directoryOverride = provider;
  }

  Future<Directory> _rootDirectory() async {
    final base = await (_directoryOverride ?? _defaultDirectoryProvider)();
    return Directory('${base.path}${Platform.pathSeparator}$directoryName');
  }

  static String _ownerSegment(String? owner) {
    final normalized = (owner ?? '').trim().toLowerCase();
    if (normalized.isEmpty) return 'anonymous';
    final digest = crypto.sha256.convert(utf8.encode(normalized)).toString();
    return digest.substring(0, 16);
  }

  /// J-5 ruled filename form: `tabs-wrapped-{year}.mp4` (hyphens,
  /// no user identifier in the filename).
  static String filenameForYear(int year) => 'tabs-wrapped-$year.mp4';

  Future<File> _targetFile({
    required int year,
    String? owner,
  }) async {
    final root = await _rootDirectory();
    final ownerDir = Directory(
      '${root.path}${Platform.pathSeparator}${_ownerSegment(owner)}',
    );
    return File(
      '${ownerDir.path}${Platform.pathSeparator}${filenameForYear(year)}',
    );
  }

  /// Returns the persisted local video file for ([owner], [year]) if
  /// it exists and is non-empty; otherwise null. Never throws.
  Future<File?> localFile({
    required int year,
    String? owner,
  }) async {
    try {
      final file = await _targetFile(year: year, owner: owner);
      if (!await file.exists()) return null;
      if (await file.length() <= 0) return null;
      return file;
    } catch (_) {
      return null;
    }
  }

  /// Persists raw video [bytes] atomically into app-private local
  /// storage. Returns the persisted [File] on success, or null if
  /// persistence fails or a [clear] raced the write. Never throws.
  Future<File?> saveBytes({
    required int year,
    required List<int> bytes,
    String? owner,
    int? expectedClearGeneration,
  }) async {
    if (bytes.isEmpty) return null;
    final generation = expectedClearGeneration ?? _clearGeneration;
    if (_clearGeneration != generation) return null;
    File? tempFile;
    try {
      final target = await _targetFile(year: year, owner: owner);
      if (_clearGeneration != generation) return null;
      await target.parent.create(recursive: true);
      final nonce = _random.nextInt(1 << 30).toRadixString(16);
      tempFile = File(
        '${target.parent.path}${Platform.pathSeparator}'
        '.${filenameForYear(year)}.tmp.$nonce',
      );
      await tempFile.writeAsBytes(bytes, flush: true);
      if (_clearGeneration != generation) {
        await _safeDeleteFile(tempFile);
        return null;
      }
      final committed = await tempFile.rename(target.path);
      tempFile = null;
      if (_clearGeneration != generation) {
        await _safeDeleteFile(committed);
        return null;
      }
      return committed;
    } catch (_) {
      if (tempFile != null) await _safeDeleteFile(tempFile);
      return null;
    }
  }

  /// Copies an already-downloaded video [source] into app-private
  /// local storage atomically. Returns the persisted [File] on
  /// success, or null on any failure. Never throws.
  Future<File?> saveFromFile({
    required int year,
    required File source,
    String? owner,
    int? expectedClearGeneration,
  }) async {
    final generation = expectedClearGeneration ?? _clearGeneration;
    if (_clearGeneration != generation) return null;
    try {
      if (!await source.exists()) return null;
      final target = await _targetFile(year: year, owner: owner);
      if (_clearGeneration != generation) return null;
      if (source.path == target.path) {
        final length = await source.length();
        return _clearGeneration == generation && length > 0 ? source : null;
      }
      final bytes = await source.readAsBytes();
      return await saveBytes(year: year, bytes: bytes, owner: owner,
          expectedClearGeneration: generation);
    } catch (_) {
      return null;
    }
  }

  /// Resolves the playback source for a Wrapped video:
  /// 1. If a valid local copy already exists, play it directly (works
  ///    offline and after the server's 24-hour link expiry).
  /// 2. Otherwise, if [remoteUrl] is present and not expired, fetch
  ///    the video bytes and persist them locally; if persistence
  ///    succeeds, play the persisted local copy.
  /// 3. If local persistence fails (e.g. storage full or IO error),
  ///    fall back to streaming [remoteUrl] so the current streaming
  ///    behavior still works.
  /// 4. If [remoteUrl] has expired (or is absent) and no local copy
  ///    exists, returns null.
  Future<WrappedVideoPlaybackSource?> resolvePlaybackSource({
    required int year,
    String? owner,
    String? remoteUrl,
    DateTime? remoteExpiresAt,
    Future<List<int>?> Function(String url)? fetcher,
  }) async {
    final existing = await localFile(year: year, owner: owner);
    if (existing != null) {
      return WrappedVideoPlaybackSource.local(existing);
    }

    final url = remoteUrl?.trim();
    if (url == null || url.isEmpty) return null;
    if (remoteExpiresAt != null && !_now().isBefore(remoteExpiresAt)) {
      return null;
    }

    final fetch = fetcher ?? _defaultFetchBytes;
    List<int>? bytes;
    try {
      bytes = await fetch(url);
    } catch (_) {
      // If fetching for local persistence failed, fall back to direct
      // streaming of the remote URL.
      return WrappedVideoPlaybackSource.remote(url);
    }

    if (bytes == null || bytes.isEmpty) {
      // Server returned non-200 (e.g. 404/410 expired) or empty body.
      return null;
    }

    final saved = await saveBytes(year: year, bytes: bytes, owner: owner);
    if (saved != null) {
      return WrappedVideoPlaybackSource.local(saved);
    }
    // Local persistence failed — fall back to streaming the remote URL.
    return WrappedVideoPlaybackSource.remote(url);
  }

  Future<List<int>?> _defaultFetchBytes(String url) async {
    final client = _httpClientFactory();
    try {
      final response = await client.get(Uri.parse(url));
      if (response.statusCode != 200) return null;
      return response.bodyBytes;
    } finally {
      client.close();
    }
  }

  /// Deletes all locally persisted Wrapped videos on this device.
  ///
  /// Bumps the generation fence synchronously before its first await
  /// so any in-flight save cannot resurrect a deleted file after
  /// logout or account deletion. Fail-soft: never throws.
  Future<void> clear() async {
    _clearGeneration++;
    try {
      final root = await _rootDirectory();
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    } catch (_) {}
  }

  static Future<void> _safeDeleteFile(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}
