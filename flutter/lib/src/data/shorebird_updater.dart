import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';

/// Shorebird Code Push — updater initialization (Tabs Fast Lane
/// Workstream 2, Dec 14, 2026).
///
/// Default auto-update stays ON: `shorebird.yaml` does not set
/// `auto_update: false`, so the updater built into Shorebird's Flutter
/// fork already checks for a patch on the stable track in the
/// background at every launch and applies it on the next launch. This
/// initializer is the documented `package:shorebird_code_push` shape
/// on top of that default: it creates a [ShorebirdUpdater], asks
/// whether the release is outdated, and downloads the patch when one
/// is available. It passes NO track — custom track routing (for
/// example pointing internal testers at a staging track) is a later,
/// separate step and is deliberately not built here.
///
/// Fire-and-forget by design: patch checks make network calls and can
/// be slow, so startup is never gated on the result (the package's own
/// guidance is to use `.then()` rather than awaiting during startup).
/// On builds that were not produced by Shorebird's fork (stock-Flutter
/// debug, Lab and CI builds) the updater is not present; any error
/// from that case is swallowed so those builds behave exactly as
/// before.
void initShorebirdUpdater() {
  final updater = ShorebirdUpdater();

  Future<void> checkAndUpdate() async {
    try {
      final status = await updater.checkForUpdate();
      if (status == UpdateStatus.outdated) {
        await updater.update();
      }
    } on UpdateException catch (error) {
      // A failed patch download is not an app failure: the app keeps
      // running the current patch or the base release, and Shorebird
      // retries on the next launch.
      debugPrint('Shorebird update failed: ${error.message}');
    } catch (_) {
      // Updater unavailable (non-Shorebird build) or not yet
      // initialized — nothing to do; auto-update remains the engine's
      // job on Shorebird-built releases.
    }
  }

  unawaited(checkAndUpdate());
}
