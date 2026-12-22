import 'package:flutter/foundation.dart';

/// Keep-alive tabs (Dec 22, 2026) — the signal a tab screen listens
/// to so it can refresh when the user comes back to it.
///
/// Before keep-alive, leaving a dock tab disposed its screen and
/// returning built a new one, so every return re-ran the screen's
/// open-time loads for free — at the cost of rebuilding the whole
/// screen inside the tap frame (measured 85–350ms of frame work per
/// switch: the lag the founder reported on Dec 22).
///
/// With the screens kept alive, the return is a repaint, so the
/// loads no longer restart by themselves. The shell fires this
/// signal for the tab being entered (never for its very first
/// mount, where `initState` has just run the same loads), and each
/// screen re-runs its own open-time refresh behind the painted
/// cached UI. Freshness is preserved; the frame cost is not.
class TabReentrySignal extends ChangeNotifier {
  /// Fired by the shell when an already-mounted tab is entered.
  void notifyReentered() {
    notifyListeners();
  }
}
