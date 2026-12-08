import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'health_history_store.dart';
import 'heart_day_detail_store.dart';
import 'session_store.dart';
import 'tabs_day.dart';

@immutable
class WearTodayPayload {
  final int v = 1;
  final String date;
  final int? score;
  final int? scoreComputedAtMs;
  final int? spikes;
  final int generatedAtMs;

  const WearTodayPayload({
    required this.date,
    required this.score,
    required this.scoreComputedAtMs,
    required this.spikes,
    required this.generatedAtMs,
  });

  Map<String, Object?> toJson() => {
    'v': v,
    'date': date,
    'score': score,
    'scoreComputedAtMs': scoreComputedAtMs,
    'spikes': spikes,
    'generatedAtMs': generatedAtMs,
  };
}

/// [scoreRow], [scoreMeta], and [dayDetail] belong to the local date of [now].
WearTodayPayload buildWearTodayPayload({
  required DailyBiometrics? scoreRow,
  DailyScoreMeta? scoreMeta,
  required HeartDayDetail? dayDetail,
  required DateTime now,
}) {
  final score = scoreRow?.dailyScore;
  return WearTodayPayload(
    date: tabsDayFormat(now.toLocal()),
    score: score,
    scoreComputedAtMs: score == null ? null : scoreMeta?.computedAt,
    spikes: dayDetail?.spikesCard.spikeCount,
    generatedAtMs: now.millisecondsSinceEpoch,
  );
}

class WearCompanionSync {
  static const _channel = MethodChannel(
    'com.notel.notel.playground.flutter/wear',
  );

  static final instance = WearCompanionSync(
    HealthHistoryStore.instance,
    HeartDayDetailStore.instance,
    SessionStore(),
  );

  final HealthHistoryStore _historyStore;
  final HeartDayDetailStore _detailStore;
  final SessionStore _sessionStore;
  final DateTime Function() _now;

  WearCompanionSync(
    this._historyStore,
    this._detailStore,
    this._sessionStore, [
    this._now = DateTime.now,
  ]);

  Future<void> pushToday() async {
    try {
      final now = _now().toLocal();
      final date = tabsDayFormat(now);
      final email = await _currentEmail();
      DailyBiometrics? scoreRow;
      DailyScoreMeta? scoreMeta;
      HeartDayDetail? dayDetail;
      if (email != null && email.isNotEmpty) {
        dayDetail = await _detailStore.readDay(date, forOwner: email);
        final row = await _historyStore.readDay(date);
        if (_historyStore.ownerEmail == email) {
          scoreRow = row;
          scoreMeta = _historyStore.scoreMetaFor(date);
        }
        if (await _currentEmail() != email) return;
      }
      final payload = buildWearTodayPayload(
        scoreRow: scoreRow,
        scoreMeta: scoreMeta,
        dayDetail: dayDetail,
        now: now,
      );
      await _channel.invokeMethod<void>('putToday', jsonEncode(payload));
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Wear companion sync failed (${error.runtimeType})');
      }
    }
  }

  Future<String?> _currentEmail() async =>
      (await _sessionStore.readEmail())?.trim().toLowerCase();
}
