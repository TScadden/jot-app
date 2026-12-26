# Key Metrics: additional Withings via Android Health Connect readings (draft)

This does not link a Withings account, use Withings' API or request any
Withings credential, paid plan, medical-cloud access or data outside a user's
Android Health Connect permissions. Withings documents the export setup in
[its official support article](https://support.withings.com/hc/en-us/articles/27322856325905-Partner-Apps-Health-Connect-Exporting-Withings-data-into-Health-Connect).
A Withings+ subscription can be required for accounts created on or after
October 13, 2026. The export choices vary by device, subscription and app
version; the support page does not guarantee an exhaustive export matrix.

The writer is [the official Android Withings package](https://play.google.com/store/apps/details?id=com.withings.wiscale2),
`com.withings.wiscale2`. Open Tools → Key Metrics; no separate tool or connected-app entry is added. Existing source-specific onboarding evidence probes
only that package. Recent 7/30 day reads in the existing Key Metrics owner-only section use
Health Connect's DataOrigin filter plus explicit package verification, known
grants, native bounded pagination, no partial-success-as-empty, and record
deduplication by measurement time and exact numeric pair. No database
write, CSV/share, AI/Bandit/MCP, cloud sync, analytics or upload is introduced
by the new view. It does not reinsert records that the generic Health Connect
path already reads. Data remains in memory on the current foreground screen;
the account generation is checked before/after every read, and screen is
cleared on pause/dispose. No display value from an unsupported or blocked
provider is inferred.

## Reading experience

The existing six Key Metrics tiles, profile fallback, offline caches, dates,
and CSV exports remain unchanged. Five additional cards use the same native
MetricTile appearance for Body fat percentage, Lean body mass, Bone mass,
Point body temperature, and BMR. The Withings source section is hidden until the existing native 7-day
Health Connect evidence probe detects a readable record from the Withings
writer. Generic grants, installed apps, selected dates, and missing
additional metrics alone are not source evidence; the probe includes ordinary
weight/height as well as the additional types. It is rechecked after resume
and before Refresh and detail navigation; no data or an unverified outcome
hides the group. A recent record can remain readable after a Withings export
connection is turned off, so this is evidence of readable recent records,
not live vendor linkage. There is no persistently stored connection flag.
The section reads additional measurements explicitly
on Refresh, without re-running generic metrics, and displays only records
on the selected civil day. No carry-forward or guessed values. Tap a card
for source-specific recent history, bounded scatter points (not interpolated),
numeric scale endpoints and optional single-type permission disclosure.
The detail is an ordinary Key Metrics child route, not a separate tool.
No duplicate weight/height/BP/RHR/HRV/RR cards are introduced.

## Scope matrix

| Measurement | Standard HC record | Canonical unit → display | Permission |
|---|---|---|---|
| Bone mass | BoneMassRecord | kg → lb | optional READ_BONE_MASS |
| Lean body mass (not skeletal muscle) | LeanBodyMassRecord | kg → lb | optional READ_LEAN_BODY_MASS |
| Body fat percentage (not fat mass kg) | BodyFatRecord | % | optional READ_BODY_FAT |
| Point body temperature (not continuous average) | BodyTemperatureRecord | °C → °F | optional READ_BODY_TEMPERATURE |
| BMR | BasalMetabolicRateRecord | kcal/day | existing READ_BASAL_METABOLIC_RATE |

These HC types are supported by Android, **not proof that any particular
Withings device writes them**. A granted, completed, empty query says no
Withings records in the selected date range, not a zero measurement. Permission
missing, read failure, and capacity limit are separate. Genuine zero is not
converted to absence. Existing Tabs generic weight, height, BP, HR, HRV, RR, Sleep, activity/steps/calories
and supported workout readings are unchanged; new source-specific screen does
not duplicate larger sampled streams or compute new cross-source values.

Unavailable in the source-specific tool: skeletal muscle mass, skeletal
muscle index, total muscle mass, fat mass kg, nerve response score,
electrodermal assessment, continuous temperature average, Wide Sounds
(stethoscope), and vendor-restricted ECG/AFib, vascular age, SpO2/AHI. No
substitute lean/bone mass for skeletal muscle, infer fat mass from unrelated
weight/percentage measurements, compute continuous temperature from individual
temperature points, or equate EDA/NRS. See [Withings Body profile](https://support.withings.com/hc/en-us/articles/47369706222225-Withings-App-Health-Tab-Body-Profile)
and [Android Health Connect record types](https://developer.android.com/reference/kotlin/androidx/health/connect/client/records/package-summary).
No direct provider API access is attempted; commercial terms and explicit
scoped approval would be separate gating.

## Review before shipping

The four optional permissions are intentionally declared but absent from the
generic required set, requested individually only after a separate in-app
disclosure. Before release, review and obtain Play Console health-data
declaration approval for these specific types, permission-rationale and
privacy policy accuracy, the actual export types offered by Withings and
account subscription, and verify real Android grant/revoke and source read
with an isolated synthetic/dedicated authorized test account/device. Physical
Health Connect end-to-end is separate from Dart mock-channel tests. No
production health disclosure changes or Play upload are part of this draft.
