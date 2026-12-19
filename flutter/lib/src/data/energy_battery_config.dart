/// The single home for every Energy Battery constant. The defaults are the
/// shipped values; changing a field changes the product, so edit with care.
///
/// The founder bounds ([b0Floor], [b0Ceiling]) are hard clamps applied to every
/// calibrated or refined B0 regardless of the other fields.
class EnergyBatteryConfig {
  // Shipped values as compile-time constants, so enums and public const
  // names can read them.
  static const double defaultRestRate = 0.0;
  static const double defaultSteadyRate = 0.25;
  static const double defaultHighRate = 1.0;
  static const double defaultPeakRate = 2.0;
  static const int defaultCalibrationValidDays = 7;
  static const int defaultCalibrationWindowDays = 28;
  static const int defaultCalibrationFreshDays = 7;

  const EnergyBatteryConfig({
    this.restRate = defaultRestRate,
    this.steadyRate = defaultSteadyRate,
    this.highRate = defaultHighRate,
    this.peakRate = defaultPeakRate,
    this.restCeilingOffset = 10.0,
    this.highLineOffset = 30.0,
    this.highLineCap = 100.0,
    this.peakOffset = 20.0,
    this.peakCap = 120.0,
    this.b0Floor = 15.0,
    this.b0Ceiling = 120.0,
    this.morningTiers = const [45, 60, 75, 90, 100],
    this.scoreTierMinimums = const [80, 65, 50, 35],
    this.calibrationValidDays = defaultCalibrationValidDays,
    this.calibrationWindowDays = defaultCalibrationWindowDays,
    this.calibrationFreshDays = defaultCalibrationFreshDays,
    this.normalizationWindowDays = 14,
    this.validDayWakingMinutes = 480,
    this.segmentCapMinutes = 5,
    this.refineWeeklyFraction = 0.05,
    this.spikeEuWeight = 0.5,
    this.peakEuWeight = 2.0,
  });

  /// Shipped values.
  static const EnergyBatteryConfig defaults = EnergyBatteryConfig();

  // Zone rates, EU per minute.
  final double restRate;
  final double steadyRate;
  final double highRate;
  final double peakRate;

  // Heart-rate zone lines relative to the resting baseline.
  final double restCeilingOffset;
  final double highLineOffset;
  final double highLineCap;
  final double peakOffset;
  final double peakCap;

  // Founder bounds on B0 (hard clamps).
  final double b0Floor;
  final double b0Ceiling;

  // Morning start tiers, percent, ascending; score minimums map the best
  // tier first (score >= minimums[0] gives the top tier).
  final List<int> morningTiers;
  final List<int> scoreTierMinimums;

  // Calibration.
  final int calibrationValidDays;
  final int calibrationWindowDays;

  /// Fresh-history window for the initial calibration (Tyson's ruling,
  /// Dec 17, 2026): stored history counts toward calibration only when it
  /// reaches into the last this-many days; older history counts only when
  /// it landed on or after the account's first-bound date.
  final int calibrationFreshDays;
  final int normalizationWindowDays;
  final int validDayWakingMinutes;
  final int segmentCapMinutes;
  final double refineWeeklyFraction;

  // Aggregate EU weights.
  final double spikeEuWeight;
  final double peakEuWeight;
}
