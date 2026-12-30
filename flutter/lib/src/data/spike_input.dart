/// Spikes input send (S2, Dec 12, 2026 — server-side Spikes
/// derivation DESIGN §§3, 4.1, 8): the phone ships the per-day
/// timestamps of the day's valid heart-rate readings at or over
/// 100 bpm (`spikeHighMs`), so the server can derive the Spikes
/// count itself.
///
/// Why this input suffices (DESIGN §3): the stored count's walk
/// ([computeDailyHrSpikeSummary]) mutates state only on ≥100
/// readings, and a ≥100 reading is never zero-filtered — so the
/// count is a pure function of the sorted multiset of those
/// readings' timestamps. Extraction is a FILTER over samples the
/// caller already holds: never a new Health Connect read.
///
/// ABSENCE SEMANTICS (binding): a day with no valid ≥100 readings
/// — including any no-data day — has NO input. The extraction
/// returns null and the payload OMITS the `spikeHighMs` key. An
/// empty list is never produced and never sent: it could read as
/// a derived 0, and absence is the only correct encoding.
///
/// This file does not compute, store, or send the phone's own
/// `spikeCount`; that path is untouched.
library;

import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/heart_aggregate.dart';

/// The per-day payload key (POST /api/sync/daily-biometrics).
const String spikeHighMsKey = 'spikeHighMs';

/// The day's `spikeHighMs`: the `timeMs` of every sample with
/// `bpm > 0` and `bpm >= ` [DailyHrSummary.spikeThresholdBpm],
/// duplicates preserved, sorted ascending (the walk's own order;
/// the server re-sorts regardless). Null — ABSENCE — when no
/// sample qualifies.
List<int>? extractSpikeHighMs(List<HrSample> samples) {
  final highMs = <int>[
    for (final s in samples)
      if (s.bpm > 0 && s.bpm >= DailyHrSummary.spikeThresholdBpm) s.timeMs,
  ];
  if (highMs.isEmpty) return null;
  highMs.sort();
  return highMs;
}

/// One per-day POST row: the store row's own [DailyBiometrics.toJson]
/// (unchanged — the store blob and the existing payload share that
/// shape) plus `spikeHighMs` when, and only when, the day has a
/// non-empty input.
Map<String, dynamic> dailyBiometricsPayloadRow(DailyBiometrics row,
    {List<int>? spikeHighMs}) {
  final json = row.toJson();
  if (spikeHighMs != null && spikeHighMs.isNotEmpty) {
    json[spikeHighMsKey] = List<int>.unmodifiable(spikeHighMs);
  }
  return json;
}

/// In-memory, per-isolate holding area for inputs extracted from
/// fully clean day reads, keyed by the date the phone walked (the
/// server never re-buckets). Deliberately NOT persisted and NOT
/// part of [HealthHistoryStore]: the store and its blob shape are
/// untouched, and a lost entry costs nothing — the next clean read
/// of that day records it again, and the server's upsert keeps
/// the last complete send.
///
/// Every record is a COMPLETE day input from a clean read (never a
/// delta): it replaces any pending entry for the date, and an
/// absent input removes it. [recordedAtMs] survives the release of
/// a sent input so a trigger can tell whether a clean read of the
/// day already happened since it fired.
class SpikeInputLedger {
  final Map<String, List<int>> _pending = {};
  final Map<String, ({int atMs, int? count, HealthHistoryStoreStamp? owner,
      CoveredHeartAggregate? aggregate})>
      _records = {};

  void record(
    String date,
    List<int>? highMs, {
    required int atMs,
    int? count,
    HealthHistoryStoreStamp? owner,
    CoveredHeartAggregate? aggregate,
  }) {
    _records[date] = (atMs: atMs, count: count, owner: owner,
        aggregate: aggregate);
    if (highMs == null || highMs.isEmpty) {
      _pending.remove(date);
    } else {
      _pending[date] = List<int>.unmodifiable(highMs);
    }
  }

  /// The pending input for [date], or null (absent).
  List<int>? highMsFor(String date) => _pending[date];

  /// When a clean read of [date] last recorded its input (epoch
  /// ms), or null when none has in this isolate.
  int? recordedAtMs(String date) => _records[date]?.atMs;

  int? countFor(String date) => _records[date]?.count;

  CoveredHeartAggregate? aggregateFor(String date) => _records[date]?.aggregate;

  bool isForOwner(String date, HealthHistoryStoreStamp stamp) {
    final record = _records[date];
    return record != null &&
        (record.owner == stamp || (record.owner == null && stamp.email == null));
  }

  /// Release inputs a POST landed — only where the entry is still
  /// the exact list that was sent (a newer record made while the
  /// POST was in flight stays pending for the next run).
  void releaseSent(Map<String, List<int>> sent) {
    sent.forEach((date, highMs) {
      if (identical(_pending[date], highMs)) _pending.remove(date);
    });
  }
}
