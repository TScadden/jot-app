import 'package:flutter/services.dart';

import 'health_connect_service.dart';
import 'session_store.dart';

/// Only named, standard Health Connect measurements. These are NOT
/// replacements for Withings' proprietary skeletal muscle metrics.
enum WithingsMetric {
  weight('Weight', 'kg'),
  height('Height', 'cm'),
  boneMass('Bone mass', 'kg', needsOptionalGrant: true),
  leanBodyMass('Lean body mass', 'kg', needsOptionalGrant: true),
  bodyFat('Body fat percentage', '%', needsOptionalGrant: true),
  bodyTemperature('Body temperature (point reading)', '°C', needsOptionalGrant: true),
  bloodPressure('Blood pressure', 'mmHg'),
  restingHeartRate('Resting heart rate', 'bpm'),
  hrv('Heart rate variability (RMSSD)', 'ms'),
  respiratoryRate('Respiratory rate', 'breaths/min'),
  bmr('Basal metabolic rate', 'kcal/day');

  const WithingsMetric(this.label, this.unit, {this.needsOptionalGrant = false});

  final String label;
  final String unit;
  final bool needsOptionalGrant;
}

enum WithingsReadStatus { ready, permission, unavailable, limit }

typedef WithingsReading = ({int timeMs, double value, double? second});

class WithingsReadResult {
  const WithingsReadResult(this.status, [this.readings = const []]);

  final WithingsReadStatus status;
  final List<WithingsReading> readings;
}

/// No local persistence, sync, analytics, AI or export. Call only from the
/// authenticated, consented foreground readings screen. The provider is an
/// Android Health Connect package, not a direct vendor login.
class WithingsHealthConnectService {
  WithingsHealthConnectService({
    MethodChannel? channel,
  }) : _channel =
            channel ?? const MethodChannel(HealthConnectService.channelName);

  static const sourcePackage = 'com.withings.wiscale2';
  final MethodChannel _channel;

  Future<WithingsReadResult> read(WithingsMetric metric, int days,
      {bool latestPerDay = false}) async {
    const unavailable = WithingsReadResult(WithingsReadStatus.unavailable);
    if (days != 7 && days != 30) return unavailable;
    try {
      final raw = await _channel
          .invokeMethod<Map>('readWithingsMeasurements', {
            'metric': metric.name,
            'days': days,
            if (latestPerDay) 'latestPerDay': true,
          })
          .timeout(const Duration(seconds: 16));
      if (raw == null) return unavailable;
      switch (raw['status']) {
        case 'permission':
          return const WithingsReadResult(WithingsReadStatus.permission);
        case 'limit':
          return const WithingsReadResult(WithingsReadStatus.limit);
        case 'ready':
          break;
        default:
          return unavailable;
      }
      final rows = raw['records'];
      if (raw['source'] != sourcePackage ||
          raw['metric'] != metric.name ||
          rows is! List ||
          rows.length > 4000) {
        return unavailable;
      }
      final unique = <WithingsReading>{};
      for (final row in rows) {
        if (row is! Map) return unavailable;
        final t = row['t'];
        final value = row['value'];
        final second = row['second'];
        final paired = metric == WithingsMetric.bloodPressure;
        if (t is! int ||
            t <= 0 ||
            t > 8640000000000000 ||
            value is! num ||
            !value.isFinite ||
            value < 0 ||
            (paired && second == null) ||
            (!paired && second != null) ||
            (second != null &&
                (second is! num || !second.isFinite || second < 0))) {
          return unavailable;
        }
        unique.add((
          timeMs: t,
          value: value.toDouble(),
          second: (second as num?)?.toDouble(),
        ));
      }
      final sorted = unique.toList()
        ..sort((a, b) {
          final time = b.timeMs.compareTo(a.timeMs);
          if (time != 0) return time;
          final value = b.value.compareTo(a.value);
          if (value != 0) return value;
          return (b.second ?? 0).compareTo(a.second ?? 0);
        });
      return WithingsReadResult(
          WithingsReadStatus.ready, List.unmodifiable(sorted));
    } catch (_) {
      return unavailable;
    }
  }

  /// Request one optional body measurement only, never the generic health
  /// permission set or an ongoing vendor permission. UI owns disclosure.
  /// A completed request is NOT proof of a grant; next read checks OS access.
  Future<bool> requestOptionalPermission(WithingsMetric metric) async {
    if (!metric.needsOptionalGrant) return false;
    try {
      await _channel
          .invokeMethod<List>('requestWithingsMeasurementPermission', {
            'metric': metric.name,
          })
          .timeout(const Duration(minutes: 4));
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// Only newly exposed direct measurements in Key Metrics. Existing generic
/// metrics are deliberately not duplicated here.
const withingsAdditionalMetrics = [
  WithingsMetric.bodyFat,
  WithingsMetric.leanBodyMass,
  WithingsMetric.boneMass,
  WithingsMetric.bodyTemperature,
  WithingsMetric.bmr,
];

typedef WithingsOwnerStamp = ({int generation, String owner});

Future<WithingsOwnerStamp?> readWithingsOwner(SessionStore sessions) async {
  try {
    return await sessions.withCredentials((generation) async {
      final owner = await sessions.readUserId() ??
          (await sessions.readEmail())?.trim().toLowerCase();
      final token = await sessions.readToken();
      if (generation == null || owner == null || owner.trim().isEmpty ||
          token == null || token.trim().isEmpty ||
          await sessions.readEmailVerified() == false) {
        return null;
      }
      return (generation: generation, owner: owner);
    });
  } catch (_) {
    return null;
  }
}

/// Display conventions of existing Tabs profile/Key Metrics, with raw HC
/// canonical values and timestamps retained unmodified.
double withingsDisplayValue(double value, WithingsMetric metric) => switch (metric) {
  WithingsMetric.weight || WithingsMetric.boneMass || WithingsMetric.leanBodyMass =>
    value / 0.45359237,
  WithingsMetric.height => value / 2.54,
  WithingsMetric.bodyTemperature => value * 9 / 5 + 32,
  _ => value,
};
String withingsDisplayUnit(WithingsMetric metric) => switch (metric) {
  WithingsMetric.weight || WithingsMetric.boneMass || WithingsMetric.leanBodyMass => 'lb',
  WithingsMetric.height => 'in',
  WithingsMetric.bodyTemperature => '°F',
  _ => metric.unit,
};
String withingsNumber(double value) => value == value.truncateToDouble()
    ? value.toStringAsFixed(0) : value.toStringAsFixed(2);

/// Temperature differences are scaled without the absolute Fahrenheit offset.
double withingsDisplayDelta(double delta, WithingsMetric metric) =>
    metric == WithingsMetric.bodyTemperature ? delta * 9 / 5 : withingsDisplayValue(delta, metric);
