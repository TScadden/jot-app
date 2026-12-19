import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/data/health_history_store.dart';
import 'package:tabs_lab/src/data/surface_hrv.dart';

void main() {
  const date = '2026-12-19';
  const prior = '2026-12-18';
  const stored = {
    date: DailyBiometrics(date: date, hrvSdnnMs: 45, hrvRmssdMs: 999),
    prior: DailyBiometrics(date: prior, hrvRmssdMs: 999),
  };
  final t = DateTime(2026, 12, 19, 12).millisecondsSinceEpoch;
  final samples = [
    HrvSdnnSample(t: t, ms: 60),
    HrvSdnnSample(t: t, ms: 60),
    HrvSdnnSample(t: t + 1000, ms: 90),
  ];

  test('Apple Health SDNN excludes RMSSD and exact sample duplicates', () {
    final result = mergeSurfaceSdnn(
      stored: stored,
      dates: {prior, date},
      outcome: HcReadOutcome(value: samples),
    );
    expect(result.values, {date: 75});
    expect(result.failed, isFalse);
    expect(result.partial, isFalse);
  });

  test('partial SDNN does not overwrite an existing complete day', () {
    final result = mergeSurfaceSdnn(
      stored: stored,
      dates: {prior, date},
      outcome: HcReadOutcome(value: samples, partialCode: 'PARTIAL'),
    );
    expect(result.values, {date: 45});
    expect(result.partial, isTrue);
  });

  test('failed SDNN keeps stored SDNN without implying a fresh read', () {
    final result = mergeSurfaceSdnn(
      stored: stored,
      dates: {prior, date},
      outcome: HcReadOutcome(
        value: const <HrvSdnnSample>[],
        errorCode: 'READ_FAILED',
      ),
    );
    expect(result.values, {date: 45});
    expect(result.failed, isTrue);
  });
}
