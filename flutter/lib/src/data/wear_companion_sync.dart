import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'health_history_store.dart';
import 'heart_day_detail_store.dart';
import 'session_store.dart';
import 'log_entry_outbox.dart';
import 'quick_log_cache.dart';
import 'quick_log_models.dart';
import 'tabs_backend.dart';
import 'tabs_day.dart';

@immutable
class WearTodayPayload {
  final int v = 1;
  final String date;
  final int? score;
  final int? scoreComputedAtMs;
  final int? spikes;
  final int generatedAtMs;
  final int? generatedUtcOffsetMinutes;

  const WearTodayPayload({
    required this.date,
    required this.score,
    required this.scoreComputedAtMs,
    required this.spikes,
    required this.generatedAtMs,
    this.generatedUtcOffsetMinutes,
  });

  Map<String, Object?> toJson() => {
    'v': v,
    'date': date,
    'score': score,
    'scoreComputedAtMs': scoreComputedAtMs,
    'spikes': spikes,
    'generatedAtMs': generatedAtMs,
    if (generatedUtcOffsetMinutes != null)
      'generatedUtcOffsetMinutes': generatedUtcOffsetMinutes,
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
    generatedUtcOffsetMinutes: now.toLocal().timeZoneOffset.inMinutes,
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

  Future<void>? _noteDrain;

  Future<void> drainPendingWatchNotes(TabsBackend backend) {
    return _noteDrain ??= _drainWatchNotes(backend).whenComplete(() {
      _noteDrain = null;
    });
  }

  Future<void> _drainWatchNotes(TabsBackend backend) async {
    try {
      final pending = await _channel.invokeListMethod<String>(
        'pendingWatchNotes',
      );
      if (pending == null || pending.isEmpty) return;
      final owner = await backend.readEmail();
      final normalizedOwner = LogEntryOutbox.normalizeEmail(owner);
      if (normalizedOwner == null) return;
      final cached = QuickLogCache.instance.snapshot;
      final categories =
          await backend.fetchLogCategoriesOrNull() ??
          (cached.ownerEmail == normalizedOwner ? cached.categories : const []);
      final category =
          categories
              .where((c) => c.name.trim().toLowerCase() == 'general')
              .firstOrNull ??
          categories.firstOrNull;
      if (category == null) return;
      final outbox = LogEntryOutbox.instance;
      for (final raw in pending) {
        final note = jsonDecode(raw) as Map<String, dynamic>;
        if (await backend.readEmail() != owner) break;
        final text = note['text'] as String;
        final entry = QuickLogEntry(
          id: note['id'] as String,
          categoryId: category.id,
          body: text,
          chips: '',
          manualText: text,
          timestamp: note['spokenAtMs'] as int,
        );
        if (!await outbox.stage(
          entry,
          ownerEmail: owner,
          serverKnown: false,
          fromWatch: true,
        )) {
          break;
        }
        final completed = await _channel.invokeMethod<bool>(
          'completeWatchNote',
          entry.id,
        );
        if (completed != true) break;
      }
      unawaited(outbox.flush(backend));
    } catch (error) {
      if (kDebugMode) {
        debugPrint('Watch note drain failed (${error.runtimeType})');
      }
    }
  }

  Future<String?> _currentEmail() async =>
      (await _sessionStore.readEmail())?.trim().toLowerCase();
}
