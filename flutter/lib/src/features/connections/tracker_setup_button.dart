import 'package:flutter/material.dart';

import '../../theme/notel_colors.dart';

enum HealthPickerSource { phone, oura, googleHealth, garmin, galaxy, withings }

/// The verifier may return detected only from a nonempty read of this exact
/// source, never merely from a permission grant or data from another source.
enum HealthPickerEvidence { unverified, noData, detected }

typedef HealthPickerVerifier = Future<HealthPickerEvidence> Function(
  HealthPickerSource source,
);

/// The same source choices and order are presented even when setup differs
/// by phone. The actual platform permission request stays with the caller.
class UniversalHealthPicker extends StatelessWidget {
  const UniversalHealthPicker({
    super.key,
    required this.isIOS,
    required this.canRequest,
    required this.isConnected,
    required this.unavailable,
    required this.onContinue,
    required this.onSkip,
    this.verifySource,
  });

  final bool isIOS;
  final bool canRequest;

  /// Whether the phone hub is ready for reads, not vendor-specific evidence.
  final bool isConnected;
  final bool unavailable;
  final Future<void> Function() onContinue;
  final VoidCallback onSkip;
  final HealthPickerVerifier? verifySource;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.symmetric(vertical: 20),
            children: [
              Text(
                'Connect health data',
                style: TextStyle(
                  color: NotelColors.textPrimary,
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Choose where you already track your health. '
                'Available features depend on the data source and permissions. '
                'You can choose what your phone shares with Tabs.',
                style: TextStyle(color: NotelColors.textSecondary),
              ),
              const SizedBox(height: 18),
              for (final option in HealthPickerSource.values)
                _SourceRow(
                  option: option,
                  isIOS: isIOS,
                  onTap: () => _openGuide(
                    context,
                    option,
                    isIOS: isIOS,
                    canRequest: canRequest,
                    isConnected: isConnected,
                    unavailable: unavailable,
                    onContinue: onContinue,
                    verifySource: verifySource,
                  ),
                ),
              const SizedBox(height: 8),
              Text(
                'Available data depends on your phone and tracker. '
                'No device needed. You can log by hand and connect later '
                'in Settings → Connected Apps.',
                style: TextStyle(color: NotelColors.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton(
          key: const ValueKey('universal_health_skip'),
          onPressed: onSkip,
          child: Text(isConnected ? 'Continue' : 'Skip for now'),
        ),
      ],
    );
  }
}

/// The same provider guides are available from Settings without replacing
/// the underlying account-bound, platform-specific connection controls.
class TrackerSetupButton extends StatelessWidget {
  const TrackerSetupButton({
    super.key,
    required this.isIOS,
    required this.canRequest,
    required this.onContinue,
  });

  final bool isIOS;
  final bool canRequest;
  final Future<void> Function() onContinue;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    key: const ValueKey('tracker_setup_picker'),
    onPressed: () async {
      final source = await showModalBottomSheet<HealthPickerSource>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: NotelColors.surface,
        builder: (_) => FractionallySizedBox(
          heightFactor: .78,
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                'Set up a wearable',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: NotelColors.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              for (final option in HealthPickerSource.values)
                Builder(
                  builder: (sheetContext) => _SourceRow(
                    option: option,
                    isIOS: isIOS,
                    onTap: () => Navigator.pop(sheetContext, option),
                  ),
                ),
            ],
          ),
        ),
      );
      if (source != null && context.mounted) {
        await _openGuide(
          context,
          source,
          isIOS: isIOS,
          canRequest: canRequest,
          isConnected: false,
          unavailable: false,
          onContinue: onContinue,
        );
      }
    },
    icon: const Icon(Icons.watch_outlined),
    label: const Text('Set up a wearable'),
  );
}

String _name(HealthPickerSource option) => switch (option) {
  HealthPickerSource.phone => 'Use my phone’s health data',
  HealthPickerSource.oura => 'Oura Ring',
  HealthPickerSource.googleHealth => 'Pixel Watch or Fitbit',
  HealthPickerSource.garmin => 'Garmin',
  HealthPickerSource.galaxy => 'Galaxy Watch',
  HealthPickerSource.withings => 'Withings',
};

class _SourceRow extends StatelessWidget {
  const _SourceRow({
    required this.option,
    required this.isIOS,
    required this.onTap,
  });

  final HealthPickerSource option;
  final bool isIOS;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final image = switch (option) {
      // Use only the current platform's authorized brand artwork.
      HealthPickerSource.phone => isIOS ? 'apple_health' : 'health_connect',
      HealthPickerSource.oura => 'oura',
      HealthPickerSource.googleHealth => 'google_health',
      HealthPickerSource.garmin => 'garmin_connect',
      HealthPickerSource.galaxy => 'samsung_health',
      HealthPickerSource.withings => null,
    };
    final subtitle = switch (option) {
      HealthPickerSource.phone => 'Apple Health or Health Connect',
      HealthPickerSource.oura => 'Oura app',
      HealthPickerSource.googleHealth => 'Google Health app',
      HealthPickerSource.garmin => 'Garmin Connect app',
      HealthPickerSource.galaxy => 'Samsung Health app',
      HealthPickerSource.withings => 'Withings app',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        child: ListTile(
          key: ValueKey('health_source_${option.name}'),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: NotelColors.cardBorder),
          ),
          leading: image == null
              ? const Icon(Icons.monitor_weight_outlined, size: 36)
              : Image.asset(
                  'assets/health_providers/$image.png',
                  width: 36,
                  height: 36,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) =>
                      const Icon(Icons.monitor_heart_outlined),
                ),
          title: Text(
            _name(option),
            style: TextStyle(color: NotelColors.textPrimary),
          ),
          subtitle: Text(
            subtitle,
            style: TextStyle(color: NotelColors.textSecondary),
          ),
          trailing: Icon(Icons.chevron_right, color: NotelColors.textSecondary),
          onTap: onTap,
        ),
      ),
    );
  }
}

/// The same per-provider setup guide the onboarding picker opens,
/// reachable from Settings → Connected Apps (Dec 26, 2026). It is the
/// SAME sheet: the guide text, the support rules and the connect
/// hand-off all stay in [_openGuide].
Future<void> showHealthSourceGuide(
  BuildContext context,
  HealthPickerSource source, {
  required bool isIOS,
  required bool canRequest,
  required bool isConnected,
  required bool unavailable,
  required Future<void> Function() onContinue,
  HealthPickerVerifier? verifySource,
}) => _openGuide(
  context,
  source,
  isIOS: isIOS,
  canRequest: canRequest,
  isConnected: isConnected,
  unavailable: unavailable,
  onContinue: onContinue,
  verifySource: verifySource,
);

/// The provider's display name, shared with Settings → Connected Apps.
String healthSourceName(HealthPickerSource option) => _name(option);

Future<void> _openGuide(
  BuildContext context,
  HealthPickerSource source, {
  required bool isIOS,
  required bool canRequest,
  required bool isConnected,
  required bool unavailable,
  required Future<void> Function() onContinue,
  HealthPickerVerifier? verifySource,
}) async {
  final hub = isIOS ? 'Apple Health' : 'Health Connect';
  final supported =
      !unavailable &&
      !(isIOS &&
          (source == HealthPickerSource.galaxy ||
              source == HealthPickerSource.withings));
  final description = switch (source) {
    HealthPickerSource.phone =>
      isIOS
          ? 'Apple Watch and other compatible apps can share records with Tabs through Apple Health.'
          : 'Compatible apps and devices can share records with Tabs through Android Health Connect.',
    HealthPickerSource.oura =>
      'In the Oura app, open Settings, then Data sharing. Turn on $hub and choose what Oura can write.',
    HealthPickerSource.googleHealth =>
      isIOS
          ? 'Fitbit: in the Google Health app, enable sharing to Apple Health and allow the types you want Google Health to write. Pixel Watch does not pair with iPhone.'
          : 'In Google Health, enable Health Connect under connected apps. Allow Google Health to write the metrics you want to share.',
    HealthPickerSource.garmin =>
      isIOS
          ? 'Enable Garmin Connect sharing to Apple Health, then sync the device in Garmin Connect.'
          : 'On Android 14 or later, open Garmin Connect and turn on Health Connect. Then sync your device in Garmin Connect.',
    HealthPickerSource.galaxy =>
      isIOS
          ? 'Tabs does not have a supported Galaxy Watch import route on iPhone. Choose another source or log by hand.'
          : 'In Samsung Health, open Settings, then Health Connect. Allow Samsung Health to write data and sync your watch to your phone.',
    HealthPickerSource.withings =>
      isIOS
          ? 'The dedicated Withings readings view is not available on this phone.'
          : 'In the Withings app, open Profile → Settings → Export health data to Health Connect. Choose the categories to share. Withings may require Withings+ for accounts created on or after October 13, 2026. Actual readings depend on your device, subscription, exported categories and permissions. For additional Withings readings already exported to Health Connect, open Tools → Key Metrics in Tabs.',
  };
  final proceed = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: NotelColors.surface,
    builder: (_) => _GuideSheet(
      source: source,
      hub: hub,
      description: description,
      supported: supported,
      unavailable: unavailable,
      canRequest: canRequest,
      isConnected: isConnected,
      verifySource: verifySource,
    ),
  );
  if (proceed == true && supported && canRequest && context.mounted) {
    await onContinue();
  }
}

class _GuideSheet extends StatefulWidget {
  const _GuideSheet({
    required this.source,
    required this.hub,
    required this.description,
    required this.supported,
    required this.unavailable,
    required this.canRequest,
    required this.isConnected,
    required this.verifySource,
  });

  final HealthPickerSource source;
  final String hub;
  final String description;
  final bool supported;
  final bool unavailable;
  final bool canRequest;
  final bool isConnected;
  final HealthPickerVerifier? verifySource;

  @override
  State<_GuideSheet> createState() => _GuideSheetState();
}

class _GuideSheetState extends State<_GuideSheet> {
  var _evidence = HealthPickerEvidence.unverified;
  var _checking = false;

  Future<void> _check() async {
    final verify = widget.verifySource;
    if (verify == null || _checking) return;
    setState(() => _checking = true);
    var next = HealthPickerEvidence.unverified;
    try {
      next = await verify(widget.source);
    } catch (_) {
      // An error is not evidence of absent data or a working connection.
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      _evidence = next;
    });
  }

  @override
  Widget build(BuildContext context) {
    final status = widget.unavailable
        ? '${widget.hub} is unavailable on this phone.'
        : !widget.supported
        ? 'Not supported on this phone.'
        : switch (_evidence) {
            HealthPickerEvidence.detected =>
              'Recent data from this source detected.',
            HealthPickerEvidence.noData =>
              'No recent data detected from this source.',
            HealthPickerEvidence.unverified =>
              widget.isConnected
                  ? 'Phone access is available. Data from this source hasn’t been verified.'
                  : 'Setup instructions only. No data from this source has been verified.',
          };
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _name(widget.source),
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 22,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 12),
          Text(
            widget.description,
            style: TextStyle(color: NotelColors.textPrimary),
          ),
          const SizedBox(height: 12),
          Text(status, style: TextStyle(color: NotelColors.textSecondary)),
          if (widget.supported &&
              widget.source != HealthPickerSource.phone) ...[
            const SizedBox(height: 8),
            Text(
              'Tabs reads what your tracker shares with ${widget.hub}. '
              'This does not link your vendor account.',
              style: TextStyle(color: NotelColors.textSecondary),
            ),
          ],
          const SizedBox(height: 16),
          if (widget.supported && widget.canRequest)
            FilledButton(
              key: const ValueKey('health_picker_permission'),
              onPressed: () => Navigator.pop(context, true),
              child: Text('Continue to ${widget.hub}'),
            ),
          if (widget.supported &&
              widget.isConnected &&
              widget.verifySource != null)
            OutlinedButton(
              onPressed: _checking ? null : _check,
              child: Text(_checking ? 'Checking…' : 'Check for data'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(
              widget.supported && widget.canRequest ? 'Not now' : 'Done',
            ),
          ),
        ],
      ),
    );
  }
}
