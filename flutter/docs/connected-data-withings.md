# Connected Data: Withings via Android Health Connect (draft)

This does not link a Withings account, use Withings' API or request any
Withings credential, paid plan, medical-cloud access or data outside a user's
Android Health Connect permissions. Withings documents the export setup in
[its official support article](https://support.withings.com/hc/en-us/articles/27322856325905-Partner-Apps-Health-Connect-Exporting-Withings-data-into-Health-Connect).
A Withings+ subscription can be required for accounts created on or after
October 13, 2026. The export choices vary by device, subscription and app
version; the support page does not guarantee an exhaustive export matrix.

The writer is [the official Android Withings package](https://play.google.com/store/apps/details?id=com.withings.wiscale2),
`com.withings.wiscale2`. The app opens Tools → Connected Data or Connected
Apps → Withings readings. Existing source-specific onboarding evidence probes
only that package. Recent 7/30 day reads in the new owner-only tool use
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

Two-column source-labeled cards (one column at narrow widths or large text)
show genuine latest value, local measurement time, or precise availability.
Setup and unsupported-source disclosure live in an accessible help sheet;
optional permissions retain their explicit just-in-time disclosure. A card
opens a selected 7/30-day detail view with exact reading history and observed
scatter points on elapsed time, without interpolation or invented readings.
Skeletal muscle mass has a dedicated concise unavailable card. Android back
returns from details to the dashboard before exiting the tool.

## Scope matrix

| Measurement | Standard HC record | Canonical unit → display | Permission |
|---|---|---|---|
| Weight | WeightRecord | kg → lb | existing READ_WEIGHT |
| Height | HeightRecord | cm → ft/in (chart in inches) | existing READ_HEIGHT |
| Bone mass | BoneMassRecord | kg → lb | optional READ_BONE_MASS |
| Lean body mass (not skeletal muscle) | LeanBodyMassRecord | kg → lb | optional READ_LEAN_BODY_MASS |
| Body fat percentage (not fat mass kg) | BodyFatRecord | % | optional READ_BODY_FAT |
| Point body temperature (not continuous average) | BodyTemperatureRecord | °C | optional READ_BODY_TEMPERATURE |
| Blood pressure | BloodPressureRecord | systolic/diastolic mmHg | existing READ_BLOOD_PRESSURE |
| Resting heart rate | RestingHeartRateRecord | bpm | existing READ_RESTING_HEART_RATE |
| HRV | HeartRateVariabilityRmssdRecord | ms | existing READ_HEART_RATE_VARIABILITY |
| Respiratory rate | RespiratoryRateRecord | breaths/min | existing READ_RESPIRATORY_RATE |
| BMR | BasalMetabolicRateRecord | kcal/day | existing READ_BASAL_METABOLIC_RATE |

These HC types are supported by Android, **not proof that any particular
Withings device writes them**. A granted, completed, empty query says no
Withings records in the selected date range, not a zero measurement. Permission
missing, read failure, and capacity limit are separate. Genuine zero is not
converted to absence. Existing Tabs generic HR, Sleep, activity/steps/calories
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
