import 'package:flutter/material.dart';

import '../../theme/notel_colors.dart';

/// Device-specific help for the existing phone health integration.
/// This does not connect a vendor account, request a new data type, or
/// imply the phone hub has delivered any records from the selected device.
class TrackerSetupButton extends StatelessWidget {
  const TrackerSetupButton({
    super.key, required this.isIOS, required this.canRequest,
    required this.onContinue,
  });

  final bool isIOS;
  final bool canRequest;
  final Future<void> Function() onContinue;

  @override
  Widget build(BuildContext context) => TextButton.icon(
    key: const ValueKey('tracker_setup_picker'),
    onPressed: () async {
      final proceed = await showModalBottomSheet<bool>(
        context: context, isScrollControlled: true, useSafeArea: true,
        backgroundColor: NotelColors.surface,
        builder: (_) => _TrackerSetupSheet(isIOS: isIOS, canRequest: canRequest),
      );
      if (proceed == true && context.mounted && canRequest) {
        await onContinue();
      }
    },
    icon: const Icon(Icons.watch_outlined),
    label: const Text('Set up a wearable'),
  );
}

class _Guide {
  const _Guide(this.label, this.instructions);
  final String label;
  final List<String> instructions;
}

class _TrackerSetupSheet extends StatefulWidget {
  const _TrackerSetupSheet({required this.isIOS, required this.canRequest});
  final bool isIOS;
  final bool canRequest;
  @override
  State<_TrackerSetupSheet> createState() => _TrackerSetupSheetState();
}

class _TrackerSetupSheetState extends State<_TrackerSetupSheet> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    final hub = widget.isIOS ? 'Apple Health' : 'Health Connect';
    final guides = [
      _Guide('Oura Ring', [
        'In the Oura app, go to Settings → Data Sharing → $hub.',
        widget.isIOS
            ? 'Turn on Connect to Health and choose what Oura can share.'
            : 'Allow Oura to write the records you want to share.',
        'Come back to Tabs to manage its access to $hub.',
      ]),
      if (widget.isIOS)
        const _Guide('Apple Watch', [
          'Keep your watch paired with this iPhone and check that its data appears in the Health app.',
          'Return to Tabs and choose the Apple Health data you want to share.',
        ])
      else ...[
        const _Guide('Fitbit or Pixel Watch', [
          'In the Google Health app (formerly Fitbit), open Connections and set up Health Connect under Partner apps.',
          'Allow the app to write the records you want to share, then return to Tabs.',
        ]),
        const _Guide('Galaxy Watch or Samsung Health', [
          'In Samsung Health, open Settings → Health Connect and allow sharing.',
          'Open Samsung Health to sync your device, then return to Tabs.',
        ]),
      ],
      _Guide('Garmin', widget.isIOS ? [
        'In Garmin Connect, look under Settings → Connect Apps for Apple Health.',
        'Sync your watch and choose what to share, then return to Tabs.',
      ] : [
        'Garmin sharing to Health Connect requires Android 14 or later.',
        'Enable Health Connect sharing in Garmin Connect and sync your watch, then return to Tabs.',
      ]),
      _Guide('Another tracker or no tracker', [
        'If your tracker app can share data to $hub, turn sharing on there.',
        'Come back to Tabs to choose which data types it can read.',
        'You do not need a tracker to log symptoms, keep notes, or use check-ins.',
      ]),
    ];
    final index = _selected;
    final guide = index == null ? null : guides[index];
    return FractionallySizedBox(
      heightFactor: .88,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 28),
        children: [
          Semantics(header: true, child: Text('Where’s your health data?',
            style: Theme.of(context).textTheme.titleLarge)),
          const SizedBox(height: 10),
          Text('Tabs reads supported records through $hub. Not every score or metric is shared.'),
          const SizedBox(height: 18),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (var i = 0; i < guides.length; i++)
              ChoiceChip(label: Text(guides[i].label), selected: i == index,
                  onSelected: (selected) => setState(() => _selected = selected ? i : null)),
          ]),
          if (guide != null) ...[
            const SizedBox(height: 18),
            for (var i = 0; i < guide.instructions.length; i++)
              Padding(padding: const EdgeInsets.only(bottom: 12),
                  child: Text('${i + 1}. ${guide.instructions[i]}')),
            if (widget.canRequest)
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text('Continue with $hub'),
              ),
          ],
          TextButton(onPressed: () => Navigator.of(context).pop(false),
              child: Text(widget.canRequest ? 'Not now' : 'Done')),
        ],
      ),
    );
  }
}
