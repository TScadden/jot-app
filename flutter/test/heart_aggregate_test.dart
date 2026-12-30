import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_data.dart';
import 'package:tabs_lab/src/data/heart_aggregate.dart';
import 'package:tabs_lab/src/data/heart_day_series_store.dart';

int _at(int day, int hour, [int minute = 0]) =>
    DateTime(2026, 12, day, hour, minute).millisecondsSinceEpoch;

const _date = '2026-12-29';

HeartDaySeries _series(int coveredThroughMs,
        {bool complete = false, int? lastSampleMs}) =>
    HeartDaySeries(
      dateStr: _date,
      samples: [
        HrSample(timeMs: _at(29, 2), bpm: 111),
        HrSample(timeMs: lastSampleMs ?? _at(29, 6, 15), bpm: 62),
      ],
      coveredThroughMs: coveredThroughMs,
      complete: complete,
    );

HeartAggregate _aggregate(HeartDaySeries? series, DateTime now) =>
    HeartAggregate.of(series, dateStr: _date, now: now);

void main() {
  test('#76: a clean 06:15 read asked for in the afternoon is partial', () {
    final series = _series(_at(29, 6, 15));
    expect(_aggregate(series, DateTime(2026, 12, 29, 6, 20)).partial, isFalse);
    final afternoon = _aggregate(series, DateTime(2026, 12, 29, 13, 33));
    expect(afternoon.partial, isTrue);
    expect(afternoon.coveredThroughMs, _at(29, 6, 15));
  });

  test('cold start: a fresh store reading the morning file from disk '
      'still reports partial', () async {
    final files = <String, String>{};
    String? index;
    HeartDaySeriesStore open() => HeartDaySeriesStore.testInstance()
      ..debugSetIO(
        readDay: (d) async => files[d],
        writeDay: (d, j) async => files[d] = j,
        deleteDay: (d) async => files.remove(d),
        readIndex: () async => index,
        writeIndex: (j) async => index = j,
      );
    final writer = open();
    await writer.writeDay(
      dateStr: _date,
      samples: _series(0).samples,
      coveredThroughMs: _at(29, 6, 15),
      complete: false,
      ownerEmail: 'a@b.c',
    );
    await writer.pendingWrites;

    final saved = await open().readSavedDayForSync(_date, 'a@b.c');
    expect(saved, isNotNull);
    expect(_aggregate(saved, DateTime(2026, 12, 29, 13, 33)).partial, isTrue);
  });

  test('the slack is inclusive at 30 minutes', () {
    final series = _series(_at(29, 13));
    expect(_aggregate(series, DateTime(2026, 12, 29, 13, 30)).partial, isFalse);
    expect(_aggregate(series, DateTime(2026, 12, 29, 13, 31)).partial, isTrue);
  });

  test('an aggregate goes partial as the clock moves on', () {
    final aggregate =
        _aggregate(_series(_at(29, 6, 15)), DateTime(2026, 12, 29, 6, 20));
    expect(aggregate.partial, isFalse);
    expect(aggregate.isPartialAt(DateTime(2026, 12, 29, 13)), isTrue);
  });

  test('a past day is judged against its end, not its saved flag', () {
    final next = DateTime(2026, 12, 30, 9);
    expect(_aggregate(_series(_at(29, 23, 50), complete: true), next).partial,
        isTrue);
    expect(_aggregate(_series(_at(30, 0)), next).partial, isFalse);
  });

  test('no evidence withholds today and leaves a past row alone', () {
    final now = DateTime(2026, 12, 29, 13);
    expect(heartTotalsWithheld(null, dateStr: _date, now: now), isTrue);
    expect(heartTotalsWithheld(null, dateStr: '2026-12-28', now: now), isFalse);
  });

  test('a stale recorded read is withheld, a current one is not', () {
    final now = DateTime(2026, 12, 29, 13);
    expect(
        heartTotalsWithheld(null,
            dateStr: _date, now: now, readAtMs: _at(29, 6, 15)),
        isTrue);
    expect(
        heartTotalsWithheld(null,
            dateStr: _date, now: now, readAtMs: _at(29, 12, 45)),
        isFalse);
  });

  test('a delta resumes from the last sample when the watermark ran ahead of '
      'it, so late-synced readings are picked up', () {
    expect(heartResumeFromMs(_series(_at(29, 13))), _at(29, 6, 15));
    expect(
        heartResumeFromMs(
            _series(_at(29, 13), lastSampleMs: _at(29, 12, 50))),
        _at(29, 13));
  });
}
