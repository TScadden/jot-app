import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'health_data.dart';
import 'heart_data.dart';

/// Heart Instant Load package (Dec 6, 2026) — the local
/// per-day raw heart-rate series store.
///
/// Why this exists (EVIDENCE.md in build-heart-instant-load):
/// before this store, the only persisted raw HR series on the
/// phone was HeartDataCache's single most-recent date. The
/// capture's spike walk read every due day in full and then
/// discarded the samples, so a Heart-screen open past the
/// cache's 5-minute freshness window had nothing local to
/// paint and bet the chart on 12 sequential full-day reads.
///
/// This store keeps, per day: the valid raw series (the exact
/// samples the unchanged spike/summary math consumes), a read
/// watermark ([HeartDaySeries.coveredThroughMs]: every sample
/// with a timestamp before it is in hand), and a [complete]
/// flag for finished days. One JSON file per day under the app
/// support directory — never inside the health-history blob,
/// so writing today's series never rewrites another day.
///
/// Zero rule: only valid samples (bpm > 0, see
/// [validHrSamples]) are ever written; a 0 is a failed read
/// and is dropped at the write boundary, so nothing downstream
/// can chart one.
class HeartDaySeries {
  final String dateStr;

  /// Valid samples only, ascending by time. May be empty (a
  /// genuinely empty day read clean is real data).
  final List<HrSample> samples;

  /// Epoch ms. Every sample with `timeMs < coveredThroughMs`
  /// for this day is in hand. For a finished day this is the
  /// day end; for today it is the moment the last clean read
  /// completed (capped at that moment — samples cannot exist
  /// in the future, and later backfill inside the span is the
  /// capture walk's full re-reads' job, unchanged).
  final int coveredThroughMs;

  /// True when the day is finished (before today) and was read
  /// clean end to end. A complete day is never re-read.
  final bool complete;

  /// Explicit verified civil-day prefix. Old disk files have neither
  /// field and are chart-only until a new acquisition establishes it.
  final int? verifiedFromMs;
  final int? verifiedThroughMs;

  const HeartDaySeries({
    required this.dateStr,
    required this.samples,
    required this.coveredThroughMs,
    required this.complete,
    this.verifiedFromMs,
    this.verifiedThroughMs,
  });

  bool get hasVerifiedPrefix {
    final date = DateTime.tryParse(dateStr);
    if (date == null) return false;
    final start = DateTime(date.year, date.month, date.day).millisecondsSinceEpoch;
    final end = DateTime(date.year, date.month, date.day + 1).millisecondsSinceEpoch;
    final through = verifiedThroughMs;
    return verifiedFromMs == start && through != null &&
        through > start && through <= end;
  }

  bool get hasVerifiedFullDay {
    final day = DateTime.tryParse(dateStr);
    if (day == null || !hasVerifiedPrefix) return false;
    return verifiedThroughMs == DateTime(day.year, day.month, day.day + 1)
        .millisecondsSinceEpoch;
  }

  bool get isEmpty => samples.isEmpty;
  bool get isNotEmpty => samples.isNotEmpty;
}

class HeartDaySeriesStore {
  static final HeartDaySeriesStore instance =
      HeartDaySeriesStore._internal();

  HeartDaySeriesStore._internal();

  /// A fresh, non-singleton instance (the
  /// HealthHistoryStore.testInstance pattern): tests inject one
  /// so seeded series never leak across cases.
  factory HeartDaySeriesStore.testInstance() =>
      HeartDaySeriesStore._internal();

  /// Days of series kept on disk, matching the history
  /// store's spike-walk window.
  static const int retentionDays = 180;

  // --- Injectable IO (tests substitute an in-memory FS) ---
  // Production defaults resolve the support directory lazily
  // per call so a debugSetIO in tests never touches the disk.
  Future<String?> Function(String dateStr) _readDayFile =
      (dateStr) async {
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
  Future<void> Function(String dateStr) _deleteDayFile =
      (dateStr) async {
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
      return Directory('${support.path}/heart_day_series_v1');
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

  bool _decodeOnWorker = true;
  int _readGeneration = 0;

  @visibleForTesting
  void debugSetIO({
    required Future<String?> Function(String dateStr) readDay,
    required Future<void> Function(String dateStr, String json) writeDay,
    required Future<void> Function(String dateStr) deleteDay,
    required Future<String?> Function() readIndex,
    required Future<void> Function(String json) writeIndex,
    bool decodeOnWorker = false,
  }) {
    _decodeOnWorker = decodeOnWorker;
    _readDayFile = readDay;
    _writeDayFile = writeDay;
    _deleteDayFile = deleteDay;
    _readIndexFile = readIndex;
    _writeIndexFile = writeIndex;
  }

  @visibleForTesting
  void debugReset() {
    _readGeneration++;
    _days.clear();
    _unpersisted.clear();
    _knownDates.clear();
    _persistedSignatures.clear();
    _ownerEmail = null;
    _warmed = false;
    _pendingWarm = null;
    _writeChain = Future.value();
  }

  /// The RESIDENT days — insertion-ordered, most recently
  /// touched last (Dart maps keep insertion order, so a
  /// remove-then-insert is a touch). Bounded by
  /// [residentDays]: see [_putResident].
  final Map<String, HeartDaySeries> _days = {};

  /// How many days of raw series stay IN MEMORY at once.
  ///
  /// Crash fix (Dec 26, 2026) — this map used to be unbounded,
  /// so it held one entry per day the store had ever touched,
  /// each entry the day's FULL raw sample list. The capture's
  /// spike walk writes every clean day it reads (up to 180 on a
  /// backfill pass) and the Heart history scan reads them back,
  /// so a pass marched the whole window into RAM and nothing
  /// ever evicted it. On a dataset with tens of thousands of
  /// samples a day that is hundreds of megabytes of live
  /// objects, and Android killed the process seconds after
  /// launch — no Dart error to catch, so the breadcrumb showed
  /// `uncleanExitAtMs` set with `lastFatal` null.
  ///
  /// Residency is only a speed-up: every day is on disk, and
  /// [readDay] falls back to the file. The screens that peek
  /// synchronously want today and yesterday (see the warm in
  /// [_loadIndex]); the extra slots cover a day being compared
  /// against its neighbours.
  static const int residentDays = 4;

  /// Days whose newest series is not yet on disk. They are
  /// never evicted: dropping one would send the next
  /// [readDay] to a file that is still behind.
  final Set<String> _unpersisted = {};

  /// Inserts [day] as the most recently touched resident and
  /// evicts the oldest residents past [residentDays].
  void _putResident(String dateStr, HeartDaySeries day) {
    _days.remove(dateStr);
    _days[dateStr] = day;
    if (_days.length <= residentDays) return;
    for (final d in _days.keys.toList()) {
      if (_days.length <= residentDays) break;
      if (d == dateStr || _unpersisted.contains(d)) continue;
      _days.remove(d);
    }
  }

  /// Every date believed to have a file on disk, loaded or
  /// not. The index persists THIS set — persisting only the
  /// memory-loaded days would drop unloaded days from the
  /// index, and the owner-mismatch wipe (which iterates the
  /// known set) would miss their files.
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
  /// construction, never epoch stepping (a DST-transition day
  /// is 23/25 hours long; Duration arithmetic lands on the
  /// wrong date — ruling book §6, Vera F-2).
  static DateTime _calendarDaysBefore(DateTime d, int days) =>
      DateTime(d.year, d.month, d.day - days);

  /// Synchronous memory snapshot for the first paint — no
  /// warm, no disk (the HeartDataCache.peekDay contract).
  HeartDaySeries? peekDay(String dateStr) => _days[dateStr];

  /// True when a series for [dateStr] is held in memory or
  /// recorded in the index (Heart History Cache, Dec 6,
  /// 2026): the Heart screen's past-day resolution probes
  /// disk only for index-known dates on an already-warmed
  /// store, so a wedged storage layer can never gate a load.
  bool hasDay(String dateStr) =>
      _days.containsKey(dateStr) || _knownDates.contains(dateStr);

  /// Memory, then disk. Returns null when the day has no
  /// persisted series anywhere.
  Future<HeartDaySeries?> readDay(String dateStr) async {
    final mem = _days[dateStr];
    if (mem != null) {
      // Touch: a day read again is the one worth keeping.
      _putResident(dateStr, mem);
      return mem;
    }
    final generation = _readGeneration;
    final owner = _ownerEmail;
    try {
      final raw = await _readDayFile(dateStr);
      if (raw == null) return null;
      final decoded = await _decodeDay(raw, dateStr);
      if (generation != _readGeneration || owner != _ownerEmail ||
          decoded == null) {
        return null;
      }
      // A newer incoming series may have landed while the worker parsed.
      final newer = _days[dateStr];
      if (newer != null) return newer;
      final fileSeries = decoded.series;
      // An owner-stamped file read before account binding can still
      // serve the legacy chart, but cannot establish a verified prefix.
      final parsed = owner == null && fileSeries.hasVerifiedPrefix
          ? HeartDaySeries(
              dateStr: fileSeries.dateStr, samples: fileSeries.samples,
              coveredThroughMs: fileSeries.coveredThroughMs,
              complete: fileSeries.complete)
          : fileSeries;
      // The day file carries its own owner stamp: even with
      // the index lost, another account's series is never
      // served (B3) — it is deleted on sight.
      final fileOwner = decoded.owner;
      if (fileOwner != null &&
          _ownerEmail != null &&
          fileOwner != _ownerEmail) {
        unawaited(_deleteDayFile(dateStr));
        return null;
      }
      _putResident(dateStr, parsed);
      _knownDates.add(dateStr);
      return parsed;
    } catch (_) {
      return null;
    }
  }

  /// Uploads require the owner stamp on the day file itself.
  Future<HeartDaySeries?> readSavedDayForSync(
    String dateStr,
    String? owner,
  ) async {
    if (owner == null ||
        !RegExp(r'^\d{4}-\d{2}-\d{2}
    try {
      final raw = await _readDayFile(dateStr);
      if (raw == null) return null;
      final decoded = await _decodeDay(raw, dateStr);
      if (generation != _readGeneration) return null;
      return decoded?.owner == owner ? decoded?.series : null;
    } catch (_) {
      return null;
    }
  }

  Future<({String? owner, HeartDaySeries series})?> _decodeDay(
      String raw, String date) async {
    final request = (raw: raw, date: date);
    return _decodeOnWorker && raw.length >= 65536
        ? compute(_decodeDayWorker, request)
        : _decodeDayWorker(request);
  }

  static ({String? owner, HeartDaySeries series})? _decodeDayWorker(
      ({String raw, String date}) request) {
    try {
      final map = jsonDecode(request.raw);
      if (map is! Map || map['date'] != request.date) return null;
      final owner = _normEmail(map['ownerEmail'] as String?);
      final expectDate = request.date;
      final samples = <HrSample>[];
      final times = map['t'];
      final bpms = map['b'];
      if (times is List && bpms is List) {
        // Compact shape (Dec 23, 2026): two flat int lists. A day of
        // one-per-second watch samples is ~86k readings, and the old
        // list-of-objects shape cost a Map per reading to write and
        // another to read back.
        final n = times.length < bpms.length ? times.length : bpms.length;
        for (var i = 0; i < n; i++) {
          final t = times[i];
          final b = bpms[i];
          if (t is num && b is num) {
            samples.add(HrSample(timeMs: t.toInt(), bpm: b.toInt()));
          }
        }
      } else {
        // The original shape, still on disk for every day written
        // before the compact one. Read for as long as such files can
        // exist; days are pruned, so that is not forever.
        final list = map['samples'];
        if (list is! List) return null;
        for (final item in list) {
          if (item is Map) {
            final t = item['t'];
            final b = item['bpm'];
            if (t is num && b is num) {
              samples.add(HrSample(timeMs: t.toInt(), bpm: b.toInt()));
            }
          }
        }
      }
      return (owner: owner, series: HeartDaySeries(
        dateStr: expectDate,
        // Stored series are valid-only by the write contract;
        // re-filter on read so a hand-edited or legacy file can
        // never smuggle a failed-read 0 into the chart.
        samples: validHrSamples(samples),
        coveredThroughMs: (map['coveredThroughMs'] as num?)?.toInt() ?? 0,
        complete: map['complete'] == true,
        verifiedFromMs: owner != null && map['verifiedFromMs'] is int
            ? map['verifiedFromMs'] as int : null,
        verifiedThroughMs: owner != null && map['verifiedThroughMs'] is int
            ? map['verifiedThroughMs'] as int : null,
      ));
    } catch (_) {
      return null;
    }
  }

  /// Above this many samples in a day, the JSON encode moves to a
  /// background isolate (see [_encodeDayAsync]). A day of a few
  /// hundred samples encodes in well under a frame and is not worth
  /// an isolate; a day of tens of thousands is not survivable on the
  /// UI isolate (Dec 23, 2026 — the founder's device holds 38k-86k
  /// samples for today alone, and encoding that blocks the thread
  /// that draws the app for hundreds of milliseconds).
  static const int _encodeOffThreadAboveSamples = 2000;

  /// The compact on-disk shape: the samples as two flat int lists.
  /// [_decodeDayWorker] still reads the original list-of-objects shape.
  Map<String, Object?> _dayPayload(HeartDaySeries day, String? owner) => {
        'ownerEmail': owner,
        'date': day.dateStr,
        'coveredThroughMs': day.coveredThroughMs,
        'complete': day.complete,
        if (day.hasVerifiedPrefix) 'verifiedFromMs': day.verifiedFromMs,
        if (day.hasVerifiedPrefix) 'verifiedThroughMs': day.verifiedThroughMs,
        't': <int>[for (final s in day.samples) s.timeMs],
        'b': <int>[for (final s in day.samples) s.bpm],
      };

  /// The day as JSON, off the UI isolate once the day is big enough
  /// to be worth it. The flat lists are what crosses to the isolate:
  /// cheap to send, and nothing the size of the day is ever built on
  /// the UI isolate.
  /// Returns a [String] outright for a small day, so the write keeps
  /// landing in the same microtask it always did, and a [Future] only
  /// when the work really went to an isolate.
  FutureOr<String> _encodeDayAsync(HeartDaySeries day, String? owner) {
    final payload = _dayPayload(day, owner);
    if (day.samples.length <= _encodeOffThreadAboveSamples) {
      return jsonEncode(payload);
    }
    return compute(_encodeDayPayload, payload);
  }

  /// Loads the index and the paint-critical days (today,
  /// yesterday) into memory; other days load lazily through
  /// [readDay]. Owner enforcement mirrors the other health
  /// stores: series recorded under a different account are
  /// wiped, never served (ACCEPTANCE B3).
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
        _readGeneration++;
        // Another account's series: wipe files + memory.
        for (final d in dayList) {
          unawaited(_deleteDayFile(d));
        }
        _days.clear();
        _unpersisted.clear();
        _knownDates.clear();
        _ownerEmail = email;
        await _persistIndex(const []);
        return;
      }
      _ownerEmail = email ?? storedOwner;
      final today = DateTime.now();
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
      final todayStr = _dateStrOf(today);
      final yesterdayStr =
          _dateStrOf(_calendarDaysBefore(today, 1));
      for (final d in [todayStr, yesterdayStr]) {
        if (keep.contains(d)) await readDay(d);
      }
    } catch (_) {
      // A failed warm leaves memory empty; reads fall back to
      // disk lazily and the screen keeps its other seeds.
    }
  }

  /// Cache-parity owner guard (B3): a different signed-in
  /// account drops every series in memory and on disk.
  /// Returns true when a wipe happened (owner-gate revision:
  /// callers that seeded UI state before the claim need to
  /// know their seed's source is gone).
  Future<bool> clearIfOwnerMismatch(String? currentEmail) async {
    final email = _normEmail(currentEmail);
    if (email == null) return false;
    if (_ownerEmail != null && _ownerEmail != email) {
      _readGeneration++;
      final dates = _knownDates.toList();
      _days.clear();
      _unpersisted.clear();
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
    final yesterdayStr =
        _dateStrOf(_calendarDaysBefore(today, 1));
    if (dateStr == todayStr || dateStr == yesterdayStr) return false;
    final cutoff =
        _dateStrOf(_calendarDaysBefore(today, retentionDays));
    return dateStr.compareTo(cutoff) < 0;
  }

  Future<void> _persistIndex(List<String> days) async {
    try {
      await _writeIndexFile(jsonEncode({
        'format': heartInstantLoadMarker,
        'ownerEmail': _ownerEmail,
        'days': days,
      }));
    } catch (_) {
      // Index loss is recoverable: day files remain readable
      // by date through readDay.
    }
  }

  /// What a persisted day holds, cheaply. Today is re-read and
  /// re-written by every capture pass, and on a device whose day
  /// holds tens of thousands of samples most of those passes write
  /// byte-identical JSON. Comparing this first turns that into no
  /// work at all (Dec 23, 2026).
  static String _daySignature(HeartDaySeries day, String? owner) =>
      '${owner ?? ''}|${day.dateStr}|${day.samples.length}'
      '|${day.coveredThroughMs}|${day.complete}'
      '|${day.verifiedFromMs}|${day.verifiedThroughMs}'
      '|${day.hasVerifiedPrefix ? Object.hashAll(day.samples.map((s) => Object.hash(s.timeMs, s.bpm))) : ''}'
      '|${day.samples.isEmpty ? '' : day.samples.first.timeMs}'
      '|${day.samples.isEmpty ? '' : day.samples.last.timeMs}'
      '|${day.samples.isEmpty ? '' : day.samples.last.bpm}';

  final Map<String, String> _persistedSignatures = {};

  Future<void> _persistDay(HeartDaySeries day) {
    _unpersisted.add(day.dateStr);
    final owner = _ownerEmail;
    final generation = _readGeneration;
    bool current() => generation == _readGeneration && owner == _ownerEmail;
    final task = _writeChain.then((_) async {
      try {
        // A date pruned after this write was queued is no
        // longer in the known set: skip the write, or the
        // prune's delete would be undone by the resurrection.
        if (!current() || !_knownDates.contains(day.dateStr)) return;
        final signature = _daySignature(day, owner);
        if (_persistedSignatures[day.dateStr] == signature) return;
        try {
          final encoded = _encodeDayAsync(day, owner);
          final payload = encoded is String ? encoded : await encoded;
          if (!current()) return;
          await _writeDayFile(day.dateStr, payload);
          if (!current()) return;
          _persistedSignatures[day.dateStr] = signature;
          await _persistIndex(_knownDates.toList()..sort());
        } catch (_) {
          // A failed persist loses only the speed-up; the read
          // paths remain the fallback, exactly as before. Drop
          // the recorded signature so the next write retries
          // rather than matching and skipping.
          _persistedSignatures.remove(day.dateStr);
        }
      } finally {
        // The day is settled either way: it may be evicted from
        // residency now (a failed write leaves the file behind,
        // which the next pass rewrites).
        if (current() && identical(_days[day.dateStr], day)) {
          _unpersisted.remove(day.dateStr);
        }
      }
    });
    _writeChain = task;
    return task;
  }

  /// The tail of the serialized disk-write chain. Writes are
  /// fire-and-forget for callers (see [writeDay]); tests await
  /// this to observe the disk state deterministically.
  Future<void> get pendingWrites => _writeChain;

  /// Replaces a day's series wholesale — the write after a
  /// clean FULL read of the day (the capture walk, or the
  /// screen's first full read of a series-less day). Samples
  /// are valid-filtered and sorted here; the caller states the
  /// coverage honestly via [coveredThroughMs] / [complete].
  ///
  /// The memory update is immediate; the disk persist is
  /// QUEUED on the write chain and NOT awaited — a wedged or
  /// slow storage layer must never block a capture or a load
  /// on this store (the _init doctrine: a wedged store must
  /// not reproduce the "nothing loads" failure). Tests observe
  /// the disk through [pendingWrites].
  Future<void> writeDay({
    required String dateStr,
    required Iterable<HrSample> samples,
    required int coveredThroughMs,
    required bool complete,
    String? ownerEmail,
    int? verifiedFromMs,
  }) async {
    bindToAccount(ownerEmail);
    final owner = _normEmail(ownerEmail);
    if (owner != _ownerEmail) return;
    final day = HeartDaySeries(
      dateStr: dateStr,
      samples: validHrSamples(samples.toList()),
      coveredThroughMs: coveredThroughMs,
      complete: complete,
      verifiedFromMs: owner == null ? null : verifiedFromMs,
      verifiedThroughMs: owner == null || verifiedFromMs == null ? null : coveredThroughMs,
    );
    _putResident(dateStr, day);
    _knownDates.add(dateStr);
    unawaited(_persistDay(day));
    _prune(DateTime.now());
  }

  /// Merges [samples] into a day's series per timestamp
  /// (incoming wins — the cache's B-01 merge rule) and,
  /// when [coveredThroughMs] is non-null, advances the
  /// watermark. Watermark contract: the caller passes a
  /// coverage bound only for a span it read CLEAN and
  /// CONTIGUOUS with the existing coverage (delta reads start
  /// at or before the current watermark); the store enforces
  /// monotonicity and never lets [complete] regress. A null
  /// [coveredThroughMs] merges samples without moving the
  /// watermark (a partial read's samples are real, its
  /// coverage claim is not).
  Future<void> mergeDay({
    required String dateStr,
    required Iterable<HrSample> samples,
    int? coveredThroughMs,
    bool complete = false,
    String? ownerEmail,
    int? verifiedReadFromMs,
  }) async {
    bindToAccount(ownerEmail);
    final owner = _normEmail(ownerEmail);
    if (owner != _ownerEmail) return;
    final generation = _readGeneration;
    final loaded = await readDay(dateStr);
    if (generation != _readGeneration || owner != _ownerEmail) return;
    final existing = _days[dateStr] ?? loaded;
    final civil = DateTime.tryParse(dateStr);
    final start = civil == null ? null : DateTime(civil.year, civil.month,
        civil.day).millisecondsSinceEpoch;
    final end = civil == null ? null : DateTime(civil.year, civil.month,
        civil.day + 1).millisecondsSinceEpoch;
    final previousThrough = existing?.hasVerifiedPrefix == true
        ? existing?.verifiedThroughMs : null;
    final from = verifiedReadFromMs;
    final through = coveredThroughMs;
    // Proof is extended only by a genuinely examined contiguous
    // range. Replacing a verified interval requires that its whole
    // range was examined; don't mix an unverified chart update into
    // the prefix or move a valid watermark backward.
    final extendsProof = owner != null && start != null && end != null &&
        from != null && through != null && from >= start &&
        from <= (previousThrough ?? start) &&
        through > from && through <= end &&
        through >= (previousThrough ?? start);
    final nextThrough = extendsProof ? through : previousThrough;
    final byTime = <int, HrSample>{
      if (existing != null)
        for (final sample in existing.samples)
          if (!extendsProof ||
              sample.timeMs < from || sample.timeMs >= through)
            sample.timeMs: sample,
      for (final sample in validHrSamples(samples.toList()))
        if ((extendsProof && sample.timeMs >= from) ||
            (!extendsProof && (previousThrough == null ||
                sample.timeMs >= previousThrough)))
          sample.timeMs: sample,
    };
    final merged = byTime.values.toList()
      ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    final existingWatermark = existing?.coveredThroughMs ?? 0;
    final watermark = coveredThroughMs == null
        ? existingWatermark
        : (coveredThroughMs > existingWatermark
            ? coveredThroughMs
            : existingWatermark);
    final day = HeartDaySeries(
      dateStr: dateStr,
      samples: merged,
      coveredThroughMs: watermark,
      complete: complete || (existing?.complete ?? false),
      verifiedFromMs: nextThrough == null ? null : start,
      verifiedThroughMs: nextThrough,
    );
    _putResident(dateStr, day);
    _knownDates.add(dateStr);
    unawaited(_persistDay(day));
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


/// [HeartDaySeriesStore._encodeDayAsync]'s isolate body. Must stay
/// top-level — [compute] can only run a top-level or static
/// function.
String _encodeDayPayload(Map<String, Object?> payload) =>
    jsonEncode(payload);
).hasMatch(dateStr)) return null;
    final generation = _readGeneration;
    try {
      final raw = await _readDayFile(dateStr);
      if (raw == null) return null;
      final decoded = await _decodeDay(raw, dateStr);
      if (generation != _readGeneration) return null;
      return decoded?.owner == owner ? decoded?.series : null;
    } catch (_) {
      return null;
    }
  }

  Future<({String? owner, HeartDaySeries series})?> _decodeDay(
      String raw, String date) async {
    final request = (raw: raw, date: date);
    return _decodeOnWorker && raw.length >= 65536
        ? compute(_decodeDayWorker, request)
        : _decodeDayWorker(request);
  }

  static ({String? owner, HeartDaySeries series})? _decodeDayWorker(
      ({String raw, String date}) request) {
    try {
      final map = jsonDecode(request.raw);
      if (map is! Map || map['date'] != request.date) return null;
      final owner = _normEmail(map['ownerEmail'] as String?);
      final expectDate = request.date;
      final samples = <HrSample>[];
      final times = map['t'];
      final bpms = map['b'];
      if (times is List && bpms is List) {
        // Compact shape (Dec 23, 2026): two flat int lists. A day of
        // one-per-second watch samples is ~86k readings, and the old
        // list-of-objects shape cost a Map per reading to write and
        // another to read back.
        final n = times.length < bpms.length ? times.length : bpms.length;
        for (var i = 0; i < n; i++) {
          final t = times[i];
          final b = bpms[i];
          if (t is num && b is num) {
            samples.add(HrSample(timeMs: t.toInt(), bpm: b.toInt()));
          }
        }
      } else {
        // The original shape, still on disk for every day written
        // before the compact one. Read for as long as such files can
        // exist; days are pruned, so that is not forever.
        final list = map['samples'];
        if (list is! List) return null;
        for (final item in list) {
          if (item is Map) {
            final t = item['t'];
            final b = item['bpm'];
            if (t is num && b is num) {
              samples.add(HrSample(timeMs: t.toInt(), bpm: b.toInt()));
            }
          }
        }
      }
      return (owner: owner, series: HeartDaySeries(
        dateStr: expectDate,
        // Stored series are valid-only by the write contract;
        // re-filter on read so a hand-edited or legacy file can
        // never smuggle a failed-read 0 into the chart.
        samples: validHrSamples(samples),
        coveredThroughMs: (map['coveredThroughMs'] as num?)?.toInt() ?? 0,
        complete: map['complete'] == true,
        verifiedFromMs: owner != null && map['verifiedFromMs'] is int
            ? map['verifiedFromMs'] as int : null,
        verifiedThroughMs: owner != null && map['verifiedThroughMs'] is int
            ? map['verifiedThroughMs'] as int : null,
      ));
    } catch (_) {
      return null;
    }
  }

  /// Above this many samples in a day, the JSON encode moves to a
  /// background isolate (see [_encodeDayAsync]). A day of a few
  /// hundred samples encodes in well under a frame and is not worth
  /// an isolate; a day of tens of thousands is not survivable on the
  /// UI isolate (Dec 23, 2026 — the founder's device holds 38k-86k
  /// samples for today alone, and encoding that blocks the thread
  /// that draws the app for hundreds of milliseconds).
  static const int _encodeOffThreadAboveSamples = 2000;

  /// The compact on-disk shape: the samples as two flat int lists.
  /// [_decodeDayWorker] still reads the original list-of-objects shape.
  Map<String, Object?> _dayPayload(HeartDaySeries day, String? owner) => {
        'ownerEmail': owner,
        'date': day.dateStr,
        'coveredThroughMs': day.coveredThroughMs,
        'complete': day.complete,
        if (day.hasVerifiedPrefix) 'verifiedFromMs': day.verifiedFromMs,
        if (day.hasVerifiedPrefix) 'verifiedThroughMs': day.verifiedThroughMs,
        't': <int>[for (final s in day.samples) s.timeMs],
        'b': <int>[for (final s in day.samples) s.bpm],
      };

  /// The day as JSON, off the UI isolate once the day is big enough
  /// to be worth it. The flat lists are what crosses to the isolate:
  /// cheap to send, and nothing the size of the day is ever built on
  /// the UI isolate.
  /// Returns a [String] outright for a small day, so the write keeps
  /// landing in the same microtask it always did, and a [Future] only
  /// when the work really went to an isolate.
  FutureOr<String> _encodeDayAsync(HeartDaySeries day, String? owner) {
    final payload = _dayPayload(day, owner);
    if (day.samples.length <= _encodeOffThreadAboveSamples) {
      return jsonEncode(payload);
    }
    return compute(_encodeDayPayload, payload);
  }

  /// Loads the index and the paint-critical days (today,
  /// yesterday) into memory; other days load lazily through
  /// [readDay]. Owner enforcement mirrors the other health
  /// stores: series recorded under a different account are
  /// wiped, never served (ACCEPTANCE B3).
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
        _readGeneration++;
        // Another account's series: wipe files + memory.
        for (final d in dayList) {
          unawaited(_deleteDayFile(d));
        }
        _days.clear();
        _unpersisted.clear();
        _knownDates.clear();
        _ownerEmail = email;
        await _persistIndex(const []);
        return;
      }
      _ownerEmail = email ?? storedOwner;
      final today = DateTime.now();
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
      final todayStr = _dateStrOf(today);
      final yesterdayStr =
          _dateStrOf(_calendarDaysBefore(today, 1));
      for (final d in [todayStr, yesterdayStr]) {
        if (keep.contains(d)) await readDay(d);
      }
    } catch (_) {
      // A failed warm leaves memory empty; reads fall back to
      // disk lazily and the screen keeps its other seeds.
    }
  }

  /// Cache-parity owner guard (B3): a different signed-in
  /// account drops every series in memory and on disk.
  /// Returns true when a wipe happened (owner-gate revision:
  /// callers that seeded UI state before the claim need to
  /// know their seed's source is gone).
  Future<bool> clearIfOwnerMismatch(String? currentEmail) async {
    final email = _normEmail(currentEmail);
    if (email == null) return false;
    if (_ownerEmail != null && _ownerEmail != email) {
      _readGeneration++;
      final dates = _knownDates.toList();
      _days.clear();
      _unpersisted.clear();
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
    final yesterdayStr =
        _dateStrOf(_calendarDaysBefore(today, 1));
    if (dateStr == todayStr || dateStr == yesterdayStr) return false;
    final cutoff =
        _dateStrOf(_calendarDaysBefore(today, retentionDays));
    return dateStr.compareTo(cutoff) < 0;
  }

  Future<void> _persistIndex(List<String> days) async {
    try {
      await _writeIndexFile(jsonEncode({
        'format': heartInstantLoadMarker,
        'ownerEmail': _ownerEmail,
        'days': days,
      }));
    } catch (_) {
      // Index loss is recoverable: day files remain readable
      // by date through readDay.
    }
  }

  /// What a persisted day holds, cheaply. Today is re-read and
  /// re-written by every capture pass, and on a device whose day
  /// holds tens of thousands of samples most of those passes write
  /// byte-identical JSON. Comparing this first turns that into no
  /// work at all (Dec 23, 2026).
  static String _daySignature(HeartDaySeries day, String? owner) =>
      '${owner ?? ''}|${day.dateStr}|${day.samples.length}'
      '|${day.coveredThroughMs}|${day.complete}'
      '|${day.verifiedFromMs}|${day.verifiedThroughMs}'
      '|${day.hasVerifiedPrefix ? Object.hashAll(day.samples.map((s) => Object.hash(s.timeMs, s.bpm))) : ''}'
      '|${day.samples.isEmpty ? '' : day.samples.first.timeMs}'
      '|${day.samples.isEmpty ? '' : day.samples.last.timeMs}'
      '|${day.samples.isEmpty ? '' : day.samples.last.bpm}';

  final Map<String, String> _persistedSignatures = {};

  Future<void> _persistDay(HeartDaySeries day) {
    _unpersisted.add(day.dateStr);
    final owner = _ownerEmail;
    final generation = _readGeneration;
    bool current() => generation == _readGeneration && owner == _ownerEmail;
    final task = _writeChain.then((_) async {
      try {
        // A date pruned after this write was queued is no
        // longer in the known set: skip the write, or the
        // prune's delete would be undone by the resurrection.
        if (!current() || !_knownDates.contains(day.dateStr)) return;
        final signature = _daySignature(day, owner);
        if (_persistedSignatures[day.dateStr] == signature) return;
        try {
          final encoded = _encodeDayAsync(day, owner);
          final payload = encoded is String ? encoded : await encoded;
          if (!current()) return;
          await _writeDayFile(day.dateStr, payload);
          if (!current()) return;
          _persistedSignatures[day.dateStr] = signature;
          await _persistIndex(_knownDates.toList()..sort());
        } catch (_) {
          // A failed persist loses only the speed-up; the read
          // paths remain the fallback, exactly as before. Drop
          // the recorded signature so the next write retries
          // rather than matching and skipping.
          _persistedSignatures.remove(day.dateStr);
        }
      } finally {
        // The day is settled either way: it may be evicted from
        // residency now (a failed write leaves the file behind,
        // which the next pass rewrites).
        if (current() && identical(_days[day.dateStr], day)) {
          _unpersisted.remove(day.dateStr);
        }
      }
    });
    _writeChain = task;
    return task;
  }

  /// The tail of the serialized disk-write chain. Writes are
  /// fire-and-forget for callers (see [writeDay]); tests await
  /// this to observe the disk state deterministically.
  Future<void> get pendingWrites => _writeChain;

  /// Replaces a day's series wholesale — the write after a
  /// clean FULL read of the day (the capture walk, or the
  /// screen's first full read of a series-less day). Samples
  /// are valid-filtered and sorted here; the caller states the
  /// coverage honestly via [coveredThroughMs] / [complete].
  ///
  /// The memory update is immediate; the disk persist is
  /// QUEUED on the write chain and NOT awaited — a wedged or
  /// slow storage layer must never block a capture or a load
  /// on this store (the _init doctrine: a wedged store must
  /// not reproduce the "nothing loads" failure). Tests observe
  /// the disk through [pendingWrites].
  Future<void> writeDay({
    required String dateStr,
    required Iterable<HrSample> samples,
    required int coveredThroughMs,
    required bool complete,
    String? ownerEmail,
    int? verifiedFromMs,
  }) async {
    bindToAccount(ownerEmail);
    final owner = _normEmail(ownerEmail);
    if (owner != _ownerEmail) return;
    final day = HeartDaySeries(
      dateStr: dateStr,
      samples: validHrSamples(samples.toList()),
      coveredThroughMs: coveredThroughMs,
      complete: complete,
      verifiedFromMs: owner == null ? null : verifiedFromMs,
      verifiedThroughMs: owner == null || verifiedFromMs == null ? null : coveredThroughMs,
    );
    _putResident(dateStr, day);
    _knownDates.add(dateStr);
    unawaited(_persistDay(day));
    _prune(DateTime.now());
  }

  /// Merges [samples] into a day's series per timestamp
  /// (incoming wins — the cache's B-01 merge rule) and,
  /// when [coveredThroughMs] is non-null, advances the
  /// watermark. Watermark contract: the caller passes a
  /// coverage bound only for a span it read CLEAN and
  /// CONTIGUOUS with the existing coverage (delta reads start
  /// at or before the current watermark); the store enforces
  /// monotonicity and never lets [complete] regress. A null
  /// [coveredThroughMs] merges samples without moving the
  /// watermark (a partial read's samples are real, its
  /// coverage claim is not).
  Future<void> mergeDay({
    required String dateStr,
    required Iterable<HrSample> samples,
    int? coveredThroughMs,
    bool complete = false,
    String? ownerEmail,
    int? verifiedReadFromMs,
  }) async {
    bindToAccount(ownerEmail);
    final owner = _normEmail(ownerEmail);
    if (owner != _ownerEmail) return;
    final generation = _readGeneration;
    final existing = await readDay(dateStr);
    if (generation != _readGeneration || owner != _ownerEmail) return;
    final civil = DateTime.tryParse(dateStr);
    final start = civil == null ? null : DateTime(civil.year, civil.month,
        civil.day).millisecondsSinceEpoch;
    final end = civil == null ? null : DateTime(civil.year, civil.month,
        civil.day + 1).millisecondsSinceEpoch;
    final previousThrough = existing?.hasVerifiedPrefix == true
        ? existing?.verifiedThroughMs : null;
    final from = verifiedReadFromMs;
    final through = coveredThroughMs;
    // Proof is extended only by a genuinely examined contiguous
    // range. Replacing a verified interval requires that its whole
    // range was examined; don't mix an unverified chart update into
    // the prefix or move a valid watermark backward.
    final extendsProof = owner != null && start != null && end != null &&
        from != null && through != null && from >= start &&
        from <= (previousThrough ?? start) &&
        through > from && through <= end &&
        through >= (previousThrough ?? start);
    final nextThrough = extendsProof ? through : previousThrough;
    final byTime = <int, HrSample>{
      if (existing != null)
        for (final sample in existing.samples)
          if (!extendsProof ||
              sample.timeMs < from || sample.timeMs >= through)
            sample.timeMs: sample,
      for (final sample in validHrSamples(samples.toList()))
        if ((extendsProof && sample.timeMs >= from) ||
            (!extendsProof && (previousThrough == null ||
                sample.timeMs >= previousThrough)))
          sample.timeMs: sample,
    };
    final merged = byTime.values.toList()
      ..sort((a, b) => a.timeMs.compareTo(b.timeMs));
    final existingWatermark = existing?.coveredThroughMs ?? 0;
    final watermark = coveredThroughMs == null
        ? existingWatermark
        : (coveredThroughMs > existingWatermark
            ? coveredThroughMs
            : existingWatermark);
    final day = HeartDaySeries(
      dateStr: dateStr,
      samples: merged,
      coveredThroughMs: watermark,
      complete: complete || (existing?.complete ?? false),
      verifiedFromMs: nextThrough == null ? null : start,
      verifiedThroughMs: nextThrough,
    );
    _putResident(dateStr, day);
    _knownDates.add(dateStr);
    unawaited(_persistDay(day));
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


/// [HeartDaySeriesStore._encodeDayAsync]'s isolate body. Must stay
/// top-level — [compute] can only run a top-level or static
/// function.
String _encodeDayPayload(Map<String, Object?> payload) =>
    jsonEncode(payload);
