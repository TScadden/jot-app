/// Push-Up View — every user-visible string, ruled by the Juno
/// string pass (Dec 7, 2026; JUNO-STRING-PASS.md in
/// build-push-up-view). Byte-exact: any rewording voids the
/// ruling for that string and is a fresh Juno item.
class PushUpViewStrings {
  PushUpViewStrings._();

  // §1 — Tools tile.
  static const String tileDescription =
      'Counts your push-ups hands-free'; // FINAL

  // §2 — Camera rationale (renders BEFORE the system prompt,
  // once, under the persisted seen-flag; the safety line is
  // inseparable from the body).
  static const String rationaleTitle = 'How Push-Up View works'; // FINAL
  static const String rationaleBody =
      'Lay your phone face-up on the floor and do push-ups over it. The front camera watches your face move closer and farther away, and counts one rep each time you go down and come back up. Counting happens on this phone. No photo or video is kept or sent.'; // FINAL
  static const String rationaleSafetyLine =
      'Stop if anything hurts or feels wrong.'; // FINAL
  static const String continueLabel = 'Continue'; // FINAL
  static const String notNowLabel = 'Not now'; // FINAL

  // §3 — Permission denied (never a dead end: tap mode offered).
  static const String permissionDeniedLine =
      "Camera access is off, so Push-Up View can't count for you."; // FINAL
  static const String tapModeOfferLine =
      'You can count by tapping the screen once for each rep instead.'; // FINAL
  static const String useTapModeLabel = 'Use tap mode'; // FINAL

  // §4 — Setup guidance and the face indicator pair.
  static const String setupGuidanceLine =
      'Phone face-up on the floor, under your face.'; // FINAL
  static const String faceFoundLabel = 'Face found'; // FINAL
  static const String faceSearchingLabel =
      'Looking for your face…'; // FINAL — single U+2026 ellipsis
  static const String startLabel = 'Start'; // FINAL

  // §5 — Setup only: detection running, no face found yet.
  static const String cantSeeFaceLine =
      "Push-Up View can't see a face right now."; // FINAL
  static const String cantSeeGuidanceLine =
      'Try moving so your face is over the phone, or turning on a light.'; // FINAL
  static const String cantSeeTapOfferLine =
      'Or count with tap mode instead.'; // FINAL

  // §6 — Counting furniture. The timer carries NO text label.
  static String setLabel(int n) => 'SET $n'; // FINAL
  static String totalLabel(int n) => 'TOTAL $n'; // FINAL
  static const String pauseLabel = 'Pause'; // FINAL
  static const String resumeLabel = 'Resume'; // FINAL
  static const String endLabel = 'Finish'; // FINAL
  static const String nextSetLabel = 'Next set'; // FINAL

  // §7 — Face lost mid-set, rendered on the counter itself.
  static const String faceLostLine =
      "Can't see you — counting paused"; // FINAL — U+2014 em dash

  // §8 — Manual pause status word (beside the stopped timer).
  static const String pausedStatusLabel = 'Paused'; // FINAL

  // §9 — Tap mode (label visible for the whole tap session,
  // counting and Done; never in a camera session).
  static const String tapModeLabel = 'Tap mode'; // FINAL
  static const String tapHintLine = 'Tap the counter to add 1 rep'; // FINAL

  // §10 — Done screen.
  static const String doneTitle = 'Session complete'; // FINAL
  static String perSetLine(int set, int reps) => reps == 1
      ? 'Set $set · 1 rep'
      : 'Set $set · $reps reps'; // FINAL — U+00B7 separators
  static String doneTotalLine(int reps) =>
      reps == 1 ? 'Total · 1 rep' : 'Total · $reps reps'; // FINAL
  static String doneDurationLine(String formatted) =>
      'Time · $formatted'; // FINAL
  static const String adjustLabel =
      'Adjust the total if it miscounted'; // FINAL
  static const String stepperDecreaseLabel = 'Remove 1 rep'; // FINAL
  static const String stepperIncreaseLabel = 'Add 1 rep'; // FINAL
  static const String saveLabel = 'Save workout'; // FINAL
  static const String discardLabel = 'Discard'; // FINAL

  // §11 — Saved confirmation (only after the entry is staged;
  // mutually exclusive with §14c per save attempt).
  static const String savedSnackbarLine = 'Session saved.'; // FINAL

  // §13 — The reserved chip tag on saved entries: the tool's
  // exact name.
  static const String chipTag = 'Push-Up View'; // FINAL

  // §14a — Camera fails to start. The bracketed code is
  // engineering-supplied from the actual failure, rendered
  // verbatim; this class never invents a code.
  static String cameraFailedLine(String code) =>
      "The camera couldn't start. [$code]"; // FINAL
  static const String cameraFailedTapOfferLine =
      'Tap mode works without the camera.'; // FINAL

  // §14b — Keep-screen-on failure note (counting screen only,
  // only when the keep-awake call actually failed).
  static const String keepAwakeFailedLine =
      'Your screen may sleep during this session.'; // FINAL

  // §14c — Save failed (Done screen, session still held).
  static const String saveFailedLine =
      "The session couldn't be saved."; // FINAL
  static const String saveRetryLabel = 'Try again'; // FINAL

  // §14d — No front camera (hardware fact + the tap route).
  static const String noFrontCameraLine =
      "This phone has no front camera, so camera counting isn't available."; // FINAL

  // §15a — Discard confirmation (shown only when total ≥ 1).
  static const String discardConfirmTitle = 'Discard this session?'; // FINAL
  static const String discardConfirmBody =
      'The count from this session will not be saved.'; // FINAL
  static const String discardCancelLabel = 'Cancel'; // FINAL

  // §15b — Zero-rep Done state (Save is NOT offered there).
  static const String zeroRepsDoneLine =
      'No reps counted in this session.'; // FINAL

  /// §12 — The one duration formatter: `m:ss` under one hour
  /// (minutes unpadded, seconds zero-padded), `h:mm:ss` at one
  /// hour and over. Shared by the Done screen (§10) and the
  /// saved-entry body (§12) so the two always agree.
  static String formatDuration(int seconds) {
    final s = seconds < 0 ? 0 : seconds;
    final sec = s % 60;
    if (s >= 3600) {
      final h = s ~/ 3600;
      final min = (s % 3600) ~/ 60;
      return '$h:${min.toString().padLeft(2, '0')}:'
          '${sec.toString().padLeft(2, '0')}';
    }
    return '${s ~/ 60}:${sec.toString().padLeft(2, '0')}';
  }

  /// §12 — The saved entry's History body: duration IN, tap
  /// mode NAMED, camera mode unnamed. Built from the same
  /// session values as the D3 payload (usage condition 5).
  static String savedEntryBody({
    required int reps,
    required int setCount,
    required int seconds,
    required bool tapMode,
  }) {
    final repsPart = reps == 1 ? '1 push-up' : '$reps push-ups';
    final setsPart = setCount == 1 ? '1 set' : '$setCount sets';
    final base = '$repsPart · $setsPart · ${formatDuration(seconds)}';
    return tapMode ? '$base · Tap mode' : base;
  } // FINAL — Juno pass, Dec 7, 2026
}
