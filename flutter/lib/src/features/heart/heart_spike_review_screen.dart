import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_data.dart';
import 'package:tabs_lab/src/data/spike_report_pdf.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/widgets/app_snack_bar.dart';

/// Round 25 — Spike Review, port of native `HeartSpikeReviewScreen.kt`.
///
/// Same data as the Heart tab (the selected date's intraday series,
/// passed in — native shares the FitbitViewModel state the same way).
/// The review, Heart card, sync and PDF share the canonical event rule:
/// readings at or above 100 bpm grouped across at most five minutes
/// between high readings.
///
/// Round 67 — the top-bar PDF download action deferred in Round 25
/// is now built on the Round 66 pure-Dart PDF stack:
/// `spike_report_pdf.dart` ports native `PdfExporter.exportSpikesToPdf`
/// (using the same canonical event grouping as this screen). The saved copy lands in the app documents
/// directory (the R66 divergence — native writes to Downloads via
/// MediaStore) and the same bytes are offered via the share sheet
/// from the saved SnackBar's Share action.
///
/// Juno copy ruling (JUNO-COPY.md §4, BINDING, Nov 24, 2026) — the
/// detail-unavailable line for a day whose series is empty. Verbatim;
/// the only substitution anywhere in §4 is the stored integer in
/// [spikeReviewStoredCountLine].
const spikeReviewDetailUnavailableLine =
    "Reading-by-reading detail isn't available for this day, so there's no list to show here.";

/// Old or incomplete saved detail that cannot be reconciled exactly
/// to the saved card is never presented as a verified full event list.
const spikeReviewIncompatibleDetailLine =
    'Saved detail could not be reconciled to the recorded total. '
    'Use the saved spike count for this day; the available event list may differ.';

/// Juno §4 line 1 — the stored spike count, plain integer, no other
/// substitution.
String spikeReviewStoredCountLine(int spikeCount) =>
    'Spike count saved for this day: $spikeCount';

/// Juno F5 ruling (BINDING, Dec 2, 2026) — the saved-events state
/// for a summary-only day whose store row carries saved spike
/// events: section header, verbatim.
const spikeReviewSavedEventsHeader = 'Saved Events';

/// Juno ruling (Heart History Cache, Dec 6, 2026) — the
/// saved-events intro pair for a finalized DETAIL day, whose
/// events come from its stored detail bundle (the day's one
/// completed fetch, computed and stored at finalize time)
/// rather than from a stored summary (JUNO-RULING.md in
/// build-heart-history-cache). The first sentence is
/// byte-identical to the F5 pair — the raw samples are not
/// kept, only buckets, summaries, and events, so no
/// surrounding-readings expansion exists — and the second
/// sentence changes only the provenance: "stored detail" is
/// the plain-language name for the day's stored detail
/// bundle, against the summary-only state's "summary". The
/// header stays [spikeReviewSavedEventsHeader]: it names the
/// presentation, not the provenance.
const spikeReviewSavedDetailIntroPlural =
    "Reading-by-reading detail isn't available for this day. "
    'The spikes below were saved with the day\'s stored detail.';
const spikeReviewSavedDetailIntroSingular =
    "Reading-by-reading detail isn't available for this day. "
    'The spike below was saved with the day\'s stored detail.';

/// Juno F5 ruling — the saved-events intro line, plural form
/// (2 or more saved events rendered). Verbatim; ASCII apostrophes.
const spikeReviewSavedIntroPlural =
    "Reading-by-reading detail isn't available for this day. "
    "The spikes below were saved with the day's summary.";

/// Juno F5 ruling — the saved-events intro line, singular form
/// (exactly 1 saved event rendered). Verbatim.
const spikeReviewSavedIntroSingular =
    "Reading-by-reading detail isn't available for this day. "
    "The spike below was saved with the day's summary.";

/// Founder rule: samples arrive already valid-filtered by the caller,
/// and every derivation here re-filters (bpm ≤ 0 never renders).
class HeartSpikeReviewScreen extends StatefulWidget {
  final List<HrSample> samples;

  /// The rendered Heart day this review was opened from (Heart
  /// store-first fix): when the day's data is a stored summary with
  /// no intraday series, the summary's spike count rides here so
  /// the review can show the stored count instead of wording an
  /// empty list as an all-clear. Also passed when a series exists
  /// (the count then agrees with detection by construction and is
  /// unused). Null when the caller holds no stored summary for the
  /// date — the review then renders the no-count detail-unavailable
  /// variant for an empty series (Juno §4).
  final HeartDayData? heartData;

  /// The stored summary's spike count for [dateStr], when the
  /// caller holds one (see [heartData]). Kept as a separate scalar
  /// so tests and future callers can state the stored truth without
  /// building a full [HeartDayData].
  final int? storedSpikeCount;

  /// The selected date (`yyyy-MM-dd`) the samples belong to — native
  /// passes `state.selectedHeartRateDate` to the exporter the same
  /// way. Null in tests/previews: the export then derives the date
  /// from the first valid sample (or today when there are none).
  final String? dateStr;

  /// Test seams (Round 66 pattern): production saves into the app
  /// documents directory and shares via Printing.sharePdf.
  final Future<String> Function(List<int> bytes, String fileName)?
      savePdf;
  final Future<void> Function(List<int> bytes, String fileName)?
      sharePdf;

  /// Test seam for the PDF's "Exported:" stamp.
  final DateTime Function()? now;

  const HeartSpikeReviewScreen({
    super.key,
    required this.samples,
    this.dateStr,
    this.heartData,
    this.storedSpikeCount,
    this.savePdf,
    this.sharePdf,
    this.now,
  });

  /// The stored spike count that governs the empty-series state:
  /// the explicit scalar wins, then the handed-in day's stored
  /// summary (its stored count, or its series-derived card count
  /// when the day was built from a stored row).
  int? get effectiveStoredSpikeCount => heartData?.finalizedDetail == true
      ? heartData!.spikesCard.spikeCount
      : storedSpikeCount ?? heartData?.storedSpikeCount;

  @override
  State<HeartSpikeReviewScreen> createState() =>
      _HeartSpikeReviewScreenState();
}

class _HeartSpikeReviewScreenState extends State<HeartSpikeReviewScreen> {
  int? _expandedIndex;
  bool _exporting = false;
  late List<HrSample> _valid;
  late List<SpikeEvent> _spikes;
  List<HrSample> _expandedReadings = const [];
  List<HrSample> _expandedPlot = const [];

  @override
  void initState() {
    super.initState();
    _prepareReview();
  }

  @override
  void didUpdateWidget(covariant HeartSpikeReviewScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.samples, widget.samples) ||
        !identical(oldWidget.heartData, widget.heartData) ||
        oldWidget.dateStr != widget.dateStr) {
      _prepareReview();
    }
  }

  void _prepareReview() {
    final day = widget.heartData;
    if (day != null && identical(day.samples, widget.samples)) {
      // Heart already sorted and examined this exact day's sample list.
      _valid = day.samples;
      _spikes = day.spikeEvents;
    } else {
      _valid = validHrSamples(widget.samples);
      _spikes = detectSpikeEvents(_valid);
    }
    _expandedIndex = null;
    _expandedReadings = const [];
    _expandedPlot = const [];
  }

  void _toggleSpike(int index, SpikeEvent spike) {
    final open = _expandedIndex != index;
    final readings = open
        ? spikeContextReadingsFromSorted(_valid, spike)
        : const <HrSample>[];
    // Only the tiny sparkline is reduced. The reading count, displayed
    // raw rows, event detection, and PDF still use original samples.
    final plot = readings.length > 160
        ? downsampleHrForChart(readings, 160)
        : readings;
    setState(() {
      _expandedIndex = open ? index : null;
      _expandedReadings = readings;
      _expandedPlot = plot;
    });
  }

  String get _exportDateStr {
    if (widget.dateStr != null) return widget.dateStr!;
    final valid = validHrSamples(widget.samples);
    final anchor = valid.isNotEmpty
        ? DateTime.fromMillisecondsSinceEpoch(valid.first.timeMs)
        : (widget.now?.call() ?? DateTime.now());
    return '${anchor.year.toString().padLeft(4, '0')}-'
        '${anchor.month.toString().padLeft(2, '0')}-'
        '${anchor.day.toString().padLeft(2, '0')}';
  }

  Future<String> _defaultSave(List<int> bytes, String fileName) async {
    // R66 divergence: native saves this PDF to Downloads via
    // MediaStore; the Lab's saved copy lands in the app documents
    // directory and the share sheet shares the same bytes.
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  Future<void> _exportPdf() async {
    if (_exporting) return;
    final valid = validHrSamples(widget.samples);
    final events = detectSpikePdfEvents(valid);
    if (events.isEmpty) {
      // Native Toast text, verbatim.
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(duration: kAppSnackBarDuration, content: Text('No spike events to export')),
      );
      return;
    }
    setState(() => _exporting = true);
    try {
      final dateStr = _exportDateStr;
      final bytes = await buildSpikeReportPdfBytes(
        samples: valid,
        dateStr: dateStr,
        exportedAt: widget.now?.call() ?? DateTime.now(),
      );
      final fileName = spikePdfFileName(dateStr);
      final saveFn = widget.savePdf ?? _defaultSave;
      await saveFn(bytes, fileName);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          duration: kAppSnackBarDuration,
          persist: false,
          content: const Text('Spike report saved'),
          action: SnackBarAction(
            label: 'Share',
            onPressed: () {
              final shareFn = widget.sharePdf ??
                  (b, name) => Printing.sharePdf(
                      bytes: Uint8List.fromList(b), filename: name);
              shareFn(bytes, fileName);
            },
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            duration: kAppSnackBarDuration,
            content: Text('Export failed unexpectedly. Try again.')),
      );
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final spikes = _spikes;
    // Juno §4 BINDING all-clear gate: an empty valid series is an
    // UNEXAMINED day. The header's zero-spike claims and the
    // all-clear empty state may render ONLY when the series is
    // non-empty AND detection on it found 0 events. An unexamined
    // day renders the detail-unavailable state instead, with the
    // "0 Significant Spikes Detected" header suppressed entirely.
    final examined = _valid.isNotEmpty;
    // Juno F5 ruling: an unexamined day whose handed-in day data
    // is a stored summary carrying saved spike events renders the
    // saved-events state instead of the §4 state. A series-derived
    // day never reaches this list with an empty series (detection
    // on no samples finds no events), and the saved list never
    // merges into the live list.
    // Heart History Cache (Dec 6, 2026): a finalized DETAIL
    // day takes the same saved-events list — its raw samples
    // were not kept, so there is nothing to examine reading
    // by reading; these are the bundle's stored events, never
    // re-derived from bucket points (ACCEPTANCE D6).
    final savedEventsRaw = !examined &&
            ((widget.heartData?.storedSummaryOnly ?? false) ||
                (widget.heartData?.finalizedDetail ?? false))
        ? widget.heartData!.spikeEvents
        : const <SpikeEvent>[];
    // Finalized details contain the full saved review extents. Old
    // builds used a shorter gap; only reconcile when the real extents
    // exactly reproduce the same stored canonical card count/peak.
    final finalized = !examined && widget.heartData?.finalizedDetail == true;
    final reconciled = finalized
        ? reconcileFinalizedSpikeEvents(savedEventsRaw, widget.heartData!.spikesCard)
        : null;
    final savedEvents = reconciled ?? savedEventsRaw;
    final incompatibleSavedDetail = finalized && reconciled == null;

    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back,
              color: NotelColors.textSecondary),
          tooltip: 'Back',
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Spike Review',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        // Native top-bar action (HeartSpikeReviewScreen.kt): the
        // Download icon in the primary tint runs the PDF export.
        actions: [
          IconButton(
            icon: const Icon(Icons.download, color: NotelColors.primary),
            tooltip: 'Download spike report',
            onPressed: _exporting ? null : _exportPdf,
          ),
        ],
      ),
      body: examined && spikes.isNotEmpty
          ? ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              itemCount: spikes.length + 1,
              itemBuilder: (_, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _headerCard(spikes.length),
                      const SizedBox(height: 16),
                      Text(
                        'Detected Events',
                        style: TextStyle(
                          color: NotelColors.textSecondary,
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                  );
                }
                return Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: _spikeCard(index - 1, spikes[index - 1]),
                );
              },
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!examined && savedEvents.isNotEmpty)
                    _savedEventsState(savedEvents, incompatible: incompatibleSavedDetail)
                  else if (!examined)
                    _detailUnavailableState(incompatible: incompatibleSavedDetail)
                  else ...[
                    _headerCard(0),
                    const SizedBox(height: 16),
                    _emptyState(),
                  ],
                ],
              ),
            ),
    );
  }

  // Native summary header card: error-tinted when spikes exist.
  Widget _headerCard(int count) {
    final hasSpikes = count > 0;
    return Container(
      decoration: BoxDecoration(
        // Heart polish (Dec 2026): plain card, no red wash.
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.cardBorder),
      ),
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: NotelColors.error.withValues(alpha: 0.14),
              shape: BoxShape.circle,
              border: Border.all(
                color: NotelColors.error.withValues(alpha: 0.28),
              ),
            ),
            alignment: Alignment.center,
            child: Icon(Icons.whatshot,
                color: NotelColors.error, size: 24),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$count Significant Spikes Detected',
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  hasSpikes
                      ? 'Showing heart rate spikes ≥100 bpm for this day'
                      : 'No spikes ≥100 bpm recorded for this time range',
                  style: TextStyle(
                    color: NotelColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Juno F5 ruling — the saved-events state for an UNEXAMINED day
  /// whose stored summary carries saved spike events: the §4
  /// stored-count line when a count exists and is > 0, the F5
  /// intro line (never the §4 detail line — its "no list" clause
  /// would be false here), the `Saved Events` header, and one
  /// non-tappable card per saved event in stored order. No header
  /// card, no all-clear, no total stated anywhere: the number of
  /// cards is the size of the saved top list, never a spike count.
  Widget _savedEventsState(List<SpikeEvent> events, {required bool incompatible}) {
    final stored = widget.effectiveStoredSpikeCount;
    final resting = widget.heartData?.storedRestingHrBpm;
    // Heart History Cache (Dec 6, 2026): a finalized DETAIL
    // day's events carry the detection's own jump — computed
    // from the day's full series against its p10 baseline at
    // finalize time — so the jump renders for them on its own
    // truth, not on the F5 resting stand-in below.
    final fromDetail = widget.heartData?.finalizedDetail ?? false;
    // F5 §2 jump condition: the jump renders only against a real
    // stored resting value; the fromStoredSummary baseline
    // placeholder of 0 is not data.
    final showJump = fromDetail || (resting != null && resting > 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (stored != null && (stored > 0 || fromDetail)) ...[
          Text(
            spikeReviewStoredCountLine(stored),
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontWeight: FontWeight.bold,
              fontSize: 18,
            ),
          ),
          const SizedBox(height: 4),
        ],
        Text(
          // Juno (Heart History Cache, Dec 6, 2026): the
          // provenance sentence names where the events were
          // saved — the day's stored detail for a finalized
          // detail day, its summary for a summary day. The
          // first sentence is shared, byte-identical.
          events.length == 1
              ? (fromDetail
                  ? spikeReviewSavedDetailIntroSingular
                  : spikeReviewSavedIntroSingular)
              : (fromDetail
                  ? spikeReviewSavedDetailIntroPlural
                  : spikeReviewSavedIntroPlural),
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 13,
          ),
        ),
        if (incompatible) ...[
          const SizedBox(height: 8),
          const Text(spikeReviewIncompatibleDetailLine),
        ],
        const SizedBox(height: 16),
        Text(
          spikeReviewSavedEventsHeader,
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 16),
        for (var i = 0; i < events.length; i++) ...[
          _savedSpikeCard(i, events[i], showJump: showJump),
          if (i < events.length - 1) const SizedBox(height: 16),
        ],
      ],
    );
  }

  /// Juno F5 ruling §2 — one saved-event card: the live card's
  /// shell, showing only stored truth — start time (never a
  /// range; the converted end is derived, not a stored reading),
  /// duration (no source segment; no per-event source is stored),
  /// peak, and the jump when a real stored resting baseline
  /// exists. Not tappable: there are no surrounding readings to
  /// expand into.
  Widget _savedSpikeCard(int index, SpikeEvent spike,
      {required bool showJump}) {
    return Container(
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.cardBorder),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Container(
              decoration: BoxDecoration(
                color: NotelColors.error.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(8),
              ),
              padding: const EdgeInsets.symmetric(
                  horizontal: 8, vertical: 4),
              child: Text(
                '#${index + 1}',
                style: TextStyle(
                  color: NotelColors.error,
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    formatHrTime(spike.startTimeMs),
                    style: TextStyle(
                      color: NotelColors.textPrimary,
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${spike.durationMins}m duration',
                    style: TextStyle(
                      color: NotelColors.textSecondary,
                      fontSize: 11,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '${spike.peakBpm} bpm',
                  style: TextStyle(
                    color: NotelColors.error,
                    fontWeight: FontWeight.w900,
                    fontSize: 15,
                  ),
                ),
                if (showJump) ...[
                  const SizedBox(height: 2),
                  Text(
                    '+${spike.jumpDelta} jump',
                    style: TextStyle(
                      color: NotelColors.textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// Juno §4 — the detail-unavailable state for an UNEXAMINED day
  /// (empty series). With a stored count > 0 the count line renders
  /// above the detail line; with a stored count of 0 or no stored
  /// summary, the detail line renders alone. No header card, no
  /// zero-spike claim, no all-clear — see the gate in [build].
  Widget _detailUnavailableState({required bool incompatible}) {
    final stored = widget.effectiveStoredSpikeCount;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          Icon(Icons.info_outline,
              color: NotelColors.textSecondary, size: 48),
          const SizedBox(height: 12),
          if (stored != null && (stored > 0 || widget.heartData?.finalizedDetail == true)) ...[
            Text(
              spikeReviewStoredCountLine(stored),
              style: TextStyle(
                color: NotelColors.textPrimary,
                fontWeight: FontWeight.bold,
                fontSize: 18,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 4),
          ],
          if (incompatible) ...[
            const Text(spikeReviewIncompatibleDetailLine),
            const SizedBox(height: 8),
          ],
          Text(
            spikeReviewDetailUnavailableLine,
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 13,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  /// The all-clear. Juno §4 BINDING: renders ONLY from [build]'s
  /// examined-and-zero-events branch — a non-empty series was
  /// actually examined and detection found 0 events.
  Widget _emptyState() {
    return Padding(
      padding: EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          Icon(Icons.check_circle, color: NotelColors.success, size: 48),
          SizedBox(height: 12),
          Text(
            'No detected spike events',
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontWeight: FontWeight.bold,
              fontSize: 18,
            ),
          ),
          SizedBox(height: 4),
          Text(
            'No readings met the ≥100 bpm event threshold in this examined series.',
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 13,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _spikeCard(int index, SpikeEvent spike) {
    final expanded = _expandedIndex == index;
    final startStr = formatHrTime(spike.startTimeMs);
    final endStr = formatHrTime(spike.endTimeMs);
    final timeLabel =
        spike.startTimeMs == spike.endTimeMs ? startStr : '$startStr - $endStr';
    final contextReadings = expanded ? _expandedReadings : const <HrSample>[];

    return Container(
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.cardBorder),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _toggleSpike(index, spike),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      decoration: BoxDecoration(
                        color: NotelColors.error.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      child: Text(
                        '#${index + 1}',
                        style: TextStyle(
                          color: NotelColors.error,
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            timeLabel,
                            style: TextStyle(
                              color: NotelColors.textPrimary,
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${spike.durationMins}m duration  •  ${spike.source}',
                            style: TextStyle(
                              color: NotelColors.textSecondary,
                              fontSize: 11,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '${spike.peakBpm} bpm',
                          style: TextStyle(
                            color: NotelColors.error,
                            fontWeight: FontWeight.w900,
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '+${spike.jumpDelta} jump',
                          style: TextStyle(
                            color: NotelColors.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                if (expanded) ...[
                  const SizedBox(height: 14),
                  Divider(height: 1, color: NotelColors.divider),
                  const SizedBox(height: 12),
                  Text(
                    'Surrounding Context (${contextReadings.length} data points):',
                    style: TextStyle(
                      color: NotelColors.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  // Heart polish (Dec 2026): the readings around the
                  // spike drawn as a small line, the 100 bpm spike
                  // threshold dashed, above the first readings.
                  if (contextReadings.length >= 2) ...[
                    SizedBox(
                      height: 64,
                      child: CustomPaint(
                        size: Size.infinite,
                        painter: SpikeContextSparkPainter(
                          readings: _expandedPlot,
                          line: NotelColors.error,
                          guide: NotelColors.divider,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  for (final r in contextReadings.take(8)) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          formatHrTime(r.timeMs),
                          style: TextStyle(
                            color: NotelColors.textSecondary,
                            fontSize: 12,
                          ),
                        ),
                        Text(
                          '${r.bpm} bpm',
                          style: TextStyle(
                            color: r.bpm >= 100
                                ? NotelColors.error
                                : NotelColors.textPrimary,
                            fontSize: 12,
                            fontWeight: r.bpm >= 100
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Heart polish (Dec 2026): the spike's surrounding readings as a
/// small line chart with the 100 bpm threshold dashed. Display only;
/// every point is a real reading from [spikeContextReadings].
class SpikeContextSparkPainter extends CustomPainter {
  final List<HrSample> readings;
  final Color line;
  final Color guide;

  const SpikeContextSparkPainter({
    required this.readings,
    required this.line,
    required this.guide,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (readings.length < 2) return;
    final t0 = readings.first.timeMs;
    final t1 = readings.last.timeMs;
    var lo = readings.first.bpm, hi = readings.first.bpm;
    for (final r in readings) {
      if (r.bpm < lo) lo = r.bpm;
      if (r.bpm > hi) hi = r.bpm;
    }
    final yLo = (lo < 100 ? lo : 100) - 4;
    final yHi = (hi > 100 ? hi : 100) + 4;
    double x(int t) =>
        t1 == t0 ? size.width / 2 : (t - t0) / (t1 - t0) * size.width;
    double y(num v) => size.height - (v - yLo) / (yHi - yLo) * size.height;
    final gy = y(100);
    final dash = Paint()
      ..color = guide
      ..strokeWidth = 1;
    for (var dx = 0.0; dx < size.width; dx += 8) {
      canvas.drawLine(Offset(dx, gy), Offset(dx + 4, gy), dash);
    }
    final path = Path()
      ..moveTo(x(readings.first.timeMs), y(readings.first.bpm));
    for (final r in readings.skip(1)) {
      path.lineTo(x(r.timeMs), y(r.bpm));
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant SpikeContextSparkPainter old) =>
      old.readings != readings || old.line != line || old.guide != guide;
}
