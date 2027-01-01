import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:tabs_lab/src/data/body_figure_store.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/features/tools/tool_profile_read.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/uuid_v4.dart';
import 'package:tabs_lab/src/data/voice_input.dart';
import 'package:tabs_lab/src/data/workout_table.dart';
import 'package:tabs_lab/src/data/workout_zone_ai.dart';
import 'package:tabs_lab/src/data/workout_zone_cache.dart';
import 'package:tabs_lab/src/features/tools/body_workout.dart';
import 'package:tabs_lab/src/features/tools/push_up_view_screen.dart';
import 'package:tabs_lab/src/features/tools/push_up_view_strings.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';

/// Body Info & Impact Map — port of the native `BodyInfoScreen.kt` +
/// `BodyInfoViewModel.kt` + `BodyImpactEngine.kt`.
///
/// Round 48 — the round-18 port showed only the profile conditions
/// blob and skipped the screen's actual feature. Native behavior,
/// now implemented:
/// 1. Log entries (sync pull `entries[]`, the same rows native syncs
///    into its local DB) are evaluated LOCALLY by a verbatim Dart port
///    of `BodyImpactEngine.evaluateLogs` — keyword rules per body
///    zone, severity-scaled active windows, medication/peptide rules
///    gated to Medications-Tab entries. Local impacts render first.
/// 2. The candidate entries (only those with a local impact) are then
///    sent to `POST /api/ai/body-impacts` with the profile context,
///    exactly like native's Gemini pass; a non-empty AI result
///    REPLACES the local list (native rule), with the same
///    med-tab gating for PEPTIDE / SYSTEMIC items. Any AI failure
///    keeps the local impacts — never invented, never blanked.
/// 3. Each impact is an expandable card: region icon, status, details,
///    a time-remaining badge; expanding shows LOGGED ENTRY DETAILS —
///    the original log text, the logged timestamp, and the active
///    window (native `ExpandableBodyZoneCard`).
/// 4. Empty state is native's: "All Body Zones Normal" + "Log a lab
///    draw, peptide shot, or medication entry to see real-time body
///    impact tracking."
///
/// The profile conditions list from round 18 is kept BELOW the impact
/// zones as reference ("Your Conditions") — it is real synced data,
/// shown only when present.
///
/// Sync-DTO note (same as the History screen's identity checks): log
/// entries carry no `source` field over sync, so "from the
/// Medications Tab" is detected the Flutter way — `chips` containing
/// "Medication Tab", or the entry text containing "logged from
/// medications tab" (native checks both its source field and text).

/// One evaluated body impact (port of native `EvaluatedBodyImpact`).
class BodyImpact {
  final String id;
  final String regionId; // HEAD, EYES, LEFT_ARM, …
  final String regionName;
  final String status;
  final String details;
  final Color color;
  final IconData icon;
  final int timestampMs;
  final int durationMinutes;
  final String originalLogText;
  final String? relatedLogId;

  /// True when the source entry carried mild-severity words
  /// (the engine's `isMild`). The figure renders mild impacts in
  /// muted teal instead of the purple impact family (founder-
  /// approved mock, Nov 20, 2026). Rows keep their per-type colors.
  final bool mild;

  const BodyImpact({
    required this.id,
    required this.regionId,
    required this.regionName,
    required this.status,
    required this.details,
    required this.color,
    required this.icon,
    required this.timestampMs,
    required this.durationMinutes,
    this.originalLogText = '',
    this.relatedLogId,
    this.mild = false,
  });

  int get expiresAtMs => timestampMs + durationMinutes * 60 * 1000;

  /// Native `getTimeRemainingText`: "0m" when expired, else
  /// "Xh Ym" / "Ym" / "<1m".
  String timeRemainingText(int nowMs) {
    final remaining = expiresAtMs - nowMs;
    if (remaining <= 0) return '0m';
    final hours = remaining ~/ (60 * 60 * 1000);
    final minutes = (remaining ~/ (60 * 1000)) % 60;
    if (hours > 0) return '${hours}h ${minutes}m';
    if (minutes > 0) return '${minutes}m';
    return '<1m';
  }
}

bool _containsAny(String text, List<String> keywords) =>
    keywords.any((k) => text.contains(k));

/// Whether an entry counts as logged from the Medications Tab (see
/// the class doc for the sync-DTO identity rule).
bool isMedTabEntry(QuickLogEntry entry) {
  final text = '${entry.body} ${entry.manualText} ${entry.chips}'.toLowerCase();
  return entry.chips.contains('Medication Tab') ||
      text.contains('logged from medications tab');
}

String _substringAfter(String s, String delim) {
  final i = s.indexOf(delim);
  return i == -1 ? s : s.substring(i + delim.length);
}

String _substringBefore(String s, String delim) {
  final i = s.indexOf(delim);
  return i == -1 ? s : s.substring(0, i);
}

/// Verbatim port of native `BodyImpactEngine.evaluateLogs`.
/// [nowMs] is injectable for tests. Only impacts whose active window
/// has not expired are returned, newest first.
List<BodyImpact> evaluateBodyImpacts(List<QuickLogEntry> entries, int nowMs) {
  final results = <BodyImpact>[];

  for (final entry in entries) {
    final text = '${entry.body} ${entry.manualText} ${entry.chips}'
        .trim()
        .toLowerCase();
    final displayText = [
      if (entry.body.isNotEmpty) entry.body,
      if (entry.manualText.isNotEmpty) entry.manualText,
    ].join(' · ');

    final isSevere = _containsAny(text, [
      'sharp',
      'severe',
      'extreme',
      'terrible',
      'intense',
      'heavy',
    ]);
    final isMild = _containsAny(text, [
      'mild',
      'slight',
      'minor',
      'dull',
      'light',
    ]);
    final ageHours = (nowMs - entry.timestamp) ~/ (60 * 60 * 1000);

    bool active(int durationHours) =>
        nowMs < entry.timestamp + durationHours * 60 * 60 * 1000;

    // 1. Headaches & Neurological (1–6h window)
    if (_containsAny(text, [
      'headache',
      'migraine',
      'dizzy',
      'dizziness',
      'brain fog',
      'head pressure',
    ])) {
      final duration = text.contains('migraine')
          ? (isSevere ? 6 : 4)
          : isSevere
          ? 3
          : isMild
          ? 1
          : 2;
      if (active(duration)) {
        results.add(
          BodyImpact(
            id: 'head_${entry.id}',
            regionId: 'HEAD',
            regionName: 'Head & Neurological',
            status: 'Symptom Active (${ageHours}h ago)',
            details: 'Head symptoms logged. Ensure adequate hydration, rest, and electrolyte balance.',
            color: const Color(0xFFFF7043),
            icon: Icons.psychology,
            timestampMs: entry.timestamp,
            durationMinutes: duration * 60,
            originalLogText: displayText,
            relatedLogId: entry.id,
            mild: isMild,
          ),
        );
      }
    }

    // 2. Labs / Blood Draws (4–6h window)
    if (_containsAny(text, [
      'lab',
      'blood draw',
      'bloodwork',
      'cbc',
      'venipuncture',
      'phlebotomy',
      'blood test',
    ])) {
      final duration = (isSevere || text.contains('multiple')) ? 6 : 4;
      if (active(duration)) {
        final isLeftArm = text.contains('left') || text.contains('l arm');
        final isRightArm = text.contains('right') || text.contains('r arm');
        results.add(
          BodyImpact(
            id: 'lab_${entry.id}',
            regionId: isRightArm && !isLeftArm ? 'RIGHT_ARM' : 'LEFT_ARM',
            regionName: 'Arm (Vein Zone)',
            status: 'Tender / Post-Lab Draw (${ageHours}h ago)',
            details: 'Blood draw logged. Drink extra water today to help replenish fluid & blood volume.',
            color: const Color(0xFFFF5252),
            icon: Icons.water_drop,
            timestampMs: entry.timestamp,
            durationMinutes: duration * 60,
            originalLogText: displayText,
            relatedLogId: entry.id,
            mild: isMild,
          ),
        );
      }
    }

    final strictlyFromMedTab = isMedTabEntry(entry);

    // 3. Peptide Shots & SubQ Injections (24h, Medications Tab only)
    if (strictlyFromMedTab &&
        _containsAny(text, [
          'peptide',
          'shot',
          'injection',
          'subq',
          'needle',
          'pin',
          'semaglutide',
          'tirzepatide',
        ])) {
      if (active(24)) {
        results.add(
          BodyImpact(
            id: 'injection_${entry.id}',
            regionId: 'PEPTIDE',
            regionName: 'Peptide Shot',
            status: 'Peptide Shot (${ageHours}h ago)',
            details: 'Peptide shot logged. Remember to rotate to the opposite side or thigh for your next dose.',
            color: const Color(0xFFAB47BC),
            icon: Icons.vaccines,
            timestampMs: entry.timestamp,
            durationMinutes: 24 * 60,
            originalLogText: displayText,
            relatedLogId: entry.id,
            mild: isMild,
          ),
        );
      }
    }

    // 4. Ocular / Eyes (12–18h window)
    if (_containsAny(text, [
      'dry eyes',
      'blurred vision',
      'eye strain',
      'eye pressure',
      'vision',
      'eyes',
    ])) {
      final duration = isSevere ? 18 : 12;
      if (active(duration)) {
        results.add(
          BodyImpact(
            id: 'eyes_${entry.id}',
            regionId: 'EYES',
            regionName: 'Eyes & Ocular Area',
            status: 'Side Effect Watch (${ageHours}h ago)',
            details: 'Ocular symptoms logged. Keep eyes hydrated with drops and monitor for sensitivity.',
            color: const Color(0xFFFFB300),
            icon: Icons.visibility,
            timestampMs: entry.timestamp,
            durationMinutes: duration * 60,
            originalLogText: displayText,
            relatedLogId: entry.id,
            mild: isMild,
          ),
        );
      }
    }

    // 5. GI / Stomach (4–8h window)
    if (_containsAny(text, [
      'nausea',
      'stomach ache',
      'upset stomach',
      'reflux',
      'gi distress',
      'cramps',
    ])) {
      final duration = isSevere ? 8 : 4;
      if (active(duration)) {
        results.add(
          BodyImpact(
            id: 'stomach_${entry.id}',
            regionId: 'ABDOMEN',
            regionName: 'Stomach & GI Tract',
            status: 'GI Strain (${ageHours}h ago)',
            details: 'Digestive strain logged. Consider lighter meals and stay hydrated.',
            color: const Color(0xFF26A69A),
            icon: Icons.restaurant,
            timestampMs: entry.timestamp,
            durationMinutes: duration * 60,
            originalLogText: displayText,
            relatedLogId: entry.id,
            mild: isMild,
          ),
        );
      }
    }

    // 6. Back / Spine (1–4h window)
    if (_containsAny(text, [
      'back pain',
      'back ache',
      'sharp back pain',
      'lower back',
      'upper back',
      'spine',
      'lumbar',
      'back',
    ])) {
      final duration = (isSevere || text.contains('sharp'))
          ? 4
          : isMild
          ? 1
          : 3;
      if (active(duration)) {
        results.add(
          BodyImpact(
            id: 'back_${entry.id}',
            regionId: 'BACK',
            regionName: 'Back & Spine',
            status: 'Musculoskeletal / Pain (${ageHours}h ago)',
            details: 'Back pain logged. Consider gentle stretching, posture adjustments, or heat therapy.',
            color: const Color(0xFFEF5350),
            icon: Icons.fitness_center,
            timestampMs: entry.timestamp,
            durationMinutes: duration * 60,
            originalLogText: displayText,
            relatedLogId: entry.id,
            mild: isMild,
          ),
        );
      }
    }

    // 7. General Pain & Muscle Soreness catch-all (12h window)
    if (_containsAny(text, [
      'pain',
      'sore',
      'ache',
      'cramp',
      'tender',
      'stiff',
    ])) {
      final isChest = _containsAny(text, ['chest', 'rib', 'heart']);
      final isLeg = _containsAny(text, [
        'leg',
        'thigh',
        'knee',
        'calf',
        'hamstring',
      ]);
      final isArm = _containsAny(text, [
        'bicep',
        'tricep',
        'shoulder',
        'elbow',
        'wrist',
      ]);
      if (active(12)) {
        final (region, regionLabel) = isChest
            ? ('CHEST', 'Chest & Ribs')
            : isLeg
            ? ('THIGHS', 'Legs & Thighs')
            : isArm
            ? ('LEFT_ARM', 'Arm & Shoulder')
            : ('BACK', 'Musculoskeletal / Back');
        // Only add if the region isn't already covered by a
        // higher-priority match (native rule).
        if (results.every((r) => r.regionId != region)) {
          results.add(
            BodyImpact(
              id: 'symptom_${entry.id}',
              regionId: region,
              regionName: regionLabel,
              status: 'Symptom / Pain (${ageHours}h ago)',
              details: 'Pain or soreness logged. Monitor for changes and rest affected area.',
              color: const Color(0xFFFF7043),
              icon: Icons.warning,
              timestampMs: entry.timestamp,
              durationMinutes: 12 * 60,
              originalLogText: displayText,
              relatedLogId: entry.id,
              mild: isMild,
            ),
          );
        }
      }
    }

    // 8. Medication Dose (Medications Tab only, not peptide/injection)
    final isPeptideOrInjection = _containsAny(text, [
      'peptide',
      'shot',
      'injection',
      'subq',
      'needle',
      'pin',
    ]);
    if (strictlyFromMedTab && !isPeptideOrInjection) {
      final duration =
          _containsAny(text, [
            'twice daily',
            'twice a day',
            '2x daily',
            '2x a day',
            'bid',
            '12h',
          ])
          ? 12
          : _containsAny(text, [
              'three times',
              '3x daily',
              '3x a day',
              'tid',
              '8h',
            ])
          ? 8
          : _containsAny(text, [
              'four times',
              '4x daily',
              '4x a day',
              'qid',
              '6h',
            ])
          ? 6
          : _containsAny(text, ['once daily', 'once a day', 'qd', '24h'])
          ? 24
          : 12;
      if (active(duration)) {
        final medName = _substringBefore(
          _substringAfter(
            _substringAfter(displayText, 'Took Medication:'),
            'Medication:',
          ),
          '(',
        ).trim();
        final medLower = medName.toLowerCase();
        final specificDetails =
            medLower.contains('ivabradine') || medLower.contains('corlanor')
            ? 'Ivabradine (7.5mg active). Primary Goal: Lowers heart rate by inhibiting funny current (If). Key Side Effects: Phosphenes (luminous visual bursts), bradycardia (slow heart rate), dizziness, 1st-degree AV block, & fatigue.'
            : medLower.contains('semaglutide') ||
                  medLower.contains('ozempic') ||
                  medLower.contains('wegovy')
            ? 'Semaglutide GLP-1 receptor agonist. Primary Goal: Glycemic control & weight regulation. Key Side Effects: Nausea, delayed gastric emptying, acid reflux, constipation, & fatigue.'
            : medLower.contains('tirzepatide') ||
                  medLower.contains('mounjaro') ||
                  medLower.contains('zepbound')
            ? 'Tirzepatide Dual GIP/GLP-1 agonist. Primary Goal: Metabolic & weight regulation. Key Side Effects: Nausea, mild diarrhea, decreased appetite, & injection site sensitivity.'
            : medLower.contains('metformin')
            ? 'Metformin. Primary Goal: Insulin sensitivity. Key Side Effects: GI distress, cramping, B12 depletion watch, & mild nausea.'
            : medLower.contains('lisinopril') ||
                  medLower.contains('losartan') ||
                  medLower.contains('amlodipine')
            ? 'Antihypertensive medication. Primary Goal: Blood pressure management. Key Side Effects: Dizziness on standing, dry cough, mild fatigue, & electrolyte shifts.'
            : medName.isNotEmpty
            ? 'Logged: $medName. Gemini AI monitoring active response. Common Side Effects: Mild dizziness, GI changes, fatigue, & blood pressure shifts.'
            : 'Medication dose logged. Gemini AI tracking systemic side-effects, therapeutic goals, and active duration.';
        results.add(
          BodyImpact(
            id: 'med_${entry.id}',
            regionId: 'SYSTEMIC',
            regionName: medName.isNotEmpty
                ? 'Systemic ($medName)'
                : 'Systemic / Medication Active',
            status: 'Medication Active (${ageHours}h ago)',
            details: specificDetails,
            color: const Color(0xFF4ECDC4),
            icon: Icons.medication,
            timestampMs: entry.timestamp,
            durationMinutes: duration * 60,
            originalLogText: displayText,
            relatedLogId: entry.id,
            mild: isMild,
          ),
        );
      }
    }
  }

  results.sort((a, b) => b.timestampMs.compareTo(a.timestampMs));
  return results;
}

/// Region color for AI-returned impacts (native BodyInfoViewModel map).
Color bodyRegionColor(String regionId) {
  switch (regionId.toUpperCase()) {
    case 'HEAD':
      return const Color(0xFFFF7043);
    case 'EYES':
      return const Color(0xFFFFB300);
    case 'LEFT_ARM':
    case 'RIGHT_ARM':
      return const Color(0xFFFF5252);
    case 'ABDOMEN':
      return const Color(0xFF26A69A);
    case 'LEFT_SIDE':
    case 'RIGHT_SIDE':
      return const Color(0xFFAB47BC);
    case 'BACK':
      return const Color(0xFFEF5350);
    default:
      return const Color(0xFF42A5F5);
  }
}

/// Maps the AI body-impacts response (`result.impacts`) onto
/// [BodyImpact]s, native BodyInfoViewModel rules: unknown regions fall
/// back to BACK; PEPTIDE / SYSTEMIC items are dropped unless their log
/// entry came from the Medications Tab. Tolerant parsing — malformed
/// items are skipped, never thrown.
List<BodyImpact> mapAiBodyImpacts(
  dynamic responseBody,
  List<QuickLogEntry> entries,
) {
  final result = responseBody is Map ? responseBody['result'] : null;
  final items = result is Map ? result['impacts'] : null;
  if (items is! List) return const [];
  final byId = {for (final e in entries) e.id: e};
  final out = <BodyImpact>[];
  for (final raw in items) {
    if (raw is! Map) continue;
    final logIdRaw = raw['logId'];
    // GAP-18: entry ids are strings (legacy ints in decimal form,
    // new rows UUIDs) — the AI payload's logId parses the same way.
    final logId = logIdRaw == null ? null : idStringFromJson(logIdRaw);
    if (logId == null || logId.isEmpty) continue;
    final entry = byId[logId];
    final regionRaw = '${raw['region'] ?? ''}'.toUpperCase();
    const known = {
      'HEAD',
      'EYES',
      'LEFT_ARM',
      'RIGHT_ARM',
      'CHEST',
      'ABDOMEN',
      'LEFT_SIDE',
      'RIGHT_SIDE',
      'BACK',
      'THIGHS',
      'PEPTIDE',
      'SYSTEMIC',
    };
    final region = known.contains(regionRaw) ? regionRaw : 'BACK';
    final isMedOrPeptide = region == 'PEPTIDE' || region == 'SYSTEMIC';
    if (isMedOrPeptide && (entry == null || !isMedTabEntry(entry))) {
      continue;
    }
    final durationRaw = raw['durationMinutes'];
    final duration = durationRaw is num
        ? durationRaw.toInt()
        : int.tryParse('${durationRaw ?? ''}') ?? 24 * 60;
    out.add(
      BodyImpact(
        id: 'ai_${logId}_$region',
        regionId: region,
        regionName: '${raw['regionName'] ?? ''}',
        status: '${raw['status'] ?? ''}',
        details: '${raw['details'] ?? ''}',
        color: bodyRegionColor(region),
        icon: Icons.warning,
        timestampMs: entry?.timestamp ?? DateTime.now().millisecondsSinceEpoch,
        durationMinutes: duration,
        originalLogText: entry != null
            ? '${entry.body} ${entry.manualText}'.trim()
            : '',
        relatedLogId: logId,
      ),
    );
  }
  return out;
}

/// One read-only condition from the profile blob.
class BodyCondition {
  final String name;

  const BodyCondition({required this.name});

  /// Tolerant parse: null when no usable name. Never throws.
  static BodyCondition? fromJson(Map<String, dynamic> json) {
    try {
      final name = (json['name'] ?? json['condition'] ?? json['title'])
          ?.toString()
          .trim();
      if (name == null || name.isEmpty) return null;
      return BodyCondition(name: name);
    } catch (_) {
      return null;
    }
  }
}

/// Collects conditions from the decoded blob. Never throws.
List<BodyCondition> collectConditions(List<Map<String, dynamic>> decoded) {
  final out = <BodyCondition>[];
  final seen = <String>{};
  for (final map in decoded) {
    final c = BodyCondition.fromJson(map);
    if (c != null && seen.add(c.name.toLowerCase())) out.add(c);
  }
  return out;
}

class BodyInfoScreen extends StatefulWidget {
  /// Injectable for tests.
  final TabsBackend? backend;

  final OfflineSyncSnapshot? snapshot;

  /// Injectable for tests: the phrase → zones memory behind the AI
  /// fallback, and the fallback call itself.
  final WorkoutZoneCache? zoneCache;
  final Future<List<String>?> Function({
    required TabsBackend backend,
    required String text,
    required List<String> allowedZones,
  })? zoneResolver;

  /// Push-Up View shares the Tools compile flag and is injected by the
  /// Tools route so disabled builds still have no entry point.
  final bool pushUpEnabled;
  final Widget Function()? pushUpScreenBuilder;

  const BodyInfoScreen({
    super.key,
    this.backend,
    this.snapshot,
    this.zoneCache,
    this.zoneResolver,
    this.pushUpEnabled = const bool.fromEnvironment(
      'TABS_PUSH_UP_VIEW', defaultValue: true,
    ),
    this.pushUpScreenBuilder,
  });

  @override
  State<BodyInfoScreen> createState() => _BodyInfoScreenState();
}

class _BodyInfoScreenState extends State<BodyInfoScreen> {
  late final TabsBackend _backend;
  bool _loading = true;
  bool _fetching = false;
  bool _readOnly = false;
  bool _recordsUnavailable = false;
  bool _aiAnalyzing = false;
  List<BodyImpact> _impacts = const [];
  List<BodyCondition> _conditions = const [];
  String? _expandedId;
  _ActiveFilter _activeFilter = _ActiveFilter.all;

  /// Phrases the table could not read, and the zones the AI
  /// resolved them to. Loaded from storage, grown as workouts are
  /// logged, and folded into every zone evaluation.
  late final WorkoutZoneCache _zoneCache;
  Map<String, List<String>> _zoneOverrides = const {};
  bool _resolvingZones = false;

  // Workout layer + figure state (Nov 20, 2026 revamp).
  List<QuickLogEntry> _entries = const [];
  WorkoutTable? _workoutTable;
  BodyWorkoutState _workouts = BodyWorkoutState.empty;
  BodyFigureVariant _figure = BodyFigureVariant.male;
  String _figureView = 'front'; // 'front' | 'back'
  final BodyFigureStore _figureStore = BodyFigureStore();
  final TextEditingController _workoutCtrl = TextEditingController();
  final VoiceInput _voice = VoiceInput();
  bool _loggingWorkout = false;
  String? _workoutMsg;
  bool _workoutMsgIsError = false;

  /// True once the user taps the figure switch this session — a
  /// late-resolving stored override must never stomp a manual tap.
  bool _figureTouched = false;

  /// The persisted manual override once storage resolves, retained
  /// in state so _load's resolution can fold it in: storage is
  /// local and commonly resolves BEFORE the network load finishes,
  /// and a profile-only assignment in _load would clobber an
  /// already-applied override for the whole session (Vera review
  /// condition, Nov 20, 2026).
  BodyFigureVariant? _figureOverride;

  /// The profile gender string once _load has it, so an override
  /// resolving after the load still resolves against the profile.
  String? _profileGender;

  /// The connection/profile text the figure can be read off when the
  /// gender field is blank: condition names and medication names from
  /// the same sync pull (Dec 31, 2026).
  List<String> _figureConditions = const [];
  List<String> _figureMedications = const [];

  @override
  void initState() {
    super.initState();
    _backend = widget.backend ?? TabsBackend();
    _zoneCache = widget.zoneCache ?? WorkoutZoneCache();
    // Loads without blocking the first render; when it resolves,
    // previously AI-resolved workouts light their zones again,
    // with no network.
    _zoneCache.load().then((entries) {
      if (!mounted || entries.isEmpty) return;
      setState(() {
        _zoneOverrides = entries;
        final table = _workoutTable;
        if (table != null) {
          _workouts = evaluateBodyWorkouts(
            _entries,
            table,
            DateTime.now().millisecondsSinceEpoch,
            zoneOverrides: _zoneOverrides,
          );
        }
      });
    });
    _load();
    // The persisted manual override loads WITHOUT blocking the
    // first render (secure storage can be slow, and in widget
    // tests without a channel mock it never answers): when it
    // resolves it wins over the profile/default resolution —
    // unless the user already tapped the switch this session.
    _figureStore.loadOverride().then((override) {
      if (override == null || !mounted) return;
      _figureOverride = override;
      if (!_figureTouched) {
        setState(
          () => _figure = resolveBodyFigure(
            override: override,
            profileGender: _profileGender,
            conditions: _figureConditions,
            medications: _figureMedications,
          ),
        );
      }
    });
  }

  @override
  void dispose() {
    _workoutCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_fetching) return;
    setState(() {
      _fetching = true;
      _loading = true;
      _readOnly = false;
      _recordsUnavailable = false;
      _conditions = const [];
      _entries = const [];
      _impacts = const [];
      _workouts = BodyWorkoutState.empty;
    });
    final tableFuture = () async {
      try {
        return await WorkoutTable.load();
      } catch (_) {
        return null;
      }
    }();
    List<QuickLogEntry> entries = const [];
    Map<String, dynamic>? profile;
    List<BodyImpact> local = const [];
    ToolProfileRead? read;
    void apply(List<QuickLogEntry> rows, Map<String, dynamic>? fields,
        WorkoutTable? table, {required bool saved}) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final conditions = collectConditions(
        TabsBackend.decodeProfileList(fields?['conditions']),
      );
      local = evaluateBodyImpacts(rows, nowMs);
      _profileGender = fields?['gender']?.toString();
      _figureConditions = [for (final c in conditions) c.name];
      _figureMedications = [
        for (final m in TabsBackend.decodeProfileList(fields?['medications']))
          (m['name'] ?? m['medication'] ?? m['title'] ?? '').toString(),
      ];
      setState(() {
        _conditions = conditions;
        _impacts = local;
        _entries = rows;
        _readOnly = saved;
        _recordsUnavailable = false;
        if (!_figureTouched) {
          _figure = resolveBodyFigure(
            override: _figureOverride,
            profileGender: _profileGender,
            conditions: _figureConditions,
            medications: _figureMedications,
          );
        }
        _workoutTable = table;
        _workouts = table != null
            ? evaluateBodyWorkouts(
                rows,
                table,
                nowMs,
                zoneOverrides: _zoneOverrides,
              )
            : BodyWorkoutState.empty;
        _loading = false;
      });
    }

    try {
      read = await ToolProfileRead.start(_backend, snapshot: widget.snapshot);
      if (!mounted) return;
      final saved = read.cached;
      final cachedEntries = read.cachedEntries;
      if (cachedEntries != null && await read.isCurrent) {
        final table = await tableFuture;
        if (!mounted) return;
        if (!await read.isCurrent) throw StateError('Account changed');
        if (!mounted) return;
        apply(cachedEntries, saved, table, saved: true);
      }
      final pull = await read.fetchPull();
      if (!await read.isCurrent) throw StateError('Account changed');
      final rawEntries = pull?['entries'];
      final rawProfile = pull?['profile'];
      if (rawEntries is! List || rawProfile is! Map<String, dynamic> ||
          decodeConfirmedUserLists(rawProfile['conditions']) == null) {
        throw StateError('Body records unavailable');
      }
      profile = rawProfile;
      entries = OfflineSyncSnapshot.decodeMorningScoreSources(rawEntries, const []).entries;
      final table = await tableFuture;
      if (!await read.isCurrent) throw StateError('Account changed');
      if (!mounted) return;
      apply(entries, profile, table, saved: false);
    } catch (_) {
      final current = read == null ? false : await read.isCurrent;
      if (!mounted) return;
      setState(() {
        if (!current) _readOnly = false;
        if (!_readOnly) {
          _conditions = const [];
          _entries = const [];
          _impacts = const [];
          _workouts = BodyWorkoutState.empty;
          _recordsUnavailable = true;
        }
        _loading = false;
      });
      return;
    } finally {
      if (mounted) setState(() => _fetching = false);
    }

    // Native step 2: AI pass over ONLY the candidate entries (those
    // with a local impact). A non-empty AI result replaces the local
    // list; any failure keeps the local list untouched.
    final candidateIds = local
        .map((i) => i.relatedLogId)
        .whereType<String>()
        .toSet();
    if (candidateIds.isEmpty) return;
    final candidates = entries
        .where((e) => candidateIds.contains(e.id))
        .toList();
    setState(() => _aiAnalyzing = true);
    try {
      final userContext = '${profile['userContext'] ?? ''}';
      final meds = '${profile['medications'] ?? ''}';
      final response = await _backend
          .postAi('/api/ai/body-impacts', {
            'entries': candidates.map((e) => e.toSyncJson()).toList(),
            'userContext':
                'User Profile Context: $userContext\nProfile Medications: $meds',
          })
          .timeout(const Duration(seconds: 20));
      final aiImpacts = mapAiBodyImpacts(response, entries);
      if (!mounted || !await read.isCurrent) return;
      if (!mounted) return;
      if (aiImpacts.isNotEmpty) {
        setState(() => _impacts = aiImpacts);
      }
    } catch (_) {
      // Local impacts stay — honest, already on screen.
    } finally {
      if (mounted) setState(() => _aiAnalyzing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        leading: IconButton(
          icon: Icon(
            Icons.arrow_back,
            color: NotelColors.textPrimary,
            semanticLabel: 'Back',
          ),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Body Load',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        actions: [
          IconButton(
            icon: Icon(
              Icons.help_outline,
              color: NotelColors.textSecondary,
              semanticLabel: 'About Body Load',
            ),
            tooltip: 'About Body Load',
            onPressed: _showAbout,
          ),
        ],
      ),
      body: _loading
          ? const SkeletonGroup(
              child: Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 112),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SkeletonBox(height: 152, radius: 20),
                    SizedBox(height: 16),
                    SkeletonBox(height: 96, radius: 20),
                    SizedBox(height: 16),
                    SkeletonBox(height: 96, radius: 20),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 112),
              children: [
                if (_readOnly) SavedToolBanner(refreshing: _fetching, onRetry: _load),
                if (_recordsUnavailable)
                  Row(children: [
                    Expanded(child: Text('Body records unavailable. Your saved records have not been changed.',
                      style: TextStyle(color: NotelColors.textSecondary))),
                    TextButton(onPressed: _load, child: const Text('Try again')),
                  ]),
                const SizedBox(height: 4),
                _heroCard(),
                const SizedBox(height: 12),
                if (_clearsToday().isNotEmpty) ...[
                  _clearsTodayCard(),
                  const SizedBox(height: 4),
                ],
                _activeHeader(),
                const SizedBox(height: 10),
                if (_impacts.isEmpty && _workouts.recentEntries.isEmpty)
                  _emptyState()
                else ...[
                  if (_activeFilter != _ActiveFilter.worked)
                    ..._impacts.map(_impactCard),
                  if (_activeFilter != _ActiveFilter.impact)
                    ..._workouts.recentEntries.map(_workoutRow),
                ],
                const SizedBox(height: 16),
                _workoutCard(),
                if (_conditions.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _conditionsHeader(),
                  const SizedBox(height: 12),
                  ..._conditions.map(_conditionCard),
                ],
              ],
            ),
    );
  }

  // Figure palette (founder-approved mock, Nov 20, 2026): med/lab
  // impact = Tabs purple family, mild impact = muted teal, workout
  // = warm amber, unlit body = the art's grey-lavender.
  static const _impactColor = NotelColors.primary;
  static const _mildColor = Color(0xFF4FB3A9);
  static const _workoutColor = Color(0xFFFFB020);
  static const _panelColor = Color(0xFF0C1429);

  /// Hero: the figure fills the top of the screen with a label on
  /// each lit zone (option B, founder pick Dec 23, 2026). The
  /// labels replace the old legend — every glow says what it is.
  Widget _heroCard() {
    final lit = _litZoneLabels();
    final zoneCount = _litZoneCount();
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF17122E), Color(0xFF080B16)],
        ),
        borderRadius: BorderRadius.circular(26),
        border: Border.all(color: NotelColors.legacyDarkHairline),
      ),
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zoneCount == 0
                          ? 'Nothing active right now'
                          : '$zoneCount ${zoneCount == 1 ? 'zone' : 'zones'} carrying load',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _heroSubtitle(),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              _segmentedToggle(
                options: const ['Front', 'Back'],
                selected: _figureView == 'front' ? 'Front' : 'Back',
                onSelect: (v) => setState(
                  () => _figureView = v == 'Front' ? 'front' : 'back',
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          LayoutBuilder(
            builder: (context, constraints) {
              const figureHeight = 420.0;
              final figureWidth = figureHeight / 2;
              return SizedBox(
                height: figureHeight,
                width: constraints.maxWidth,
                child: Stack(
                  children: [
                    Positioned(
                      left: (constraints.maxWidth - figureWidth) / 2,
                      width: figureWidth,
                      height: figureHeight,
                      child: _figurePanel(),
                    ),
                    for (final m in _layOutMarkers(lit, figureHeight))
                      Positioned(
                        top: m.top,
                        left: m.onLeft ? 0 : null,
                        right: m.onLeft ? null : 0,
                        child: _zoneMarker(m),
                      ),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 6),
          Center(
            child: _segmentedToggle(
              options: const ['Man', 'Woman'],
              selected: _figure == BodyFigureVariant.male ? 'Man' : 'Woman',
              onSelect: (v) => _setFigure(
                v == 'Man' ? BodyFigureVariant.male : BodyFigureVariant.female,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _heroSubtitle() {
    // These four states carry meaning the figure can't: keep their
    // wording (it was the old visualizer subtitle) so saved-records
    // and empty accounts still read correctly.
    if (_recordsUnavailable) return 'Body records unavailable';
    if (_readOnly && _impacts.isEmpty) {
      return 'No active zones in saved records';
    }
    if (_impacts.isEmpty && _workouts.recentEntries.isEmpty) {
      return _conditions.isEmpty
          ? 'All body zones normal'
          : '${_conditions.length} condition'
                '${_conditions.length == 1 ? '' : 's'} tracked';
    }
    final clearing = _clearsToday().length;
    final worked = _workouts.recentEntries.length;
    final parts = <String>[
      if (clearing > 0) '$clearing clear${clearing == 1 ? 's' : ''} today',
      if (worked > 0) '$worked worked, fading over two days',
    ];
    return parts.isEmpty ? 'Tap a row below for the detail' : parts.join(' · ');
  }

  /// Every zone lit on the current view, newest first, with the
  /// label and color its marker should use.
  List<_ZoneLabel> _litZoneLabels() {
    final view = _figureView;
    final viewZones = view == 'front' ? frontBodyZones : backBodyZones;
    final out = <_ZoneLabel>[];
    final used = <String>{};
    for (final imp in _impacts) {
      final zones = imp.regionId == 'SYSTEMIC'
          ? const <String>[]
          : (impactZonesForRegion[imp.regionId] ?? const <String>[]);
      for (final z in zones) {
        if (!viewZones.contains(z) || !used.add(z)) continue;
        out.add(
          _ZoneLabel(
            zone: z,
            label: '${bodyZoneLabels[z] ?? imp.regionName} · '
                '${_shortStatus(imp.status)}',
            color: imp.mild ? _mildColor : _impactColor,
            timestampMs: imp.timestampMs,
          ),
        );
      }
    }
    for (final w in _workouts.recentEntries) {
      final label = w.parsed.label ?? 'Workout';
      for (final z in w.parsed.primaryZones) {
        if (!viewZones.contains(z) || !used.add(z)) continue;
        out.add(
          _ZoneLabel(
            zone: z,
            label: '$label · ${w.parsed.detailLabel ?? 'worked'}',
            color: _workoutColor,
            timestampMs: w.entry.timestamp,
          ),
        );
        break; // one marker per workout, not one per muscle
      }
    }
    out.sort((a, b) => b.timestampMs.compareTo(a.timestampMs));
    return out.take(5).toList();
  }

  /// Marker text has one line: drop any parenthetical the engine
  /// adds to a status, and anything past the first separator.
  static String _shortStatus(String status) {
    var out = status;
    final paren = out.indexOf('(');
    if (paren > 0) out = out.substring(0, paren);
    for (final sep in [' / ', ' — ', ' - ']) {
      final i = out.indexOf(sep);
      if (i > 0) out = out.substring(0, i);
    }
    return out.trim().toLowerCase();
  }

  int _litZoneCount() {
    final view = _figureView;
    final viewZones = view == 'front' ? frontBodyZones : backBodyZones;
    final zones = <String>{};
    for (final imp in _impacts) {
      final list = imp.regionId == 'SYSTEMIC'
          ? allBodyZones
          : (impactZonesForRegion[imp.regionId] ?? const <String>[]);
      zones.addAll(list.where(viewZones.contains));
    }
    zones.addAll(_workouts.zones.keys.where(viewZones.contains));
    return zones.length;
  }

  /// Places markers down the side nearest their zone, pushed apart
  /// so two labels never overlap.
  List<_PlacedMarker> _layOutMarkers(List<_ZoneLabel> labels, double height) {
    const markerHeight = 26.0;
    const gap = 6.0;
    final anchors = _figureView == 'front'
        ? frontZoneAnchors
        : backZoneAnchors;
    final placed = <_PlacedMarker>[];
    final sorted = [...labels]
      ..sort((a, b) {
        final ay = anchors[a.zone]?.dy ?? 0.5;
        final by = anchors[b.zone]?.dy ?? 0.5;
        return ay.compareTo(by);
      });
    final lastBottom = <bool, double>{true: 0, false: 0};
    for (final l in sorted) {
      final anchor = anchors[l.zone] ?? const Offset(0.5, 0.5);
      final onLeft = anchor.dx <= 0.5;
      var top = anchor.dy * height - markerHeight / 2;
      final floor = lastBottom[onLeft]!;
      if (top < floor) top = floor;
      if (top > height - markerHeight) top = height - markerHeight;
      lastBottom[onLeft] = top + markerHeight + gap;
      placed.add(_PlacedMarker(label: l, top: top, onLeft: onLeft));
    }
    return placed;
  }

  Widget _zoneMarker(_PlacedMarker m) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 168),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xCC0A0C16),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: NotelColors.legacyDarkHairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: m.label.color,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              m.label.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.bold,
                color: NotelColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Impacts whose active window ends within the next 24 hours,
  /// soonest first — what the "Clears today" strip plots.
  List<BodyImpact> _clearsToday() {
    final now = DateTime.now().millisecondsSinceEpoch;
    const day = 24 * 60 * 60 * 1000;
    final out = _impacts
        .where((i) => i.expiresAtMs > now && i.expiresAtMs - now <= day)
        .toList();
    out.sort((a, b) => a.expiresAtMs.compareTo(b.expiresAtMs));
    return out;
  }

  Widget _clearsTodayCard() {
    final now = DateTime.now().millisecondsSinceEpoch;
    const day = 24 * 60 * 60 * 1000;
    final items = _clearsToday();
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
      decoration: BoxDecoration(
        color: NotelColors.surface.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: NotelColors.legacyDarkHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Clears today',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  color: NotelColors.textPrimary,
                ),
              ),
              Text(
                'now ${_hour12(DateTime.fromMillisecondsSinceEpoch(now))}',
                style: TextStyle(
                  fontSize: 11.5,
                  color: NotelColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (final i in items) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    i.regionName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                ),
                Text(
                  i.timeRemainingText(now),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                    color: i.mild ? _mildColor : _impactColor,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: ((i.expiresAtMs - now) / day).clamp(0.02, 1.0),
                minHeight: 7,
                backgroundColor: NotelColors.legacyDarkHairlineFaint,
                valueColor: AlwaysStoppedAnimation<Color>(
                  i.mild ? _mildColor : _impactColor,
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final t in const ['now', '+6h', '+12h', '+18h', '+24h'])
                Text(
                  t,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                    color: NotelColors.textSecondary,
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _activeHeader() {
    final impactCount = _impacts.length;
    final workedCount = _workouts.recentEntries.length;
    return Row(
      children: [
        Expanded(
          child: Text(
            "What's active",
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
        ),
        if (_aiAnalyzing)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: const [
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(
                    color: NotelColors.primary,
                    strokeWidth: 1.5,
                  ),
                ),
                SizedBox(width: 6),
                Text(
                  'AI Analyzing...',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: NotelColors.primary,
                  ),
                ),
              ],
            ),
          ),
        if (impactCount > 0 && workedCount > 0)
          _segmentedToggle(
            options: const ['All', 'Impact', 'Worked'],
            selected: switch (_activeFilter) {
              _ActiveFilter.all => 'All',
              _ActiveFilter.impact => 'Impact',
              _ActiveFilter.worked => 'Worked',
            },
            onSelect: (v) => setState(
              () => _activeFilter = switch (v) {
                'Impact' => _ActiveFilter.impact,
                'Worked' => _ActiveFilter.worked,
                _ => _ActiveFilter.all,
              },
            ),
          )
        else
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: NotelColors.primary.withValues(alpha: 0.15),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              '${impactCount + workedCount} Active',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: NotelColors.primary,
              ),
            ),
          ),
      ],
    );
  }

  /// The two explainer paragraphs that used to sit above the figure
  /// and pushed it off the first screen.
  void _showAbout() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: NotelColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'About Body Load',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: NotelColors.textPrimary,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Track how medications, labs, peptide shots, and symptoms '
              'affect your body zones in real time.',
              style: TextStyle(
                fontSize: 14,
                height: 1.35,
                color: NotelColors.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Note: Medication & peptide dose cards are active exclusively '
              'for entries logged directly from the Medications tab.',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.35,
                fontWeight: FontWeight.w500,
                color: NotelColors.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _setFigure(BodyFigureVariant variant) {
    _figureTouched = true;
    setState(() => _figure = variant);
    _figureStore.saveOverride(variant);
  }

  /// Two-option pill toggle used for the figure variant and the
  /// front/back view. One tap, reversible.
  Widget _segmentedToggle({
    required List<String> options,
    required String selected,
    required void Function(String) onSelect,
  }) {
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: NotelColors.legacyDarkHairlineFaint,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: NotelColors.legacyDarkHairline),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final option in options)
            InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: () => onSelect(option),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: option == selected
                      ? NotelColors.primary
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  option,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: option == selected
                        ? Colors.white
                        : NotelColors.textSecondary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// The anatomical figure: neutral base + per-zone tinted masks
  /// (assets generated from the founder-approved mock art). Impact
  /// zones render purple (recent strong → aging lighter by
  /// remaining window), mild zones teal, workout zones amber; a
  /// zone with both an impact and a workout shows both layers.
  Widget _figurePanel() {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final impactAlpha = <String, double>{};
    final mildOnlyZones = <String>{};
    var showDot = false;
    for (final imp in _impacts) {
      final zones = imp.regionId == 'SYSTEMIC'
          ? allBodyZones
          : (impactZonesForRegion[imp.regionId] ?? const <String>[]);
      final totalMs = imp.durationMinutes * 60 * 1000;
      final frac = totalMs <= 0
          ? 1.0
          : ((imp.expiresAtMs - nowMs) / totalMs).clamp(0.0, 1.0).toDouble();
      var alpha = 0.30 + 0.58 * frac;
      if (imp.regionId == 'SYSTEMIC' && alpha > 0.22) alpha = 0.22;
      for (final z in zones) {
        if ((impactAlpha[z] ?? 0) < alpha) impactAlpha[z] = alpha;
        if (imp.mild) mildOnlyZones.add(z);
      }
      if (imp.regionId == 'PEPTIDE') showDot = true;
    }
    // A zone hit by both a mild and a regular impact reads as a
    // regular (purple) impact — the stronger signal wins.
    for (final imp in _impacts) {
      if (imp.mild) continue;
      final zones = imp.regionId == 'SYSTEMIC'
          ? allBodyZones
          : (impactZonesForRegion[imp.regionId] ?? const <String>[]);
      mildOnlyZones.removeAll(zones);
    }

    final variant = _figure.name;
    final view = _figureView;
    // Only zones with a mask on this view render (hamstrings live
    // on the back figure, chest on the front, and so on).
    final viewZones = view == 'front' ? frontBodyZones : backBodyZones;

    Widget tint(String zone, Color color, double alpha, {bool glow = false}) {
      final img = ColorFiltered(
        colorFilter: ColorFilter.mode(
          color.withValues(alpha: alpha.clamp(0.0, 1.0)),
          BlendMode.srcIn,
        ),
        child: Image.asset(
          'assets/body/zones/${variant}_${view}_$zone.png',
          fit: BoxFit.fill,
        ),
      );
      return Positioned.fill(
        child: glow
            ? ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: 5, sigmaY: 5),
                child: img,
              )
            : img,
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: _panelColor,
        borderRadius: BorderRadius.circular(18),
      ),
      child: AspectRatio(
          aspectRatio: 0.5,
          child: LayoutBuilder(
              builder: (context, constraints) {
                return Stack(
                  children: [
                    Positioned.fill(
                      child: Image.asset(
                        'assets/body/${variant}_${view}_base.png',
                        fit: BoxFit.fill,
                      ),
                    ),
                    for (final e in impactAlpha.entries)
                      if (e.value >= 0.55 && viewZones.contains(e.key))
                        tint(
                          e.key,
                          mildOnlyZones.contains(e.key)
                              ? _mildColor
                              : _impactColor,
                          e.value * 0.5,
                          glow: true,
                        ),
                    for (final e in _workouts.zones.entries)
                      if (e.value.alpha >= 0.55 && viewZones.contains(e.key))
                        tint(
                          e.key,
                          _workoutColor,
                          e.value.alpha *
                              0.5 *
                              (impactAlpha.containsKey(e.key) ? 0.72 : 1.0),
                          glow: true,
                        ),
                    for (final e in impactAlpha.entries)
                      if (viewZones.contains(e.key))
                        tint(
                          e.key,
                          mildOnlyZones.contains(e.key)
                              ? _mildColor
                              : _impactColor,
                          e.value,
                        ),
                    for (final e in _workouts.zones.entries)
                      if (viewZones.contains(e.key))
                        // A zone carrying both an impact and a workout
                        // keeps both signals: the workout tint softens
                        // on shared zones so neither color fully
                        // washes the other out.
                        tint(
                          e.key,
                          _workoutColor,
                          e.value.alpha *
                              (impactAlpha.containsKey(e.key) ? 0.72 : 1.0),
                        ),
                    if (showDot && view == 'front')
                      Positioned(
                        left: constraints.maxWidth * 0.6385 - 5,
                        top: constraints.maxHeight * 0.4196 - 5,
                        child: Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                            border: Border.all(color: _impactColor, width: 1.5),
                            boxShadow: [
                              BoxShadow(
                                color: _impactColor.withValues(alpha: 0.7),
                                blurRadius: 6,
                                spreadRadius: 1,
                              ),
                            ],
                          ),
                        ),
                      ),
                  ],
                );
              },
          ),
      ),
    );
  }

  /// Workout logging card: one-tap region chips + a one-line text
  /// field with mic. Parsing is fully on-device (see
  /// [WorkoutTable]); a workout is a normal log entry with the
  /// `Workout` chip. No AI anywhere in this path.
  Widget _workoutCard() {
    const chips = [
      'Legs',
      'Chest',
      'Back',
      'Arms',
      'Shoulders',
      'Core',
      'Full Body',
    ];
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NotelColors.surface.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: NotelColors.legacyDarkHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.fitness_center, size: 20, color: _workoutColor),
              SizedBox(width: 10),
              Text(
                'Log a Workout',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: NotelColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Tap a chip or type it below. Worked zones glow amber and fade over about two days.',
            style: TextStyle(
              fontSize: 13,
              height: 1.3,
              color: NotelColors.textSecondary,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final label in chips)
                InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: _loggingWorkout || _readOnly || _recordsUnavailable
                      ? null
                      : () => _logWorkout('$label workout'),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: _workoutColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: _workoutColor.withValues(alpha: 0.55),
                      ),
                    ),
                    child: Text(
                      label,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: _workoutColor,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _workoutCtrl,
                  style: TextStyle(
                    fontSize: 14,
                    color: NotelColors.textPrimary,
                  ),
                  decoration: InputDecoration(
                    hintText: 'Try "leg workout 3 sets"',
                    hintStyle: TextStyle(
                      fontSize: 14,
                      color: NotelColors.textSecondary,
                    ),
                    filled: true,
                    fillColor: NotelColors.legacyDarkHairlineFaint,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(
                        color: NotelColors.legacyDarkHairline,
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(
                        color: NotelColors.legacyDarkHairline,
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(color: _workoutColor),
                    ),
                  ),
                  onSubmitted: (_) => _submitWorkoutText(),
                ),
              ),
              // Voice input has no iOS handler — hide the mic where
              // VoiceInput.isSupported is false (Juno sweep A-S3).
              if (VoiceInput.isSupported)
                IconButton(
                  icon: const Icon(Icons.mic, color: _workoutColor),
                  tooltip: 'Speak your workout',
                  onPressed: _loggingWorkout || _readOnly || _recordsUnavailable ? null : _voiceWorkout,
                ),
              IconButton(
                icon: _loggingWorkout
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          color: _workoutColor,
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(Icons.check_circle, color: _workoutColor),
                tooltip: 'Log workout',
                onPressed: _loggingWorkout || _readOnly || _recordsUnavailable ? null : _submitWorkoutText,
              ),
            ],
          ),
          if (_workoutMsg != null) ...[
            const SizedBox(height: 8),
            Text(
              _workoutMsg!,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: _workoutMsgIsError
                    ? NotelColors.error
                    : NotelColors.success,
              ),
            ),
          ],
          if (widget.pushUpEnabled) ...[
            Divider(height: 24, color: NotelColors.legacyDarkHairline),
            InkWell(
              key: const ValueKey('body_info_push_up_view'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => Navigator.of(context).push<void>(
                SlidePageRoute<void>(
                  reducedMotion: animationsDisabled(context),
                  builder: (_) => widget.pushUpScreenBuilder?.call() ??
                      const PushUpViewScreen(),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(
                  children: [
                    Icon(Icons.fitness_center, color: _workoutColor),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Push-Up View',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: NotelColors.textPrimary,
                            )),
                          const SizedBox(height: 4),
                          Text(PushUpViewStrings.tileDescription,
                            style: TextStyle(
                              fontSize: 13,
                              color: NotelColors.textSecondary,
                            )),
                        ],
                      ),
                    ),
                    Icon(Icons.chevron_right, color: NotelColors.textSecondary),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  void _setWorkoutMsg(String msg, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _workoutMsg = msg;
      _workoutMsgIsError = error;
    });
  }

  void _submitWorkoutText() {
    final text = _workoutCtrl.text.trim();
    if (text.isEmpty || _loggingWorkout) return;
    _logWorkout(text);
  }

  Future<void> _voiceWorkout() async {
    try {
      final text = await _voice.startVoiceInput();
      if (!mounted) return;
      setState(() => _workoutCtrl.text = text);
      await _logWorkout(text);
    } on VoiceInputException catch (e) {
      _setWorkoutMsg(e.message, error: true);
    }
  }

  /// Category for a workout entry, resolved by name from the
  /// re-pulled categories: Exercise → Workout → the default
  /// category → the first category → 7 (the Coach note flow's
  /// fallback). The chain itself is the shared [workoutCategoryId]
  /// helper in body_workout.dart (extracted Nov 27, 2026 so
  /// WorkoutSyncService files synced workouts identically — no
  /// behaviour change here). GAP-18: ids are Strings end to end —
  /// [QuickLogCategory.fromJson] adopts the server `clientId` for
  /// UUID categories (its `id` is null in the pull), so the shared
  /// chain sees the UUID exactly as it sees a legacy decimal id.
  String _workoutCategoryId(dynamic rawCategories) {
    if (rawCategories is! List) return '7';
    final categories = <QuickLogCategory>[];
    for (final c in rawCategories) {
      if (c is Map) {
        try {
          categories
              .add(QuickLogCategory.fromJson(Map<String, dynamic>.from(c)));
        } catch (_) {
          // Skip a malformed row — the chain falls through.
        }
      }
    }
    return workoutCategoryId(categories);
  }

  /// Saves a workout as a normal log entry, mirroring the Coach
  /// note flow's discipline: invalidate → re-pull → abort visibly
  /// on a failed pull → id = a random v4 UUID (GAP-18; was
  /// maxId + 1) → post. On success the zone state is re-derived
  /// locally from the pulled entries + the new entry.
  Future<void> _logWorkout(String text) async {
    if (_loggingWorkout || _readOnly || _recordsUnavailable) return;
    setState(() {
      _loggingWorkout = true;
      _workoutMsg = null;
    });
    try {
      _backend.invalidateSyncPull();
      final pull = await _backend.fetchSyncPull();
      final rawEntries = pull?['entries'];
      if (pull == null || rawEntries is! List) {
        _setWorkoutMsg(
          'Could not sync — check your connection and try again.',
          error: true,
        );
        return;
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      final entry = QuickLogEntry(
        id: generateUuidV4(),
        categoryId: _workoutCategoryId(pull['categories']),
        body: text,
        chips: kWorkoutChip,
        manualText: '',
        timestamp: now,
      );
      final saved = await _backend.postLogEntries([entry]);
      if (!saved) {
        _setWorkoutMsg('Could not save that workout — try again.', error: true);
        return;
      }
      if (!mounted) return;
      final pulled = <QuickLogEntry>[
        for (final e in rawEntries)
          if (e is Map<String, dynamic>) QuickLogEntry.fromJson(e),
      ];
      final table = _workoutTable;
      setState(() {
        _entries = [...pulled, entry];
        if (table != null) {
          _workouts = evaluateBodyWorkouts(
            _entries,
            table,
            DateTime.now().millisecondsSinceEpoch,
            zoneOverrides: _zoneOverrides,
          );
        }
        _workoutCtrl.clear();
      });
      final parsed = table?.parse(text);
      if (parsed != null && parsed.matched) {
        _setWorkoutMsg('Workout logged — zones are lit.');
      } else if (_zoneOverrides.containsKey(normalizeWorkoutPhrase(text))) {
        // Asked before, remembered since: no call, no wait.
        _setWorkoutMsg('Workout logged — zones are lit.');
      } else {
        _setWorkoutMsg('Logged — reading which muscles that hit…');
        await _resolveZonesWithAi(text, table);
      }
    } catch (_) {
      _setWorkoutMsg('Could not save that workout — try again.', error: true);
    } finally {
      if (mounted) setState(() => _loggingWorkout = false);
    }
  }

  /// The AI fallback: only for a line the table could not read at
  /// all. The answer is written to the cache, so the same phrase
  /// never costs a second call, and a failure leaves the entry a
  /// plain note — what happened before this existed.
  Future<void> _resolveZonesWithAi(String text, WorkoutTable? table) async {
    if (_resolvingZones) return;
    setState(() => _resolvingZones = true);
    try {
      final resolver = widget.zoneResolver ?? fetchWorkoutZones;
      final zones = await resolver(
        backend: _backend,
        text: text,
        allowedZones: allBodyZones,
      );
      if (!mounted) return;
      if (zones == null || zones.isEmpty) {
        _setWorkoutMsg(
          'Logged as a note — no zones matched, so nothing lit up.',
        );
        return;
      }
      await _zoneCache.remember(text, zones);
      if (!mounted) return;
      setState(() {
        _zoneOverrides = _zoneCache.entries;
        if (table != null) {
          _workouts = evaluateBodyWorkouts(
            _entries,
            table,
            DateTime.now().millisecondsSinceEpoch,
            zoneOverrides: _zoneOverrides,
          );
        }
      });
      _setWorkoutMsg(
        'Workout logged — ${workoutLabelForZones(zones).toLowerCase()} lit up.',
      );
    } finally {
      if (mounted) setState(() => _resolvingZones = false);
    }
  }

  /// One recent workout in the zones list: amber, visually distinct
  /// from the purple impact cards, and shown ALONGSIDE any impact
  /// on the same zones — neither hides the other.
  Widget _workoutRow(BodyWorkoutEntry workout) {
    final at = DateTime.fromMillisecondsSinceEpoch(workout.entry.timestamp);
    final label = workout.parsed.label ?? 'Workout';
    final detail = workout.parsed.detailLabel;
    final now = DateTime.now();
    final isToday =
        at.year == now.year && at.month == now.month && at.day == now.day;
    final when = isToday
        ? 'Today, ${_hour12(at)}'
        : '${_monthName(at.month)} ${at.day}, ${_hour12(at)}';
    final ageH =
        (now.millisecondsSinceEpoch - workout.entry.timestamp) /
        (60 * 60 * 1000.0);
    final remainingH = workout.windowHours - ageH;
    final remainingText = remainingH >= 36
        ? '${(remainingH / 24).round()}d left'
        : '${remainingH.ceil()}h left';
    final zoneNames = <String>[
      for (final z in workout.parsed.primaryZones) bodyZoneLabels[z] ?? z,
    ];
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: NotelColors.surface.withValues(alpha: 0.8),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: NotelColors.legacyDarkHairlineFaint),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: _workoutColor.withValues(alpha: 0.15),
                shape: BoxShape.circle,
                border: Border.all(color: _workoutColor, width: 1.5),
              ),
              child: const Icon(
                Icons.fitness_center,
                size: 22,
                color: _workoutColor,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '$label — Workout',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                            color: NotelColors.textPrimary,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: _workoutColor.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.schedule,
                              size: 12,
                              color: _workoutColor,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              remainingText,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: _workoutColor,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [?detail, when].join(' · '),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: _workoutColor,
                    ),
                  ),
                  if (zoneNames.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      zoneNames.length <= 3
                          ? zoneNames.join(' · ')
                          : '${zoneNames.take(3).join(' · ')} +${zoneNames.length - 3} more',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.23,
                        color: NotelColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _impactCard(BodyImpact impact) {
    final expanded = _expandedId == impact.id;
    final now = DateTime.now().millisecondsSinceEpoch;
    final logged = DateTime.fromMillisecondsSinceEpoch(impact.timestampMs);
    final loggedText =
        '${_monthName(logged.month)} ${logged.day}, ${logged.year} at ${_hour12(logged)}';
    final totalMins = impact.durationMinutes;
    final hrs = totalMins ~/ 60;
    final mins = totalMins % 60;
    final durationStr = hrs > 0 && mins > 0
        ? '${hrs}h ${mins}m'
        : hrs > 0
        ? '${hrs}h'
        : '${mins}m';

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => setState(() => _expandedId = expanded ? null : impact.id),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: NotelColors.surface.withValues(alpha: expanded ? 0.95 : 0.8),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: expanded
                  ? impact.color
                  : NotelColors.legacyDarkHairlineFaint,
              width: expanded ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: impact.color.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                      border: Border.all(color: impact.color, width: 1.5),
                    ),
                    child: Icon(impact.icon, size: 22, color: impact.color),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                impact.regionName,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                  color: NotelColors.textPrimary,
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: impact.color.withValues(alpha: 0.15),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.schedule,
                                    size: 12,
                                    color: impact.color,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    impact.timeRemainingText(now),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: impact.color,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          impact.status,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: impact.color,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          impact.details,
                          style: TextStyle(
                            fontSize: 13,
                            height: 1.23,
                            color: NotelColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    color: NotelColors.textSecondary,
                  ),
                ],
              ),
              if (expanded) ...[
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: NotelColors.surfaceHigh.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'LOGGED ENTRY DETAILS',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.5,
                          color: impact.color,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        impact.originalLogText.isNotEmpty
                            ? '"${impact.originalLogText}"'
                            : 'Logged Entry #${impact.relatedLogId ?? ''}',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: NotelColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Logged: $loggedText',
                        style: TextStyle(
                          fontSize: 11,
                          color: NotelColors.textSecondary,
                        ),
                      ),
                      Text(
                        'Active Window: $durationStr',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                          color: impact.color,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _conditionsHeader() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          'Your Conditions',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: NotelColors.primary.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            '${_conditions.length} Active',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: NotelColors.primaryText,
            ),
          ),
        ),
      ],
    );
  }

  Widget _conditionCard(BodyCondition condition) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: NotelColors.surface,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: NotelColors.legacyDarkHairlineFaint),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: NotelColors.primary.withValues(alpha: 0.15),
                shape: BoxShape.circle,
                border: Border.all(color: NotelColors.primary, width: 1.5),
              ),
              child: const Icon(
                Icons.medical_services,
                size: 22,
                color: NotelColors.primary,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    condition.name,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: NotelColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  const Text(
                    'Active',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: NotelColors.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Diagnosed or suspected condition.',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.23,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyState() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        children: [
          Icon(
            _recordsUnavailable ? Icons.cloud_off_outlined : Icons.check_circle,
            size: 48,
            color: NotelColors.primary.withValues(alpha: 0.6),
          ),
          const SizedBox(height: 12),
          Text(
            _recordsUnavailable ? 'Could not load body records' :
                _readOnly ? 'No recorded impacts in saved data' : 'All Body Zones Normal',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            _recordsUnavailable ? 'Reconnect and retry to load your records.' :
              _readOnly ? 'Reconnect to update your saved records.' :
              'Log a lab draw, peptide shot, or medication entry to see real-time body impact tracking.',
            style: TextStyle(fontSize: 13, color: NotelColors.textSecondary),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  String _monthName(int m) {
    const months = [
      '',
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return (m >= 1 && m <= 12) ? months[m] : '';
  }

  /// "h:mm AM/PM" — native "MMM d, yyyy 'at' h:mm a" time part.
  String _hour12(DateTime d) {
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final mm = d.minute.toString().padLeft(2, '0');
    final ap = d.hour < 12 ? 'AM' : 'PM';
    return '$h:$mm $ap';
  }
}

/// Which rows the "What's active" list shows.
enum _ActiveFilter { all, impact, worked }

/// One lit zone's marker content, before placement.
class _ZoneLabel {
  final String zone;
  final String label;
  final Color color;
  final int timestampMs;

  const _ZoneLabel({
    required this.zone,
    required this.label,
    required this.color,
    required this.timestampMs,
  });
}

/// A marker once it has a side and a vertical position.
class _PlacedMarker {
  final _ZoneLabel label;
  final double top;
  final bool onLeft;

  const _PlacedMarker({
    required this.label,
    required this.top,
    required this.onLeft,
  });
}
