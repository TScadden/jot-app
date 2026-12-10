import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'health_data.dart';
import 'heart_data.dart';

/// Heart History Cache package (Dec 6, 2026) — the finalized-
/// day detail store.
///
/// Why this exists (ACCEPTANCE.md in build-heart-history-
/// cache): the instant-load series store finalizes a past day
/// only when a Health Connect read lands CLEAN end to end. A
/// day whose read is partial — the founder's Fitbit days,
/// where windows go missing — never finalizes, so every Heart-
/// screen open re-ran the bounded chunked read (up to 90 s),
/// the header averages waited for that read (the stored
/// summary seed carries no averages), and nothing recorded
/// the day's verdict. A past day's heart data never changes;
/// this store records the verdict of the day's FIRST completed
/// fetch and serves it locally forever:
///
/// - [HeartDayVerdict.detail]: the paint bundle — the minute-
///   bucket chart series, the computed header summaries, the
///   spikes-card inputs, and the spike events, all computed
///   by the existing derivations from the fetch's merged raw
///   series at finalize time (byte-identical to what the read
///   path paints after the same fetch — ACCEPTANCE A2), plus
///   a [HeartDayDetail.partial] flag when the source read was
///   partial so the missing-data banner paints instantly
///   from the cached truth.
/// - [HeartDayVerdict.summaryOnly]: Health Connect was asked
///   once for this finished day and returned no intraday
///   detail; the day paints its stored-summary state (or the
///   examined-empty state) immediately, without another read.
///
/// One JSON file per day under the app support directory —
/// never inside the health-history blob. Owner-bound like
/// every other health store: a differing or missing account
/// owner drops the stored bundles, never serves them.
///
/// Zero rule: only valid samples (bpm > 0) ever feed a
/// bundle; buckets with non-positive stats are dropped at the
/// write boundary, so nothing downstream can chart one.
enum HeartDayVerdict { detail, summaryOnly }

class HeartDayDetail {
  final String dateStr;
  final HeartDayVerdict verdict;

  /// The chart series for a [HeartDayVerdict.detail] day:
  /// per-minute avg / min / max buckets computed from the
  /// day's valid samples. Empty for a summary-only day.
  final List<HrMinuteBucket> buckets;

  /// The computed header summaries (detail days only), stored
  /// as values — the exact ints the read path derives from
  /// the same series via [HeartDayData.fromSamples].
  final int? awakeAvg;
  final int? asleepAvg;
  final HrSample? latest;
  final int? peakBpm;

  /// The spikes-card inputs (detail days only).
  final HeartSpikesCardSummary spikesCard;

  /// The day's spike events, computed by the existing
  /// detection from the same series at finalize time. Spike
  /// Review renders THESE for a finalized day — bucket
  /// statistics are not readings and are never re-derived
  /// into events (ACCEPTANCE D6).
  final List<SpikeEvent> spikeEvents;

  /// True when the fetch that produced this verdict was
  /// partial (a partial code, or windows missing): the day's
  /// data is genuinely incomplete, and the Heart screen's
  /// missing-data banner is part of the cached truth.
  final bool partial;

  /// True iff the fetch that produced this verdict ATTEMPTED
  /// the whole day — its reader was not stopped early by its
  /// own budget (Past-Day Heart Read Truncation Fix, Dec 7,
  /// 2026; ACCEPTANCE C1). A detail verdict without it is a
  /// reader-chosen subset: it paints as a seed but is
  /// refillable, never the day's final truth. Recorded on
  /// summaryOnly verdicts for the record; never consulted
  /// for them (final by rule, ACCEPTANCE C3).
  final bool readComplete;

  const HeartDayDetail({
    required this.dateStr,
    required this.verdict,
    this.buckets = const [],
    this.awakeAvg,
    this.asleepAvg,
    this.latest,
    this.peakBpm,
    this.spikesCard = const HeartSpikesCardSummary(
      maxBpm: 0,
      spikeCount: 0,
      maxDelta: 0,
      baselineP10: 0,
    ),
    this.spikeEvents = const [],
    this.partial = false,
    this.readComplete = false,
  });

  /// Computes a detail bundle from a completed fetch's merged
  /// raw series. Every value comes from the EXISTING
  /// derivations over [HeartDayData.fromSamples] — this
  /// factory computes nothing new; it stores what the read
  /// path would paint.
  factory HeartDayDetail.fromSamples({
    required String dateStr,
    required List<HrSample> samples,
    required bool partial,
    required bool readComplete,
  }) {
    final derived = HeartDayData.fromSamples(samples);
    return HeartDayDetail(
      dateStr: dateStr,
      verdict: HeartDayVerdict.detail,
      buckets: hrMinuteBucketsFromSamples(derived.samples),
      awakeAvg: derived.awakeAvg,
      asleepAvg: derived.asleepAvg,
      latest: derived.latest,
      peakBpm: derived.peakBpm,
      spikesCard: derived.spikesCard,
      spikeEvents: derived.spikeEvents,
      partial: partial,
      readComplete: readComplete,
    );
  }

  factory HeartDayDetail.summaryOnly({
    required String dateStr,
    required bool partial,
    bool readComplete = true,
  }) => HeartDayDetail(
    dateStr: dateStr,
    verdict: HeartDayVerdict.summaryOnly,
    partial: partial,
    readComplete: readComplete,
  );

  bool get isDetail => verdict == HeartDayVerdict.detail;

  /// The verdict is FINAL (ACCEPTANCE C2): the open path
  /// serves it with zero Health Connect calls and no writer
  /// replaces it. summaryOnly verdicts are final by the
  /// cache package's rule; a detail verdict is final only
  /// when its fetch attempted the whole day AND landed it
  /// whole — a partial fetch (windows missing) leaves the
  /// day refillable even when the whole range was attempted
  /// (VERA-HEART revision, Dec 9, 2026: attemptedWholeRange
  /// is true for an answered-but-missing slice, so finality
  /// must also require the landed-whole evidence).
  bool get isFinal =>
      verdict == HeartDayVerdict.summaryOnly ||
      (readComplete && !partial);

  /// A detail verdict a later completed fetch may replace:
  /// its source read was stopped early or landed partial,
  /// so the bundle is a subset standing in for the day, not
  /// the day's truth.
  bool get needsRefill => isDetail && !isFinal;

  /// The renderable day for a detail verdict: the stored
  /// values carried on an empty sample list (the chart paints
  /// from [buckets] through the screen's aggregate-painter
  /// path), flagged [HeartDayData.finalizedDetail] so Spike
  /// Review renders the stored events. Not used for a
  /// summary-only verdict — that state paints from the
  /// history store's summary seed, as before.
  HeartDayData toDayData() {
    if (!isDetail) return HeartDayData.empty;
    return HeartDayData(
      samples: const [],
      awakeAvg: awakeAvg,
      asleepAvg: asleepAvg,
      latest: latest,
      peakBpm: peakBpm,
      spikesCard: spikesCard,
      spikeEvents: spikeEvents,
      finalizedDetail: true,
    );
  }
}

class HeartDayDetailStore {
  static final HeartDayDetailStore instance = HeartDayDetailStore._internal();

  HeartDayDetailStore._internal();

  /// A fresh, non-singleton instance (the
  /// HeartDaySeriesStore.testInstance pattern): tests inject
  /// one so seeded verdicts never leak across cases.
  factory HeartDayDetailStore.testInstance() => HeartDayDetailStore._internal();

  /// Days of bundles kept on disk — the series store's
  /// retention window (ACCEPTANCE A4: the per-day bound is
  /// the ≤1,440-bucket bundle itself; the window is the cap).
  static const int retentionDays = 180;

  // --- Injectable IO (tests substitute an in-memory FS) ---
  Future<String?> Function(String dateStr) _readDayFile = (dateStr) async {
    final f = await _dayFile(dateStr);
    if (f == null || !await f.exists()) return null;
    return f.readAsString();
  };
  Future<void> Function(String dateStr, String json) _writeDayFile =
      (dateStr, json) async {
        final f = await _dayFile(dateStr);
        if (f == null) return;
        await f.parent.create(recursive: true);
        await f.writeAsString(json, flush: true);
      };
  Future<void> Function(String dateStr) _deleteDayFile = (dateStr) async {
    final f = await _dayFile(dateStr);
    if (f != null && await f.exists()) await f.delete();
  };
  Future<String?> Function() _readIndexFile = () async {
    final f = await _indexFile();
    if (f == null || !await f.exists()) return null;
    return f.readAsString();
  };
  Future<void> Function(String json) _writeIndexFile = (json) async {
    final f = await _indexFile();
    if (f == null) return;
    await f.parent.create(recursive: true);
    await f.writeAsString(json, flush: true);
  };

  static Future<Directory?> _dir() async {
    try {
      final support = await getApplicationSupportDirectory();
      return Directory('${support.path}/heart_day_detail_v1');
    } catch (_) {
      return null;
    }
  }

  static Future<File?> _dayFile(String dateStr) async {
    final d = await _dir();
    return d == null ? null : File('${d.path}/$dateStr.json');
  }

  static Future<File?> _indexFile() async {
    final d = await _dir();
    return d == null ? null : File('${d.path}/index.json');
  }

  @visibleForTesting
  void debugSetIO({
    required Future<String?> Function(String dateStr) readDay,
    required Future<void> Function(String dateStr, String json) writeDay,
    required Future<void> Function(String dateStr) deleteDay,
    required Future<String?> Function() readIndex,
    required Future<void> Function(String json) writeIndex,
  }) {
    _readDayFile = readDay;
    _writeDayFile = writeDay;
    _deleteDayFile = deleteDay;
    _readIndexFile = readIndex;
    _writeIndexFile = writeIndex;
  }

  @visibleForTesting
  void debugReset() {
    _days.clear();
    _knownDates.clear();
    _ownerEmail = null;
    _warmed = false;
    _pendingWarm = null;
    _writeChain = Future.value();
    _clock = DateTime.now;
  }

  /// The store's clock for retention pruning (warm + write).
  /// Production reads the wall clock; tests that anchor the
  /// sync pipeline to a fixture date pin this to the same
  /// fixture via [debugSetClock], so the prune and the
  /// pipeline share one "today" — a wall clock running ahead
  /// of the fixture would prune the retention-boundary day
  /// in the same write that records it (the FIX B settle
  /// flake, Dec 8, 2026: fixture Dec 8, wall Dec 9, the
  /// Jun 11 verdict deleted by its own writeDetail).
  DateTime Function() _clock = DateTime.now;

  @visibleForTesting
  void debugSetClock(DateTime Function() clock) {
    _clock = clock;
  }

  final Map<String, HeartDayDetail> _days = {};

  /// Every date believed to have a file on disk — the index
  /// persists THIS set (the series store's rule: persisting
  /// only memory-loaded days would drop unloaded days from
  /// the index, and the owner-mismatch wipe iterates it).
  final Set<String> _knownDates = {};
  String? _ownerEmail;
  bool _warmed = false;
  Future<void>? _pendingWarm;
  Future<void> _writeChain = Future.value();

  bool get isWarmed => _warmed;

  /// A warm can still be loading the index after isWarmed becomes true.
  Future<void>? get pendingWarm => _pendingWarm;
  String? get ownerEmail => _ownerEmail;

  static String? _normEmail(String? email) {
    final e = email?.trim().toLowerCase();
    return (e == null || e.isEmpty) ? null : e;
  }

  static String _dateStrOf(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// The calendar day [days] before [d] — calendar
  /// construction, never epoch stepping (ruling book §6).
  static DateTime _calendarDaysBefore(DateTime d, int days) =>
      DateTime(d.year, d.month, d.day - days);

  /// Synchronous memory snapshot for the first paint — no
  /// warm, no disk (the HeartDaySeriesStore.peekDay contract).
  HeartDayDetail? peekDay(String dateStr) => _days[dateStr];

  /// True when a verdict for [dateStr] is held in memory or
  /// recorded in the index — the backfill's cheap gap probe.
  bool hasVerdict(String dateStr) =>
      _days.containsKey(dateStr) || _knownDates.contains(dateStr);

  /// Memory, then disk. Returns null when the day has no
  /// persisted verdict anywhere.
  /// With [forOwner], serve only that account's data without changing the
  /// shared cache. The Wear bridge uses this before Heart has bound the store.
  Future<HeartDayDetail?> readDay(String dateStr, {String? forOwner}) async {
    final expectedOwner = _normEmail(forOwner);
    if (forOwner != null && expectedOwner == null) return null;
    final mem = _days[dateStr];
    if (mem != null && (forOwner == null || _ownerEmail == expectedOwner)) {
      return mem;
    }
    try {
      final raw = await _readDayFile(dateStr);
      if (raw == null) return null;
      final parsed = _parseDay(raw, dateStr);
      if (parsed == null) return null;
      final fileOwner = _fileOwner(raw);
      if (forOwner != null) {
        return fileOwner == expectedOwner ? parsed : null;
      }
      // The day file carries its own owner stamp: even with
      // the index lost, another account's bundle is never
      // served — it is deleted on sight.
      if (fileOwner != null &&
          _ownerEmail != null &&
          fileOwner != _ownerEmail) {
        unawaited(_deleteDayFile(dateStr));
        return null;
      }
      _days[dateStr] = parsed;
      _knownDates.add(dateStr);
      return parsed;
    } catch (_) {
      return null;
    }
  }

  String? _fileOwner(String raw) {
    try {
      final map = jsonDecode(raw);
      if (map is Map) return _normEmail(map['ownerEmail'] as String?);
    } catch (_) {}
    return null;
  }

  HeartDayDetail? _parseDay(String raw, String expectDate) {
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return null;
      if (map['date'] != expectDate) return null;
      final verdict = switch (map['verdict']) {
        'detail' => HeartDayVerdict.detail,
        'summaryOnly' => HeartDayVerdict.summaryOnly,
        _ => null,
      };
      if (verdict == null) return null;
      final buckets = <HrMinuteBucket>[];
      final rawBuckets = map['buckets'];
      if (rawBuckets is List) {
        for (final item in rawBuckets) {
          if (item is Map) {
            final t = item['t'];
            final avg = item['avg'];
            final min = item['min'];
            final max = item['max'];
            if (t is num && avg is num && min is num && max is num) {
              // Zero rule at the read boundary too: a bucket
              // whose stats are not positive is a failed-read
              // artifact, never charted.
              if (avg > 0 && min > 0 && max > 0) {
                buckets.add(
                  HrMinuteBucket(
                    timeMs: t.toInt(),
                    avgBpm: avg.toDouble(),
                    minBpm: min.toInt(),
                    maxBpm: max.toInt(),
                  ),
                );
              }
            }
          }
        }
      }
      final events = <SpikeEvent>[];
      final rawEvents = map['events'];
      if (rawEvents is List) {
        for (final item in rawEvents) {
          if (item is Map) {
            final s = item['s'];
            final e = item['e'];
            final p = item['p'];
            final j = item['j'];
            if (s is num && e is num && p is num && j is num) {
              events.add(
                SpikeEvent(
                  startTimeMs: s.toInt(),
                  endTimeMs: e.toInt(),
                  peakBpm: p.toInt(),
                  jumpDelta: j.toInt(),
                ),
              );
            }
          }
        }
      }
      final storedPartial = map['partial'] == true;
      // Repair rule (ACCEPTANCE C4): day files written by
      // VC 100250 carry no readComplete key. A budget cut
      // forces missing windows, which forces partial — so a
      // legacy CLEAN detail provably completed, and a legacy
      // PARTIAL detail cannot be proven to have completed
      // and parses refillable (presumed reader-caused). A
      // legacy summaryOnly parses final through the same
      // expression. New files always carry the key.
      final storedReadComplete = switch (map['readComplete']) {
        final bool b => b,
        _ => !(verdict == HeartDayVerdict.detail && storedPartial),
      };
      // Repair rule v2 (Diagnosis 2, Dec 7, 2026): VC 100251
      // files DO carry readComplete — but that build's
      // completion fills recorded it from a rule that
      // counted unanswered windows as attempted, so a
      // partial detail stamped readComplete:true by a
      // pre-fix writer may still be a reader-chosen subset
      // (the founder's Dec 4: a tail-only bundle served as
      // final). Files written by the fixed writers carry
      // the `examined` stamp (see _encodeDay): only a
      // partial detail WITH the stamp has its stored
      // readComplete honored. A partial detail without it
      // parses refillable, whatever era wrote it; its
      // re-fill under the fixed rule either completes the
      // day, re-finalizes it honestly (windows answered),
      // or leaves it refillable (windows unanswered).
      // Clean details are untouched (their windows all
      // landed — examined by construction), and summaryOnly
      // verdicts stay final by verdict exactly as C3 rules.
      final examinedStamp = map['examined'] == true;
      final parsedReadComplete =
          verdict == HeartDayVerdict.detail &&
                  storedPartial &&
                  !examinedStamp
              ? false
              : storedReadComplete;
      final lastMs = (map['lastMs'] as num?)?.toInt();
      final lastBpm = (map['lastBpm'] as num?)?.toInt();
      return HeartDayDetail(
        dateStr: expectDate,
        verdict: verdict,
        buckets: buckets,
        awakeAvg: (map['awakeAvg'] as num?)?.toInt(),
        asleepAvg: (map['asleepAvg'] as num?)?.toInt(),
        latest: (lastMs != null && lastBpm != null)
            ? HrSample(timeMs: lastMs, bpm: lastBpm)
            : null,
        peakBpm: (map['peakBpm'] as num?)?.toInt(),
        spikesCard: HeartSpikesCardSummary(
          maxBpm: (map['cardMax'] as num?)?.toInt() ?? 0,
          spikeCount: (map['cardCount'] as num?)?.toInt() ?? 0,
          maxDelta: (map['cardDelta'] as num?)?.toInt() ?? 0,
          baselineP10: (map['cardBaseline'] as num?)?.toInt() ?? 0,
        ),
        spikeEvents: events,
        partial: storedPartial,
        readComplete: parsedReadComplete,
      );
    } catch (_) {
      return null;
    }
  }

  String _encodeDay(HeartDayDetail day, String? owner) => jsonEncode({
    'format': heartHistoryCacheMarker,
    'ownerEmail': owner,
    'date': day.dateStr,
    'verdict': day.isDetail ? 'detail' : 'summaryOnly',
    'partial': day.partial,
    'readComplete': day.readComplete,
    // Repair rule v2 (Diagnosis 2): every verdict this
    // build writes is stamped `examined` — its readComplete
    // was recorded under the examined definition (a window
    // the bridge never answered does not count as
    // attempted). The parse rule honors a stored
    // readComplete on a partial detail only under this
    // stamp; pre-fix files (VC 100250 / VC 100251) carry no
    // stamp, so their partial details parse refillable and
    // are re-filled once under the fixed rule.
    'examined': true,
    'buckets': [
      for (final b in day.buckets)
        {'t': b.timeMs, 'avg': b.avgBpm, 'min': b.minBpm, 'max': b.maxBpm},
    ],
    'awakeAvg': day.awakeAvg,
    'asleepAvg': day.asleepAvg,
    'lastMs': day.latest?.timeMs,
    'lastBpm': day.latest?.bpm,
    'peakBpm': day.peakBpm,
    'cardMax': day.spikesCard.maxBpm,
    'cardCount': day.spikesCard.spikeCount,
    'cardDelta': day.spikesCard.maxDelta,
    'cardBaseline': day.spikesCard.baselineP10,
    'events': [
      for (final e in day.spikeEvents)
        {
          's': e.startTimeMs,
          'e': e.endTimeMs,
          'p': e.peakBpm,
          'j': e.jumpDelta,
        },
    ],
  });

  /// Loads the index and yesterday's bundle into memory;
  /// other days load lazily through [readDay]. Owner
  /// enforcement mirrors the other health stores: bundles
  /// recorded under a different account are wiped, never
  /// served (ACCEPTANCE A1).
  Future<void> warmFromDisk({String? currentEmail}) async {
    if (_warmed) return;
    _warmed = true;
    final pending = _loadIndex(currentEmail);
    _pendingWarm = pending;
    try {
      await pending;
    } finally {
      if (identical(_pendingWarm, pending)) _pendingWarm = null;
    }
  }

  Future<void> _loadIndex(String? currentEmail) async {
    final email = _normEmail(currentEmail);
    try {
      final raw = await _readIndexFile();
      if (raw == null) {
        if (email != null) _ownerEmail = email;
        return;
      }
      final map = jsonDecode(raw);
      if (map is! Map) return;
      final storedOwner = _normEmail(map['ownerEmail'] as String?);
      final dayList = <String>[
        for (final d in (map['days'] as List? ?? const []))
          if (d is String) d,
      ];
      if (email != null && storedOwner != null && storedOwner != email) {
        for (final d in dayList) {
          unawaited(_deleteDayFile(d));
        }
        _days.clear();
        _knownDates.clear();
        _ownerEmail = email;
        await _persistIndex(const []);
        return;
      }
      _ownerEmail = email ?? storedOwner;
      final today = _clock();
      final keep = <String>[];
      for (final d in dayList) {
        if (_isPrunable(d, today)) {
          unawaited(_deleteDayFile(d));
        } else {
          keep.add(d);
        }
      }
      _knownDates
        ..clear()
        ..addAll(keep);
      if (keep.length != dayList.length) {
        await _persistIndex(keep);
      }
      // Yesterday is the most-opened past day; warm it so its
      // first paint is the bundle itself.
      final yesterdayStr = _dateStrOf(_calendarDaysBefore(today, 1));
      if (keep.contains(yesterdayStr)) await readDay(yesterdayStr);
    } catch (_) {
      // A failed warm leaves memory empty; reads fall back to
      // disk lazily and the screen keeps its other seeds.
    }
  }

  /// Cache-parity owner guard: a different signed-in account
  /// drops every bundle in memory and on disk.
  /// Returns true when a wipe happened (owner-gate revision:
  /// callers that seeded UI state before the claim need to
  /// know their seed's source is gone).
  Future<bool> clearIfOwnerMismatch(String? currentEmail) async {
    final email = _normEmail(currentEmail);
    if (email == null) return false;
    if (_ownerEmail != null && _ownerEmail != email) {
      final dates = _knownDates.toList();
      _days.clear();
      _knownDates.clear();
      _ownerEmail = email;
      for (final d in dates) {
        unawaited(_deleteDayFile(d));
      }
      await _persistIndex(const []);
      return true;
    }
    return false;
  }

  /// Binds the store to [email] when unbound (the
  /// HeartDataCache.bindToAccount contract).
  void bindToAccount(String? email) {
    final e = _normEmail(email);
    if (e != null && _ownerEmail == null) _ownerEmail = e;
  }

  bool _isPrunable(String dateStr, DateTime today) {
    final todayStr = _dateStrOf(today);
    final yesterdayStr = _dateStrOf(_calendarDaysBefore(today, 1));
    if (dateStr == todayStr || dateStr == yesterdayStr) return false;
    final cutoff = _dateStrOf(_calendarDaysBefore(today, retentionDays));
    return dateStr.compareTo(cutoff) < 0;
  }

  Future<void> _persistIndex(List<String> days) async {
    try {
      await _writeIndexFile(
        jsonEncode({
          'format': heartHistoryCacheMarker,
          'ownerEmail': _ownerEmail,
          'days': days,
        }),
      );
    } catch (_) {
      // Index loss is recoverable: day files remain readable
      // by date through readDay.
    }
  }

  Future<void> _persistDay(HeartDayDetail day) {
    final task = _writeChain.then((_) async {
      if (!_knownDates.contains(day.dateStr)) return;
      try {
        await _writeDayFile(day.dateStr, _encodeDay(day, _ownerEmail));
        await _persistIndex(_knownDates.toList()..sort());
      } catch (_) {
        // A failed persist loses only the finalization; the
        // read paths remain the fallback, exactly as before.
      }
    });
    _writeChain = task;
    return task;
  }

  /// The tail of the serialized disk-write chain. Writes are
  /// fire-and-forget for callers; tests await this to observe
  /// the disk state deterministically.
  Future<void> get pendingWrites => _writeChain;

  /// Records a day's verdict. The memory update is immediate;
  /// the disk persist is QUEUED on the write chain and NOT
  /// awaited — a wedged storage layer must never block a load
  /// or a capture on this store (the series store's doctrine).
  Future<void> writeDetail(HeartDayDetail detail, {String? ownerEmail}) async {
    bindToAccount(ownerEmail);
    _days[detail.dateStr] = detail;
    _knownDates.add(detail.dateStr);
    unawaited(_persistDay(detail));
    _prune(_clock());
  }

  void _prune(DateTime today) {
    final doomed = [
      for (final d in _knownDates)
        if (_isPrunable(d, today)) d,
    ];
    if (doomed.isEmpty) return;
    for (final d in doomed) {
      _days.remove(d);
      _knownDates.remove(d);
      unawaited(_deleteDayFile(d));
    }
    unawaited(_persistIndex(_knownDates.toList()..sort()));
  }
}
