import 'package:flutter/material.dart';
import 'package:tabs_lab/src/features/tools/coach_mascot.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Prefer a Tabs action when the app can handle it itself.
const String banditTabsFirstPolicy = '''
For this conversation, prefer Tabs itself over external apps.
For daily check-ins or a prompt to track something, suggest logging in Tabs or
a Tabs reminder. If a reminder time is missing, ask for it before drafting.
For a Tabs reminder, use the existing PROPOSE_REMINDER format. For a suggested
log, show a draft first. Never say an action happened before an approval result.
Only suggest Google Calendar for requests explicitly about the user’s
calendar. If they ask for Google Calendar and it is not connected, explain how
to connect it from Tabs Settings. Do not redirect daily check-ins to Calendar.
''';

bool banditExplicitCalendarRequest(String text) => RegExp(
  r'\b(calendar|calendar invite|on my schedule)\b', caseSensitive: false,
).hasMatch(text);

/// Display metadata only. A model-written claim is never treated as a source.
class CoachEvidence {
  const CoachEvidence(this.source, this.status, this.startDate, this.endDate,
      this.recordCount, this.truncated, {this.dateBasis = 'utc', this.coveredDays, this.requestedDays, this.latestRecordDate});

  final String source;
  final String status;
  final String startDate;
  final String endDate;
  final int? recordCount;
  final bool truncated;
  final String dateBasis;
  final int? coveredDays;
  final int? requestedDays;
  final String? latestRecordDate;

  Map<String, Object?> toJson() => {
    'source': source, 'status': status, 'startDate': startDate,
    'endDate': endDate, 'recordCount': recordCount, 'truncated': truncated,
    'coverage': source == 'device_heart_rate_spikes' ? 'device_records_only' : 'synced_records_only', 'dateBasis': dateBasis,
    if (coveredDays != null) 'coveredDays': coveredDays,
    if (requestedDays != null) 'requestedDays': requestedDays,
    if (latestRecordDate != null) 'latestRecordDate': latestRecordDate,
  };

  String? get coverageSummary => coveredDays != null && requestedDays != null
      ? '$coveredDays of $requestedDays days have synced records' : null;

  String get label => switch (source) {
        'logs' => 'Log entries',
        'daily_scores' => 'Daily Score records',
        'heart_rate_spikes' => 'Heart-rate spikes',
        'device_heart_rate_spikes' => 'Heart · on this device',
        _ => 'Records',
      };

  String get summary => source == 'device_heart_rate_spikes'
      ? (recordCount == null ? 'Count unavailable' : '$recordCount recorded spikes')
      : switch (status) {
        'unavailable' => 'Source unavailable',
        'empty' => 'No synced records',
        _ => recordCount == null
            ? 'Synced records'
            : '${truncated ? 'At least ' : ''}$recordCount synced records',
      };

  static List<CoachEvidence> parse(Object? raw) {
    if (raw is! List) return const [];
    final out = <CoachEvidence>[];
    final windows = [
      for (final row in raw.take(6)) ...[
        row,
        if (row is Map && row['comparison'] is Map &&
            (row['comparison'] as Map)['source'] == row['source'])
          row['comparison'],
      ],
    ];
    for (final row in windows.take(6)) {
      if (row is! Map) continue;
      final source = row['source'];
      final status = row['status'];
      final start = row['startDate'];
      final end = row['endDate'];
      final count = row['recordCount'];
      final basis = row['dateBasis'];
      final days = row['coveredDays'];
      final window = row['requestedDays'];
      final latest = row['latestRecordDate'];
      if (source is! String ||
          !const {'logs', 'daily_scores', 'heart_rate_spikes', 'device_heart_rate_spikes'}.contains(source) ||
          status is! String ||
          !const {'available', 'empty', 'unavailable'}.contains(status) ||
          row['coverage'] != (source == 'device_heart_rate_spikes' ? 'device_records_only' : 'synced_records_only') ||
          (basis != 'utc' && basis != 'local') ||
          start is! String ||
          end is! String ||
          !_canonicalDate(start) ||
          !_canonicalDate(end) ||
          start.compareTo(end) > 0 ||
          (count != null && (count is! int || count < 0)) ||
          out.any((entry) => entry.source == source && entry.startDate == start && entry.endDate == end)) {
        continue;
      }
      out.add(CoachEvidence(
          source, status, start, end, count as int?, row['truncated'] == true,
          dateBasis: basis as String,
          coveredDays: days is int && window is int && days >= 0 && days <= window ? days : null,
          requestedDays: window is int && window >= 1 && window <= 30 ? window : null,
          latestRecordDate: latest is String && _canonicalDate(latest) &&
              latest.compareTo(start) >= 0 && latest.compareTo(end) <= 0 ? latest : null));
    }
    return List.unmodifiable(out);
  }

  static bool _canonicalDate(String value) {
    if (!RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(value)) return false;
    final parsed = DateTime.tryParse('${value}T00:00:00Z');
    return parsed?.toIso8601String().startsWith('${value}T') ?? false;
  }
}

class BanditSourceCard extends StatelessWidget {
  const BanditSourceCard({super.key, required this.evidence});

  final CoachEvidence evidence;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 7),
        child: Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.source_outlined, size: 17),
            label: Text('Source: ${evidence.label} · ${evidence.summary}'),
            onPressed: () => showModalBottomSheet<void>(
              context: context,
              builder: (context) => SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(evidence.label,
                          style: Theme.of(context).textTheme.titleLarge),
                      const SizedBox(height: 12),
                      Text(evidence.summary),
                      Text('${evidence.startDate} to ${evidence.endDate}'
                              '${evidence.dateBasis == 'local' ? ' (your time zone)' : ' (UTC)'}'),
                        if (evidence.coverageSummary case final coverage?)
                          Text(coverage),
                        if (evidence.latestRecordDate case final latest?)
                          Text('Most recent record: $latest'),
                      const SizedBox(height: 12),
                      Text(evidence.source == 'device_heart_rate_spikes'
                          ? 'This answer uses the recorded Heart or Health Connect data on this device, not the server’s synced summary.'
                          : 'This lookup only sees synced records. '
                            'It does not include data still on your device.'),
                      const SizedBox(height: 12),
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        child: const Text('Done'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

class BanditWelcome extends StatelessWidget {
  const BanditWelcome({
    super.key,
    required this.onDraft,
    required this.onVisitPrep,
  });

  final ValueChanged<String> onDraft;
  final VoidCallback onVisitPrep;

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          DecoratedBox(
            decoration: BoxDecoration(
              color: NotelColors.surface,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: NotelColors.cardBorder),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  const CoachMascotFigure(
                      height: 75, semanticLabel: '$kCoachName, Tabs Coach'),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text("Hey, I’m $kCoachName.",
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(fontWeight: FontWeight.w800)),
                        const SizedBox(height: 6),
                        Text('What’s on your mind? Ask me about your logs, '
                        'routines, or trends. I’ll ask before saving anything.',
                        style: Theme.of(context).textTheme.bodyLarge),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          _row(Icons.insights_outlined, 'How did my week compare?',
              () => onDraft('Compare my logs, sleep, Daily Scores, and heart-rate spikes '
                  'from the last 7 days with the previous period. '
                  'Tell me which dates and Tabs data you used, and what is missing.')),
          _row(Icons.edit_note, 'What should I log?',
              () => onDraft('Based on my recent entries, suggest one useful '
                  'thing I could log. Don’t save anything yet.')),
          _row(Icons.assignment_outlined, 'Help me prepare for a visit', onVisitPrep),
          _row(Icons.notifications_none, 'Set a daily check-in reminder',
              () => onDraft('Help me set up a daily check-in reminder inside '
                  'Tabs. Ask what time works for me first.')),
        ],
      );

  Widget _row(IconData glyph, String title, VoidCallback tap) => Padding(
        padding: const EdgeInsets.only(top: 7),
        child: Material(
          color: NotelColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(17),
            side: BorderSide(color: NotelColors.cardBorder),
          ),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            leading: Icon(glyph, color: NotelColors.primary),
            title: Text(title, style: const TextStyle(fontSize: 17)),
            trailing: const Icon(Icons.chevron_right),
            onTap: tap,
          ),
        ),
      );
}

Future<String?> showBanditVisitPrep(BuildContext context) {
  const choices = ['Symptoms', 'Sleep', 'Medications'];
  final selected = <String>{'Symptoms', 'Sleep'};
  var days = 30;
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Visit prep', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              const Text('Choose what to include in a draft. Nothing is shared.'),
              for (final label in choices)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(label),
                  value: selected.contains(label),
                  onChanged: (value) => update(() {
                    if (value == true) {
                      selected.add(label);
                    } else {
                      selected.remove(label);
                    }
                  }),
                ),
              Wrap(
                spacing: 10,
                children: [
                  for (final window in [7, 30])
                    ChoiceChip(
                        label: Text('$window days'),
                        selected: days == window,
                        onSelected: (_) => update(() => days = window)),
                ],
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: selected.isEmpty
                    ? null
                    : () => Navigator.of(context).pop(
                        'Draft a visit prep summary from the last $days days '
                        'using only ${selected.map((x) => x.toLowerCase()).join(', ')}. '
                        'Highlight missing data. Do not share or save it.'),
                child: const Text('Use this draft prompt'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
