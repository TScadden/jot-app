import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Display-only cache bridge. A current account must be captured before
/// consulting the already-hydrated encrypted snapshot; a departing account
/// can never rebind the cache. No cached profile is ever used to write.
class ToolProfileRead {
  final TabsBackend backend;
  final OfflineSyncSnapshot snapshot;
  final ({String owner, int generation})? session;
  final bool guarded;

  ToolProfileRead._(this.backend, this.snapshot, this.session, this.guarded);

  static Future<ToolProfileRead> start(TabsBackend backend,
      {OfflineSyncSnapshot? snapshot}) async {
    final store = snapshot ?? OfflineSyncSnapshot.instance;
    // The store is enabled at production startup. Unwarmed test setups keep
    // their existing mocked live reads without reaching native secure I/O.
    final guarded = store.isEnabled;
    final session = guarded ? await backend.captureCoachActionSession() : null;
    return ToolProfileRead._(backend, store, session, guarded);
  }

  Map<String, dynamic>? get cached {
    if (session == null) return null;
    return snapshot.peekSnapshotProfile(session!.owner);
  }

  List<QuickLogEntry>? get cachedEntries {
    if (session == null) return null;
    return snapshot.peekSnapshotBodyEntries(session!.owner);
  }

  Future<Map<String, dynamic>?> fetchPull() {
    final captured = session;
    if (!guarded) return backend.fetchSyncPull();
    if (captured == null) return Future.value(null);
    return TabsBackend.forSession(captured.generation, backend.fetchSyncPull);
  }

  Future<bool> get isCurrent async {
    if (!guarded) return true;
    final captured = session;
    try {
      return captured != null &&
          await backend.captureCoachActionSession() == captured;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>?> fetch() {
    final captured = session;
    if (!guarded) return backend.fetchProfile();
    if (captured == null) return Future.value(null);
    return TabsBackend.forSession(captured.generation, backend.fetchProfile);
  }

  /// Null is a genuine stored empty; an absent or malformed cached field is
  /// unavailable, not a confirmed empty list.
  static bool hasSavedList(Map<String, dynamic>? cached, String field) =>
      cached != null && cached.containsKey(field) &&
      decodeConfirmedUserLists(cached[field]) != null;
}

/// Explicitly labels last-synced content and provides a recovery action.
/// Whole-profile editors stay disabled while showing this view.
class SavedToolBanner extends StatelessWidget {
  final bool refreshing;
  final VoidCallback onRetry;
  const SavedToolBanner({super.key, required this.refreshing, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(
        children: [
          Icon(Icons.cloud_off_outlined, color: NotelColors.textSecondary, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text(
            refreshing ? 'Showing saved data · updating…' :
                'Showing saved data · reconnect to edit',
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 13),
          )),
          if (!refreshing)
            TextButton(onPressed: onRetry, child: const Text('Try again')),
        ],
      ),
    );
  }
}
