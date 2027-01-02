import 'dart:async';

import 'package:flutter/material.dart';

import '../../data/patterns_cache_session.dart';
import '../../data/session_store.dart';
import '../../data/staging_health_prompt_platform.dart';
import '../../data/staging_health_server_review.dart';
import '../../data/tabs_environment.dart';
import 'tracker_setup_button.dart';

Future<void> showStagingHealthPermissionTest(
  BuildContext context, {
  SessionStore? sessionStore,
  HealthPickerSource trackerSource = HealthPickerSource.phone,
}) async {
  if (!TabsEnvironment.isStaging ||
      !TabsEnvironment.stagingHealthPermissionCandidate) {
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) => StagingHealthPermissionTestDialog(
      sessionStore: sessionStore,
      previewSource: switch (trackerSource) {
        HealthPickerSource.phone => StagingHealthPreviewSource.phone,
        HealthPickerSource.oura => StagingHealthPreviewSource.oura,
        HealthPickerSource.googleHealth => StagingHealthPreviewSource.googleHealth,
        HealthPickerSource.garmin => StagingHealthPreviewSource.garmin,
        HealthPickerSource.galaxy => StagingHealthPreviewSource.galaxy,
        HealthPickerSource.withings => StagingHealthPreviewSource.withings,
      },
    ),
  );
}

/// Founder-only Android permission test, then optional local Steps preview.
/// Never enables normal Health Connect import, sync or provider account linking.
class StagingHealthPermissionTestDialog extends StatefulWidget {
  const StagingHealthPermissionTestDialog({
    super.key,
    this.sessionStore,
    this.review,
    this.platform = const AndroidStagingHealthPromptPlatform(),
    this.previewSource = StagingHealthPreviewSource.phone,
    this.previewEnabledForTest = false,
  });

  final SessionStore? sessionStore;
  // Test-only dependency injection; normal callers use the real guarded review.
  final StagingHealthServerReview? review;
  final StagingHealthPromptPlatform platform;
  final StagingHealthPreviewSource previewSource;
  final bool previewEnabledForTest;

  @override
  State<StagingHealthPermissionTestDialog> createState() =>
      _StagingHealthPermissionTestDialogState();
}

class _StagingHealthPermissionTestDialogState
    extends State<StagingHealthPermissionTestDialog>
    with WidgetsBindingObserver {
  late final StagingHealthServerReview _review;
  StagingHealthServerReviewOffer? _reviewOffer;
  StagingHealthPromptOffer? _promptOffer;
  StagingHealthPreviewOffer? _previewOffer;
  StagingHealthStepsPreview? _previewResult;
  bool _permissionGranted = false;
  String? _message;
  bool _busy = false;
  bool _launching = false;
  bool _reviewComplete = false;
  int _epoch = 0;

  String get _previewLabel => switch (widget.previewSource) {
    StagingHealthPreviewSource.phone => 'Health Connect steps (available sources)',
    StagingHealthPreviewSource.oura => 'Steps written by Oura',
    StagingHealthPreviewSource.googleHealth => 'Steps written by Google Health',
    StagingHealthPreviewSource.garmin => 'Steps written by Garmin Connect',
    StagingHealthPreviewSource.galaxy => 'Steps written by Samsung Health',
    StagingHealthPreviewSource.withings => 'Steps written by Withings',
  };

  String get _noData => switch (widget.previewSource) {
    StagingHealthPreviewSource.phone => 'No Steps data was found in Health Connect for the last 24 hours. Check Android Health Connect settings.',
    StagingHealthPreviewSource.oura => 'No Steps records written by Oura were found for the last 24 hours. Check Oura → Settings → Data Sharing → Health Connect.',
    StagingHealthPreviewSource.googleHealth => 'No Steps records written by Google Health were found for the last 24 hours. Check Google Health connected apps → Health Connect and enable Steps writing.',
    StagingHealthPreviewSource.garmin => 'No Steps records written by Garmin Connect were found for the last 24 hours. On Android 14 or newer, enable Health Connect in Garmin Connect and sync the device.',
    StagingHealthPreviewSource.galaxy => 'No Steps records written by Samsung Health were found for the last 24 hours. Check Samsung Health → Settings → Health Connect and sync your watch.',
    StagingHealthPreviewSource.withings => 'No Steps records written by Withings were found for the last 24 hours. Check Withings → Profile → Settings → Export health data to Health Connect. Exported categories and subscription eligibility vary.',
  };

  bool get _canPreview => (TabsEnvironment.stagingHealthLocalPreviewCandidate || widget.previewEnabledForTest) &&
      widget.platform is StagingHealthPreviewPlatform;

  bool get _foreground => mounted &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    _review = widget.review ?? StagingHealthServerReview(
      isForeground: () => _foreground,
      sessionStore: widget.sessionStore,
    );
    WidgetsBinding.instance.addObserver(this);
    PatternsCacheSession.authChanges.addListener(_authChanged);
  }

  bool _current(int epoch) => mounted && epoch == _epoch;

  void _invalidate(String message) {
    _epoch++;
    _review.cancelLocal();
    unawaited(widget.platform.cancel());
    if (!mounted) return;
    setState(() {
      _reviewOffer = null;
      _promptOffer = null;
      _previewOffer = null;
      _previewResult = null;
      _permissionGranted = false;
      _reviewComplete = false;
      _message = message;
      _busy = false;
      _launching = false;
    });
  }

  void _authChanged() => _invalidate(
    'Your session changed. No permission result was retained. Sign in and start again.',
  );

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The expected Android permission Activity can pause this dialog. It
    // contains no health reads. Native cancels pre-launch work on stop and
    // delivers only after resume. Any auth change or dismissal cancels it.
    if (state == AppLifecycleState.detached ||
        (state != AppLifecycleState.resumed && !_launching)) {
      _invalidate('The test stopped. Return to Tabs Staging to start again.');
    }
  }

  Future<void> _start() async {
    if (_busy) return;
    final epoch = ++_epoch;
    setState(() {
      _busy = true;
      _message = null;
      _reviewOffer = null;
      _promptOffer = null;
      _previewOffer = null;
      _previewResult = null;
      _permissionGranted = false;
    });
    final offer = await _review.beginReview();
    if (!_current(epoch)) return;
    setState(() {
      _busy = false;
      _reviewOffer = offer;
      _message = offer == null
          ? 'Sign in to your verified staging founder account and make sure the staging permission test is enabled. No permission was requested.'
          : null;
    });
  }

  Future<void> _acceptReview() async {
    final offer = _reviewOffer;
    if (_busy || offer == null) return;
    final epoch = ++_epoch;
    setState(() { _busy = true; _reviewOffer = null; });
    final accepted = await _review.confirmReview(offer);
    if (!_current(epoch)) return;
    final prompt = accepted == null
        ? null : await _review.beginPrompt(widget.platform);
    if (!_current(epoch)) return;
    setState(() {
      _busy = false;
      _reviewComplete = accepted?.reviewGranted == true;
      _promptOffer = prompt;
      _message = prompt == null
          ? 'The staging permission test is not available for this account or build yet. No device permission was requested.'
          : null;
    });
  }

  Future<void> _acceptPrompt() async {
    final offer = _promptOffer;
    if (_busy || offer == null) return;
    final epoch = ++_epoch;
    setState(() {
      _busy = true;
      _launching = true;
      _promptOffer = null;
    });
    final outcome = await _review.confirmPrompt(offer, widget.platform);
    if (!_current(epoch)) return;
    setState(() {
      _busy = false;
      _launching = false;
      _permissionGranted = outcome == StagingHealthPromptResult.granted;
      _message = switch (outcome) {
        StagingHealthPromptResult.granted =>
          _canPreview
              ? 'Steps permission granted. No records have been read yet. You can preview a one-time total locally.'
              : 'Steps permission granted. No health records were read or synced. This does not connect a tracker account.',
        StagingHealthPromptResult.denied =>
          'Steps permission was not granted. No health records were read or synced.',
        StagingHealthPromptResult.cancelled =>
          'The permission test was cancelled. No result was retained.',
        StagingHealthPromptResult.unavailable =>
          'The staging permission test could not start. No health records were read or synced.',
      };
    });
  }

  Future<void> _beginPreview() async {
    final platform = widget.platform;
    if (_busy || !_canPreview || !_permissionGranted ||
        platform is! StagingHealthPreviewPlatform) {
      return;
    }
    final previewPlatform = platform as StagingHealthPreviewPlatform;
    final epoch = ++_epoch;
    setState(() {
      _busy = true;
      _previewResult = null;
      _previewOffer = null;
      _message = null;
    });
    final preview = await _review.beginPreview(widget.previewSource, previewPlatform);
    if (!_current(epoch)) return;
    setState(() {
      _busy = false;
      _previewOffer = preview;
      _message = preview == null
          ? 'The staging local preview is not enabled for this account or build yet. No records were read.'
          : null;
    });
  }

  Future<void> _acceptPreview() async {
    final offer = _previewOffer;
    final platform = widget.platform;
    if (_busy || offer == null || platform is! StagingHealthPreviewPlatform) {
      return;
    }
    final previewPlatform = platform as StagingHealthPreviewPlatform;
    final epoch = ++_epoch;
    setState(() {
      _busy = true;
      _previewOffer = null;
      _previewResult = null;
      _message = null;
    });
    final result = await _review.confirmPreview(offer, previewPlatform);
    if (!_current(epoch)) return;
    setState(() {
      _busy = false;
      _previewResult = result;
      _message = switch (result.status) {
        StagingHealthPreviewStatus.data => null,
        StagingHealthPreviewStatus.noData => _noData,
        StagingHealthPreviewStatus.denied => 'Steps permission was not granted or was revoked. No records were read.',
        StagingHealthPreviewStatus.unavailable => 'The local preview could not be verified. No data was retained.',
        StagingHealthPreviewStatus.cancelled => 'The preview was cancelled. No data was retained.',
      };
      if (result.status == StagingHealthPreviewStatus.denied) {
        _permissionGranted = false;
      }
    });
  }

  Future<void> _revoke() async {
    if (_busy) return;
    final epoch = ++_epoch;
    setState(() {
      _busy = true;
      _promptOffer = null;
      _reviewOffer = null;
      _previewOffer = null;
      _previewResult = null;
      _permissionGranted = false;
    });
    await widget.platform.cancel();
    final result = await _review.revokeReview();
    if (!_current(epoch)) return;
    setState(() {
      _busy = false;
      _reviewComplete = false;
      _message = result == null
          ? 'Local review closed. Server revocation could not be verified. Revoke Android Steps permission in Health Connect settings.'
          : 'Staging review revoked. To remove Android Steps permission, open Health Connect settings → App permissions → Tabs Staging.';
    });
  }

  @override
  void dispose() {
    PatternsCacheSession.authChanges.removeListener(_authChanged);
    WidgetsBinding.instance.removeObserver(this);
    _epoch++;
    unawaited(widget.platform.cancel());
    _review.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final review = _reviewOffer;
    final prompt = _promptOffer;
    final preview = _previewOffer;
    final count = _previewResult?.steps;
    return AlertDialog(
      title: const Text('Test Health Connect'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'This is a staging-only Steps test. It does not import tracker records, '
              'sync health data or share health information with AI.',
            ),
            if (review != null) ...[
              const SizedBox(height: 16),
              Text(review.copy),
            ],
            if (prompt != null) ...[
              const SizedBox(height: 16),
              Text(prompt.copy),
            ],
            if (preview != null) ...[
              const SizedBox(height: 16),
              Text('$_previewLabel · last 24 hours'),
              Text(preview.copy),
            ],
            if (count != null) ...[
              const SizedBox(height: 16),
              Text('$_previewLabel · last 24 hours'),
              Text('$count', style: Theme.of(context).textTheme.headlineMedium),
              const Text('Local preview only. Not saved or synced.'),
            ],
            if (_message != null) ...[
              const SizedBox(height: 16),
              Text(_message!),
            ],
            if (_busy) ...[
              const SizedBox(height: 16),
              const LinearProgressIndicator(),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        if (_reviewComplete && !_busy)
          TextButton(
            onPressed: _revoke,
            child: const Text('Revoke review'),
          ),
        if (!_busy)
          FilledButton(
            onPressed: review != null
                ? _acceptReview
                : prompt != null
                    ? _acceptPrompt
                    : preview != null
                        ? _acceptPreview
                        : _canPreview && _permissionGranted && _reviewComplete
                            ? _beginPreview
                            : _start,
            child: Text(review != null
                ? 'Review and continue'
                : prompt != null
                    ? 'Open Steps permission dialog'
                    : preview != null
                        ? 'Show local Steps preview'
                        : _canPreview && _permissionGranted && _reviewComplete
                            ? 'Preview steps locally'
                            : 'Start permission test'),
          ),
      ],
    );
  }
}
