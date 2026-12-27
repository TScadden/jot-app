import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:tabs_lab/src/data/billing_service.dart';
import 'package:tabs_lab/src/data/revenuecat_service.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/offline_sync.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/features/tools/tool_profile_read.dart';
import 'package:tabs_lab/src/features/profile/profile_screen.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/skeleton.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';
import 'package:url_launcher/url_launcher.dart';

/// Medical disclaimer — always visible at the top (native ResearchScreen.kt,
/// verbatim copy).
const String researchDisclaimer =
    'For educational purposes only. This is not medical advice. '
    'Talk to your doctor before trying anything here.';

/// Round 18b — the research library is BUNDLED, not server data.
///
/// Native ground truth (`ResearchViewModel` + `ResearchEntryLoader`):
/// entries are JSON files under `app/src/main/assets/research/`, loaded
/// from the app bundle and filtered by the user's conditions
/// (`conditionTags`). Round 18 wrongly wired this screen to sync-pull
/// `documents` (the knowledge-base upload store), so it showed
/// "Nothing here yet" despite the library existing.
///
/// The 15 JSON files are copied verbatim to `flutter/assets/research/`
/// and registered in `pubspec.yaml`. Entries whose `conditionTags`
/// contain the selected condition are shown, like native.

/// Redesign (Dec 2026, option A): the bundled takeaways are written
/// lowercase-first ("adhd involves persistent inattention…"), which
/// reads as unfinished next to the sentence-cased titles. The text is
/// left untouched in the assets and cased for display only: a leading
/// word that is a known acronym is upper-cased, otherwise the first
/// letter is capitalised. Never changes any other word.
const Set<String> researchAcronyms = {
  'adhd',
  'cdc',
  'nimh',
  'nih',
  'fda',
  'pots',
  'mcas',
  'copd',
  'gerd',
  'ibs',
  'ibd',
  'pcos',
  'ptsd',
  'ocd',
  'hiv',
  'bmi',
  'cpap',
  'nsaid',
  'nsaids',
  'cbt',
  'mri',
  'ekg',
  'ecg',
  'hdl',
  'ldl',
  'als',
  'afib',
  'tsh',
  'cfs',
  'sibo',
  'uti',
  'utis',
  'tbi',
  'sids',
  'crps',
  'eds',
  'hsd',
  'pmdd',
};

String sentenceCase(String text) {
  final t = text.trimLeft();
  if (t.isEmpty) return text;
  final cased = t.replaceAllMapped(
    RegExp(r'[A-Za-z]+'),
    (m) => researchAcronyms.contains(m[0]!.toLowerCase())
        ? m[0]!.toUpperCase()
        : m[0]!,
  );
  return cased[0].toUpperCase() + cased.substring(1);
}

/// Redesign option C (Dec 2026): a kind per entry. The bundled
/// library ships three entries per condition whose ids end in
/// `_overview`, `_management` and `_research`; anything else gets no
/// label rather than a wrong one.
String? entryKindLabel(String id) {
  if (id.endsWith('_overview')) return 'OVERVIEW';
  if (id.endsWith('_management')) return 'MANAGING IT';
  if (id.endsWith('_research')) return 'NEW RESEARCH';
  return null;
}

IconData entryKindIcon(String id) {
  if (id.endsWith('_management')) return Icons.medication_outlined;
  if (id.endsWith('_research')) return Icons.science_outlined;
  return Icons.menu_book_outlined;
}

/// Rough reading time for an entry, at 200 words a minute, floored
/// at one minute. Shown on the hero button and each row.
int readMinutes(ResearchEntry entry) {
  final words =
      '${entry.summary} ${entry.takeaways.join(' ')} '
              '${entry.detail}'
          .split(RegExp(r'\s+'))
          .where((w) => w.isNotEmpty)
          .length;
  final mins = (words / 200).ceil();
  return mins < 1 ? 1 : mins;
}

/// Conditions are stored with their long form
/// ("ADHD (Attention-Deficit/Hyperactivity Disorder)"). The reading
/// list shows the short name so the pills and the progress line stay
/// on one line; the full name is still what filters entries.
String shortConditionLabel(String condition) {
  final i = condition.indexOf(' (');
  final short = i > 0 ? condition.substring(0, i) : condition;
  return short.trim().isEmpty ? condition : short.trim();
}

/// One research library entry — mirrors native `ResearchEntry`.
class ResearchEntry {
  final String id;
  final String title;
  final String summary;
  final List<String> takeaways;
  final String detail;
  final String sourceName;
  final String sourceUrl;
  final List<String> conditionTags;

  const ResearchEntry({
    required this.id,
    required this.title,
    required this.summary,
    required this.takeaways,
    required this.detail,
    required this.sourceName,
    required this.sourceUrl,
    required this.conditionTags,
  });

  /// Tolerant parse; null when the map isn't entry-shaped. Never throws.
  static ResearchEntry? fromJson(Map<String, dynamic> json) {
    try {
      final id = '${json['id'] ?? ''}'.trim();
      final title = '${json['title'] ?? ''}'.trim();
      if (id.isEmpty || title.isEmpty) return null;
      List<String> asStrings(dynamic v) {
        if (v is List) {
          return [
            for (final e in v)
              if ('$e'.trim().isNotEmpty) '$e'.trim(),
          ];
        }
        return const [];
      }

      return ResearchEntry(
        id: id,
        title: title,
        summary: '${json['summary'] ?? ''}'.trim(),
        takeaways: asStrings(json['takeaways']),
        detail: '${json['detail'] ?? ''}'.trim(),
        sourceName: '${json['sourceName'] ?? ''}'.trim(),
        sourceUrl: '${json['sourceUrl'] ?? ''}'.trim(),
        conditionTags: asStrings(json['conditionTags']),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Loads every `assets/research/*.json` entry via [bundle].
/// Malformed files are skipped; never throws.
///
/// The asset list comes from [AssetManifest.loadFromAssetBundle] —
/// the framework's manifest API. Production bundles ship only
/// `AssetManifest.bin` (there is no `AssetManifest.json` in a built
/// app), so reading the JSON manifest by name silently yielded an
/// empty library on device; widget tests never caught it because
/// their fake bundles served a synthetic JSON manifest.
Future<List<ResearchEntry>> loadResearchEntries(AssetBundle bundle) async {
  final out = <ResearchEntry>[];
  try {
    final manifest = await AssetManifest.loadFromAssetBundle(bundle);
    final files =
        manifest
            .listAssets()
            .where(
              (k) => k.startsWith('assets/research/') && k.endsWith('.json'),
            )
            .toList()
          ..sort();
    for (final path in files) {
      try {
        final raw = await bundle.loadString(path);
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final entry = ResearchEntry.fromJson(decoded);
          if (entry != null) out.add(entry);
        }
      } catch (_) {
        // Skip malformed entry files — never fail the whole library.
      }
    }
  } catch (_) {
    // Manifest unreadable → empty library.
  }
  return out;
}

/// Entries whose [ResearchEntry.conditionTags] contain [condition],
/// mirroring native's filter. Never throws.
List<ResearchEntry> entriesForCondition(
  List<ResearchEntry> entries,
  String? condition,
) {
  if (condition == null || condition.isEmpty) return const [];
  return entries.where((e) => e.conditionTags.contains(condition)).toList();
}

/// Round 18b — Research tool screen backed by the bundled library.
///
/// [bundle] is injectable so widget tests can drive the screen with a
/// fake asset bundle; production defaults to [rootBundle].
///
/// Round 48 — the no-conditions card gains native's
/// "Go to Profile → Conditions" button (native `ResearchScreen`
/// navigates to Profile). The conditions editor lives on the
/// Profile screen (profile consolidation, Dec 27, 2026: it moved
/// out of Settings → User Profile), so the button pushes the
/// Profile screen directly; on return the conditions are
/// reloaded so newly added ones apply.
class ResearchToolScreen extends StatefulWidget {
  final VoidCallback? onBack;
  final TabsBackend? backend;
  final AssetBundle? bundle;

  /// The app-owned billing service (single instance), forwarded
  /// to the Settings screen this screen pushes.
  final BillingService? billingService;

  /// The app-owned RevenueCat service (single instance, iOS),
  /// forwarded beside [billingService] to the same Settings push.
  final RevenueCatService? revenueCatService;

  final OfflineSyncSnapshot? snapshot;

  /// Injectable so tests can drive the read-progress state without
  /// touching secure storage.
  final SettingsStore? settingsStore;

  const ResearchToolScreen({
    super.key,
    this.onBack,
    this.backend,
    this.bundle,
    this.billingService,
    this.revenueCatService,
    this.snapshot,
    this.settingsStore,
  });

  @override
  State<ResearchToolScreen> createState() => _ResearchToolScreenState();
}

class _ResearchToolScreenState extends State<ResearchToolScreen> {
  TabsBackend get _backend => widget.backend ?? TabsBackend();
  AssetBundle get _bundle => widget.bundle ?? rootBundle;
  late final SettingsStore _settings = widget.settingsStore ?? SettingsStore();

  bool _loading = true;
  bool _fetching = false;
  bool _usingSavedConditions = false;
  List<ResearchEntry> _entries = const [];
  List<String> _conditions = const [];
  String? _selectedCondition;
  String? _error;
  Set<String> _readIds = const <String>{};

  @override
  void initState() {
    super.initState();
    _loadReadIds();
    _load();
  }

  Future<void> _loadReadIds() async {
    final ids = await _settings.getResearchReadEntryIds();
    if (!mounted) return;
    setState(() => _readIds = ids);
  }

  Future<void> _load() async {
    if (_fetching) return;
    setState(() {
      _fetching = true;
      _loading = true;
      _conditions = const [];
      _selectedCondition = null;
      _usingSavedConditions = false;
      _error = null;
    });
    ToolProfileRead? read;
    try {
      final entries = await loadResearchEntries(_bundle);
      read = await ToolProfileRead.start(_backend, snapshot: widget.snapshot);
      if (!mounted) return;
      void apply(dynamic value, {required bool saved}) {
        final conditions = TabsBackend.decodeProfileList(value)
            .map((c) => '${c['name'] ?? ''}'.trim())
            .where((n) => n.isNotEmpty)
            .toList();
        setState(() {
          _entries = entries;
          _conditions = conditions;
          if (_selectedCondition == null ||
              !_conditions.contains(_selectedCondition)) {
            _selectedCondition = _conditions.isNotEmpty
                ? _conditions.first
                : null;
          }
          _usingSavedConditions = saved;
          _loading = false;
        });
      }

      final cached = read.cached;
      if (ToolProfileRead.hasSavedList(cached, 'conditions') &&
          await read.isCurrent) {
        if (!mounted) return;
        apply(cached!['conditions'], saved: true);
      }
      final profile = await read.fetch();
      if (!await read.isCurrent ||
          profile == null ||
          decodeConfirmedUserLists(profile['conditions']) == null) {
        throw StateError('Conditions unavailable');
      }
      if (!mounted) return;
      apply(profile['conditions'], saved: false);
    } catch (_) {
      final current = read == null ? false : await read.isCurrent;
      if (!mounted) return;
      setState(() {
        if (!current) {
          _conditions = const [];
          _selectedCondition = null;
          _usingSavedConditions = false;
        }
        if (!_usingSavedConditions) {
          _error = 'Could not load your saved conditions. Check your connection and try again.';
        }
        _loading = false;
      });
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
  }

  List<ResearchEntry> get _visible =>
      entriesForCondition(_entries, _selectedCondition);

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
          onPressed: widget.onBack ?? () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Research',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
      ),
      body: _body(),
    );
  }

  /// Redesign (Dec 2026, option A): the disclaimer keeps its full
  /// wording but drops the heavy orange block for a quiet purple
  /// note, so it no longer owns the top of every visit.
  Widget _disclaimerBanner() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: NotelColors.primary.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NotelColors.primary.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline,
            size: 16,
            color: NotelColors.palette.primaryText,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              researchDisclaimer,
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                color: NotelColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) {
      return const SkeletonGroup(
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 112),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SkeletonBox(height: 40, radius: 20),
              SizedBox(height: 16),
              SkeletonBox(height: 190, radius: 18),
              SizedBox(height: 16),
              SkeletonBox(height: 84, radius: 16),
            ],
          ),
        ),
      );
    }
    if (_error != null) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 112),
        children: [
          _errorBanner(_error!),
          TextButton(onPressed: _load, child: const Text('Try again')),
          const SizedBox(height: 8),
          _disclaimerBanner(),
        ],
      );
    }
    final visible = _visible;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 112),
      children: [
        if (_usingSavedConditions)
          SavedToolBanner(refreshing: _fetching, onRetry: _load),
        if (_conditions.isEmpty)
          _noConditionsCard()
        else ...[
          if (visible.isNotEmpty) _progressHeader(visible),
          _conditionSelector(),
          const SizedBox(height: 16),
          if (visible.isEmpty)
            _nothingHereCard()
          else ...[
            _heroCard(_featured(visible)),
            ...visible
                .where((e) => e.id != _featured(visible).id)
                .map(_entryRow),
          ],
        ],
        const SizedBox(height: 4),
        _disclaimerBanner(),
      ],
    );
  }

  /// The entry the hero card offers: the first one not read yet,
  /// falling back to the first entry once everything is read.
  ResearchEntry _featured(List<ResearchEntry> visible) => visible.firstWhere(
    (e) => !_readIds.contains(e.id),
    orElse: () => visible.first,
  );

  /// "Read 2 of 3 for ADHD" with a progress bar — redesign option C
  /// (Tyson picked it Dec 23, 2026).
  Widget _progressHeader(List<ResearchEntry> visible) {
    final read = visible.where((e) => _readIds.contains(e.id)).length;
    final fraction = visible.isEmpty ? 0.0 : read / visible.length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Read $read of ${visible.length} for '
            '${shortConditionLabel(_selectedCondition ?? '')}',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
              color: NotelColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: fraction,
              minHeight: 4,
              backgroundColor: NotelColors.divider,
              valueColor: AlwaysStoppedAnimation<Color>(NotelColors.primary),
            ),
          ),
        ],
      ),
    );
  }

  /// Opens an entry on its own page and marks it read. The page is
  /// pushed first and the read flag written after, so a slow (or in
  /// tests, absent) secure-storage write never delays the tap.
  Future<void> _openEntry(ResearchEntry entry) async {
    if (!_readIds.contains(entry.id)) {
      final ids = {..._readIds, entry.id};
      setState(() => _readIds = ids);
      unawaited(_settings.setResearchReadEntryIds(ids));
    }
    await Navigator.of(context).push(
      SlidePageRoute<void>(
        reducedMotion: animationsDisabled(context),
        builder: (_) => ResearchEntryScreen(entry: entry),
      ),
    );
  }

  Widget _heroCard(ResearchEntry entry) {
    final kind = entryKindLabel(entry.id);
    final blurb = entry.summary.isNotEmpty
        ? entry.summary
        : (entry.takeaways.isNotEmpty
              ? sentenceCase(entry.takeaways.first)
              : '');
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => _openEntry(entry),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: NotelColors.primary.withValues(alpha: 0.3),
            ),
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                NotelColors.primary.withValues(alpha: 0.18),
                NotelColors.surface,
              ],
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _readIds.contains(entry.id)
                    ? (kind ?? 'RESEARCH')
                    : 'START HERE${kind == null ? '' : ' · $kind'}',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                  color: NotelColors.palette.primaryText,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                entry.title,
                style: TextStyle(
                  fontSize: 19,
                  height: 1.25,
                  fontWeight: FontWeight.w900,
                  color: NotelColors.textPrimary,
                ),
              ),
              if (blurb.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  blurb,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: NotelColors.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: NotelColors.primary,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  'Read · ${readMinutes(entry)} min',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _entryRow(ResearchEntry entry) {
    final kind = entryKindLabel(entry.id);
    final isRead = _readIds.contains(entry.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => _openEntry(entry),
        child: Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: NotelColors.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: NotelColors.divider),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: NotelColors.primary.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(
                  entryKindIcon(entry.id),
                  size: 19,
                  color: NotelColors.palette.primaryText,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (kind != null) ...[
                      Text(
                        kind,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.8,
                          color: NotelColors.palette.primaryText,
                        ),
                      ),
                      const SizedBox(height: 4),
                    ],
                    Text(
                      entry.title,
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.3,
                        fontWeight: FontWeight.bold,
                        color: NotelColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            [
                              if (entry.sourceName.isNotEmpty) entry.sourceName,
                              '${readMinutes(entry)} min',
                            ].join(' · '),
                            style: TextStyle(
                              fontSize: 12,
                              color: NotelColors.textSecondary,
                            ),
                          ),
                        ),
                        if (isRead) ...[
                          const SizedBox(width: 6),
                          Icon(
                            Icons.check_circle,
                            size: 13,
                            semanticLabel: 'Read',
                            color: NotelColors.palette.primaryText,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Native's `onNavigateToProfile`: opens the profile surface
  /// that owns the conditions editor — the Profile screen, since
  /// the consolidation moved the editor there. On return,
  /// conditions reload so additions apply immediately.
  Future<void> _goToConditions() async {
    await Navigator.of(context).push(
      SlidePageRoute<void>(
        reducedMotion: animationsDisabled(context),
        builder: (_) => ProfileScreen(
          backend: _backend,
          settingsStore: widget.settingsStore,
        ),
      ),
    );
    if (!mounted) return;
    _backend.invalidateSyncPull();
    await _load();
  }

  Widget _noConditionsCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.divider),
      ),
      child: Column(
        children: [
          const Icon(Icons.person_add, size: 40, color: NotelColors.primary),
          const SizedBox(height: 12),
          Text(
            'No conditions saved yet',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Research is personalized to your conditions. Add them in Profile → Conditions to see relevant entries.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 1.4,
              color: NotelColors.textSecondary,
            ),
          ),
          const SizedBox(height: 16),
          ElevatedButton(
            onPressed: _usingSavedConditions ? null : _goToConditions,
            style: ElevatedButton.styleFrom(
              backgroundColor: NotelColors.primary,
              foregroundColor: Colors.white,
            ),
            child: const Text(
              'Go to Profile → Conditions',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _nothingHereCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: NotelColors.divider),
      ),
      child: Column(
        children: [
          Icon(Icons.science, size: 40, color: NotelColors.textSecondary),
          SizedBox(height: 12),
          Text(
            'Nothing here yet',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.bold,
              color: NotelColors.textPrimary,
            ),
          ),
          SizedBox(height: 6),
          Text(
            'The founder adds new research as he finds it.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              height: 1.4,
              color: NotelColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// Redesign (Dec 2026, option A): conditions became a scrolling row
  /// of pills. A dropdown hid every other condition behind a tap; the
  /// pills show them and switch in one tap.
  Widget _conditionSelector() {
    return SizedBox(
      height: 40,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: _conditions.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, i) {
          final c = _conditions[i];
          final selected = c == _selectedCondition;
          return InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => setState(() => _selectedCondition = c),
            child: Container(
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              decoration: BoxDecoration(
                color: selected
                    ? NotelColors.primary.withValues(alpha: 0.16)
                    : NotelColors.surface,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: selected
                      ? NotelColors.primary.withValues(alpha: 0.6)
                      : NotelColors.divider,
                ),
              ),
              child: Text(
                shortConditionLabel(c),
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? NotelColors.palette.primaryText
                      : NotelColors.textSecondary,
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _errorBanner(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: NotelColors.error.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: NotelColors.error.withValues(alpha: 0.4)),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 13, color: NotelColors.textPrimary),
      ),
    );
  }
}

/// Redesign option C (Tyson picked it Dec 23, 2026): an entry opens
/// on its own page instead of expanding inside the list — title,
/// takeaways, the full detail text, and the source as a button.
class ResearchEntryScreen extends StatelessWidget {
  final ResearchEntry entry;

  const ResearchEntryScreen({super.key, required this.entry});

  Future<void> _openSource() async {
    final uri = Uri.tryParse(entry.sourceUrl);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Silent on failure — the link is informational.
    }
  }

  @override
  Widget build(BuildContext context) {
    final kind = entryKindLabel(entry.id);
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
          'Research',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 112),
        children: [
          Text(
            [?kind, '${readMinutes(entry)} MIN'].join(' · '),
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.8,
              color: NotelColors.palette.primaryText,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            entry.title,
            style: TextStyle(
              fontSize: 23,
              height: 1.25,
              fontWeight: FontWeight.w900,
              color: NotelColors.textPrimary,
            ),
          ),
          if (entry.takeaways.isNotEmpty) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: NotelColors.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: NotelColors.divider),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final t in entry.takeaways)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '•  ',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.bold,
                              color: NotelColors.palette.primaryText,
                            ),
                          ),
                          Expanded(
                            child: Text(
                              sentenceCase(t),
                              style: TextStyle(
                                fontSize: 13.5,
                                height: 1.45,
                                color: NotelColors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (entry.detail.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              entry.detail,
              style: TextStyle(
                fontSize: 14,
                height: 1.6,
                color: NotelColors.textPrimary,
              ),
            ),
          ],
          if (entry.sourceUrl.isNotEmpty) ...[
            const SizedBox(height: 20),
            InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: _openSource,
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: NotelColors.divider),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.open_in_new,
                      size: 16,
                      color: NotelColors.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        entry.sourceName.isEmpty ? 'Source' : entry.sourceName,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: NotelColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: NotelColors.primary.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: NotelColors.primary.withValues(alpha: 0.22),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline,
                  size: 16,
                  color: NotelColors.palette.primaryText,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    researchDisclaimer,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
