import 'package:tabs_lab/src/data/body_figure_store.dart';

/// What a typical adult's WHOLE day of energy expenditure comes to,
/// resting burn included — the fallback the Home Total cal ring
/// gauges against when the profile cannot say (founder, Dec 31
/// 2026: "let's use my own age weight and sex. If it can't figure
/// that out default to the normal average for an adult"). It is the
/// midpoint of the widely published daily energy figures, 2,500
/// kcal/day for men and 2,000 for women.
const double kTypicalDailyTotalEnergyKcal = 2250;

/// Lightly active multiplier applied to resting burn to reach a
/// whole day's expenditure. Health Connect's total energy is what a
/// real day comes to, chores and walking included, so the reference
/// it is gauged against must be a day's burn and not bare BMR. 1.45
/// sits between sedentary (1.2) and moderately active (1.55).
const double _activityFactor = 1.45;

/// The band a personal reference is kept inside, so one mistyped
/// profile field can't make the ring meaningless.
const double _minReference = 1200;
const double _maxReference = 5000;

/// A personal whole-day burn from the profile's age, weight, height
/// and sex: Mifflin-St Jeor resting energy times [_activityFactor].
/// Mifflin-St Jeor needs all three measurements, so a profile
/// missing any of them returns null and the caller falls back to
/// [kTypicalDailyTotalEnergyKcal]. Sex follows the app's figure
/// resolution (profile gender, then the connected data's signals,
/// then man) — see [resolveBodyFigure].
double? personalDailyTotalEnergyKcal({
  int? age,
  double? weightKg,
  double? heightCm,
  BodyFigureVariant? sex,
}) {
  if (age == null || weightKg == null || heightCm == null) return null;
  if (age <= 0 || weightKg <= 0 || heightCm <= 0) return null;
  // Out-of-range profile values (a weight in pounds typed as kg, an
  // age of 300) would produce a reference that gauges nothing.
  if (age > 120 || weightKg > 400 || heightCm > 260 || heightCm < 90) {
    return null;
  }
  final restingEnergy = 10 * weightKg +
      6.25 * heightCm -
      5 * age +
      (sex == BodyFigureVariant.female ? -161 : 5);
  final total = restingEnergy * _activityFactor;
  if (total < _minReference || total > _maxReference) return null;
  return total;
}

/// The reference the Total cal ring fills toward: the user's own
/// whole-day burn when the profile can say, otherwise the average
/// adult's.
double dailyTotalEnergyReference({
  int? age,
  double? weightKg,
  double? heightCm,
  BodyFigureVariant? sex,
}) =>
    personalDailyTotalEnergyKcal(
      age: age,
      weightKg: weightKg,
      heightCm: heightCm,
      sex: sex,
    ) ??
    kTypicalDailyTotalEnergyKcal;
