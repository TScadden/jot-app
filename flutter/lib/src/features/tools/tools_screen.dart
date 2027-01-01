import 'dart:async';
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/billing_service.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/health_records_repository.dart';
import 'package:tabs_lab/src/data/appointments_api.dart';
import 'package:tabs_lab/src/data/appointments_repository.dart';
import 'package:tabs_lab/src/data/clinical_events_api.dart';
import 'package:tabs_lab/src/data/migraine_controller.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/guided_migraine_flow.dart';
import 'package:tabs_lab/src/features/quicklog/history_screen.dart';
import 'package:tabs_lab/src/data/revenuecat_service.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/features/tools/blood_pressure_tool_screen.dart';
import 'package:tabs_lab/src/features/tools/body_info_screen.dart';
import 'package:tabs_lab/src/features/tools/food_screen.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';
import 'package:tabs_lab/src/features/tools/health_records_screen.dart';
import 'package:tabs_lab/src/features/tools/key_metrics_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_strings.dart';
import 'package:tabs_lab/src/features/tools/lists_screen.dart';
import 'package:tabs_lab/src/features/tools/notes_screen.dart';
import 'package:tabs_lab/src/features/tools/project_focus_screen.dart';
import 'package:tabs_lab/src/features/tools/push_up_view_screen.dart';
import 'package:tabs_lab/src/features/tools/push_up_view_strings.dart';
import 'package:tabs_lab/src/features/tools/reminders_screen.dart';
import 'package:tabs_lab/src/features/tools/research_screen.dart';
import 'package:tabs_lab/src/features/tools/runs_tool_screen.dart';
import 'package:tabs_lab/src/features/tools/tips_tricks_screen.dart';
import 'package:tabs_lab/src/features/tools/tool_placeholder_screen.dart';
import 'package:tabs_lab/src/features/tools/tools_live.dart';
import 'package:tabs_lab/src/features/tools/tools_tile_layout.dart';
import 'package:tabs_lab/src/features/tools/trends_screen.dart';
import 'package:tabs_lab/src/features/tools/water_screen.dart';
import 'package:tabs_lab/src/features/shell/tablet_content_shell.dart';
import 'package:tabs_lab/src/data/lean_test_strings.dart';
import 'package:tabs_lab/src/features/tools/lean_test_screen.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_entry_screen.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_service.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_glass.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

/// Tools bento redesign (founder pick "C", Dec 18, 2026): the
/// first [kFeaturedToolSlots] tools in the saved order fill the
/// bento's featured cards (one tall, four regular) with a live
/// glance ([ToolLive]); the rest sit in the "More tools" grid, each
/// small box carrying the tool's name. Long-press a tool and drop it
/// on another to SWAP them ([swapTiles]), so a tool dragged out of a
/// featured card into More tools trades places with the tool it
/// lands on, and each adapts to its new space. A wide "Wrapped"
/// card sits between the two featured rows. A search field filters tools.
///
/// History — Round 17 — the Tools screen (native `InfoScreen.kt`):
///
/// Faithful port of the native tool grid:
/// - AppBar: "Tools" title + reorder action (SwapVert icon normally,
///   purple "Done" pill in edit mode).
/// - Info banner: "Explore your health resources. Long-press to reorder."
///   (edit mode: "Drag tiles to reorder. Tap 'Done' to save.").
/// - 2-column grid of square cards: 42dp purple icon badge, 15sp bold
///   title, 11sp secondary description. 20dp card radius, 1dp
///   primary@15% border.
/// - Long-press drag reorders the tiles (also entering edit mode, like
///   native). The order persists via [ToolOrderStore] — native persists
///   it in `NotelPreferences.infoTileOrder`.
/// - Tapping a tile pushes a blank placeholder screen with the tool's
///   title (round-9 pattern). No tool functionality in this round.
///
/// The screen plays a slide-in-from-right entrance each time the Tools
/// tab is selected (the shell remounts it per selection), matching the
/// founder's requested transition. Honored: reduced motion renders the
/// final state instantly.
class ToolTile {
  final String id;
  final String title;
  final IconData icon;
  final String description;

  const ToolTile(this.id, this.title, this.icon, this.description);

  /// Identifies tools with core Premium AI actions. The outline is shown
  /// only to a confirmed free account; it is not an authorization gate.
  bool get hasPremiumActions => const {
    'project_focus', 'tips_and_tricks', 'food',
  }.contains(id);
}

/// The native `DEFAULT_INFO_TILES` order, verbatim — minus
/// Community, which moved to the Home drawer (added scope #7,
/// founder direction Nov 20, 2026), minus Sleep, which moved
/// to the heart nav slot (Heart/Sleep toggle, founder direction
/// Nov 23, 2026), and minus Medications, which moved to the Home
/// drawer (founder direction Nov 23, 2026). A stale saved order
/// can still carry the 'community', 'sleep' or 'medications' id;
/// [applyTileOrder] drops unknown ids, so it can never resurrect
/// any of those tiles here.
// Bento order (Dec 18, 2026): the first five fill the featured
// cards, so the tools with a live glance lead — Habits (tall),
// Water, Blood Pressure, Runs, Reminders — then the rest in the
// native order. Users' saved orders still win ([applyTileOrder]).
const List<ToolTile> defaultToolTiles = [
  ToolTile('habits', 'Habits', Icons.check_circle, 'Daily routine tracking'),
  // Water / Liquid Intake (Dec 5, 2026) — all users, no gate; copy
  // lives in water_strings.dart for the Juno pass (inventory 1–2).
  ToolTile('water', WaterStrings.tileTitle, Icons.water_drop,
      WaterStrings.tileDescription),
  ToolTile(
    'blood_pressure',
    'Blood Pressure',
    Icons.favorite,
    'Systolic & Diastolic',
  ),
  // Runs tool (Nov 29, 2026) — Juno §E tile copy, verbatim.
  ToolTile('runs', 'Runs', Icons.directions_run, 'Imported runs & heart rate'),
  ToolTile('reminders', 'Reminders', Icons.notifications, 'Scheduled alerts'),
  ToolTile('lists', 'Lists', Icons.list, 'Checklists & Tasks'),
  ToolTile('notes', 'Notes', Icons.edit, 'Quick notes & thoughts'),
  ToolTile(
    'project_focus',
    'Project Focus',
    Icons.science,
    'Track experiments',
  ),
  ToolTile(
    'body_info',
    'Body Info',
    Icons.accessibility_new,
    'Impact & Side Effects',
  ),
  ToolTile(
    'tips_and_tricks',
    'Tips and Tricks',
    Icons.lightbulb,
    'Master your data',
  ),
  ToolTile('key_metrics', 'Key Metrics', Icons.bar_chart, 'Your Body Data'),
  ToolTile('trends', 'Trends', Icons.trending_up, 'Patterns over time'),
  ToolTile('food', 'Food', Icons.restaurant, 'Sensitivity Checker'),
  ToolTile('research', 'Research', Icons.menu_book, 'Health research library'),
  // Guided stand test (Dec 27, 2026). Restored to the grid by the
  // founder's own decision, reversing the 2026-11-09 pull of this
  // entry point. Copy is the ruled S1 pair from
  // lean_test_strings.dart; the safety screen still gates every run.
  ToolTile('lean_test', leanS1Label, Icons.accessibility, leanS1Subtitle),
];

/// Push-Up View (moved into Body Info, Dec 31 2026): the camera rep
/// counter ships on by default. The compile-time flag stays so a
/// build can turn it off (`--dart-define=TABS_PUSH_UP_VIEW=false`)
/// without touching code; widget tests use [ToolsScreen.pushUpEnabledOverride].
const bool pushUpViewEnabled =
    bool.fromEnvironment('TABS_PUSH_UP_VIEW', defaultValue: true);
const ToolTile pushUpToolTile = ToolTile(
  'push_up_view', 'Push-Up View', Icons.fitness_center,
  PushUpViewStrings.tileDescription,
);

// Hidden until an authenticated, owner-bound adapter is explicitly wired.
const ToolTile healthRecordsToolTile = ToolTile(
  'health_records',
  'Health Records',
  Icons.medical_services_outlined,
  'Completed visits, scans and procedures',
);

/// Labs (DRAFT, Dec 2026) — the Labs tile (ACCEPTANCE C1: same tile
/// pattern, title "Labs", description "Lab results & trends", NO "NEW"
/// tag). Deliberately NOT in [defaultToolTiles]: it is shown only when
/// [LabsGate] passes (founder `dev_access` only, ACCEPTANCE A1),
/// and is placed beside Blood Pressure unless the saved order already
/// positions it.
const ToolTile labsToolTile = ToolTile(
  'labs',
  LabsCopy.tileTitle,
  Icons.science,
  LabsCopy.tileDescription,
);

/// [ordered] with the Labs tile placed: kept where [savedIds] put it,
/// otherwise inserted right after Blood Pressure (end if absent).
List<ToolTile> placeLabsTile(List<ToolTile> ordered, List<String> savedIds) {
  if (savedIds.contains(labsToolTile.id) &&
      ordered.any((t) => t.id == labsToolTile.id)) {
    return ordered;
  }
  final without = ordered.where((t) => t.id != labsToolTile.id).toList();
  final bp = without.indexWhere((t) => t.id == 'blood_pressure');
  without.insert(bp < 0 ? without.length : bp + 1, labsToolTile);
  return without;
}

/// Pure reorder helper: moves [draggedId] to [targetId]'s position.
/// Returns the original list (same instance) when the move is a no-op.
List<ToolTile> moveTile(
  List<ToolTile> tiles,
  String draggedId,
  String targetId,
) {
  final from = tiles.indexWhere((t) => t.id == draggedId);
  final to = tiles.indexWhere((t) => t.id == targetId);
  if (from < 0 || to < 0 || from == to) return tiles;
  final next = List<ToolTile>.of(tiles);
  final item = next.removeAt(from);
  next.insert(to, item);
  return next;
}

/// Pure swap helper: [aId] and [bId] trade places. Returns the
/// original list (same instance) when the swap is a no-op.
List<ToolTile> swapTiles(List<ToolTile> tiles, String aId, String bId) {
  final a = tiles.indexWhere((t) => t.id == aId);
  final b = tiles.indexWhere((t) => t.id == bId);
  if (a < 0 || b < 0 || a == b) return tiles;
  final next = List<ToolTile>.of(tiles);
  next[a] = tiles[b];
  next[b] = tiles[a];
  return next;
}

/// How many tools the bento features (one tall + four regular).
const int kFeaturedToolSlots = 5;

/// Pure order application (mirrors native's `LaunchedEffect(savedOrderJson)`):
/// saved ids first (unknown ids dropped), then any missing tiles appended
/// in default order.
List<ToolTile> applyTileOrder(List<ToolTile> defaults, List<String> savedIds) {
  final byId = <String, ToolTile>{for (final t in defaults) t.id: t};
  final ordered = <ToolTile>[];
  for (final id in savedIds) {
    final t = byId.remove(id);
    if (t != null) ordered.add(t);
  }
  ordered.addAll(defaults.where((t) => byId.containsKey(t.id)));
  return ordered;
}

/// Persists the tile order (JSON list of ids). Injectable read/write so
/// tests never touch platform channels.
class ToolOrderStore {
  static const String storageKey = 'tools_tile_order_v1';
  static const String sizesStorageKey = 'tools_tile_sizes_v1';

  Future<String?> Function(String key) _read = (key) =>
      const FlutterSecureStorage().read(key: key);
  Future<void> Function(String key, String value) _write = (key, value) =>
      const FlutterSecureStorage().write(key: key, value: value);

  /// Test seam.
  void debugSetIO({
    Future<String?> Function(String key)? read,
    Future<void> Function(String key, String value)? write,
  }) {
    if (read != null) _read = read;
    if (write != null) _write = write;
  }

  Future<List<String>?> loadOrder() async {
    try {
      final raw = await _read(storageKey);
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return decoded.whereType<String>().toList();
    } catch (_) {
      return null;
    }
  }

  Future<void> saveOrder(List<String> ids) async {
    try {
      await _write(storageKey, jsonEncode(ids));
    } catch (_) {
      // Order persistence is a nicety; never break the UI over it.
    }
  }

  Future<Map<String, ToolTileSpan>> loadSizes() async {
    try {
      final raw = await _read(sizesStorageKey);
      if (raw == null || raw.length > 8192) return const {};
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded.length > 64) return const {};
      final sizes = <String, ToolTileSpan>{};
      for (final entry in decoded.entries) {
        final id = entry.key;
        final size = ToolTileSpan.fromJson(entry.value);
        if (id is String && RegExp(r'^[a-z_]{1,64}$').hasMatch(id) &&
            size != null) {
          sizes[id] = size;
        }
      }
      return sizes;
    } catch (_) {
      return const {};
    }
  }

  Future<void> saveSizes(Map<String, ToolTileSpan> sizes) async {
    try {
      await _write(sizesStorageKey, jsonEncode({
        for (final entry in sizes.entries) entry.key: entry.value.toJson(),
      }));
    } catch (_) {
      // A failed visual preference write must not block navigating tools.
    }
  }
}

// Session #1 safety decision (2026-11-09): the guided lean test's
// Tools tile entry point is PULLED. The guided flow is an
// unsupervised orthostatic provocation test and must not be
// startable from the app. The guided screens and the session
// store stay in the tree, dormant and unreachable; users'
// recorded lean-test entries stay viewable in History (they are
// ordinary log entries filed under Symptoms). See
// team/memory/decisions/2026-11-09-lean-test-guided-flow-pulled.md.

const _migraineAttackTile = ToolTile(
  'migraine_attack', 'Migraine Attack', Icons.bolt_outlined,
  'Track an attack and its duration',
);

/// In-memory browse state for one signed-in shell. The Tools route can
/// unmount without losing its place, while dialogs, loaders and focus do
/// not survive a tab switch. Never persist the search text to disk.
class ToolsBrowseState {
  String _query = '';
  double _offset = 0;
}

/// A positive Premium/admin flag wins; missing or malformed membership
/// never labels an account as free.
bool isConfirmedFreeToolsMembership(Map<String, dynamic>? pull) =>
    pull?['isUnlimited'] == false &&
    (pull?['isAdmin'] == null || pull?['isAdmin'] == false);

class ToolsScreen extends StatefulWidget {
  final ToolsBrowseState? browseState;
  final MigraineController? migraineController;
  /// Injectable for tests.
  final ToolOrderStore? orderStore;

  /// The app-owned billing service (single instance), forwarded
  /// to Research → its pushed Settings screen.
  final BillingService? billingService;

  /// The app-owned RevenueCat service (single instance, iOS),
  /// forwarded beside [billingService] to Research → its pushed
  /// Settings screen.
  final RevenueCatService? revenueCatService;

  /// Injectable batch loader for existing fixtures.
  final ToolsLiveLoader? liveLoader;

  /// Injectable readers for exercising the production progressive path.
  final Map<String, ToolsLiveRead>? liveReads;

  final WrappedService? wrappedService;

  /// Optional, session-bound adapter; null keeps the unfinished route hidden.
  final HealthRecordsRepository? healthRecordsRepository;

  /// Optional, session-bound Appointments store; null lets the screen
  /// probe for one (and hides the section when there is none).
  final AppointmentsRepository? appointmentsRepository;

  /// Production shell supplies its authenticated owner; no network probe
  /// for ordinary fixture ToolsScreens and signed-out shells.
  final String? clinicalRecordsOwner;

  /// Injectable membership response for widget tests only.
  final Future<Map<String, dynamic>?> Function()? membershipReader;

  /// Keep-alive tabs (Dec 22, 2026) - fires when the shell shows
  /// this already-mounted screen again, so the open-time loads
  /// re-run behind the painted (cached) UI. Null outside the shell.
  final Listenable? reentry;
  final bool? pushUpEnabledOverride;
  final Widget Function()? pushUpScreenBuilder;

  const ToolsScreen({
    super.key,
    this.orderStore,
    this.browseState,
    this.migraineController,
    this.billingService,
    this.revenueCatService,
    this.liveLoader,
    this.liveReads,
    this.wrappedService,
    this.healthRecordsRepository,
    this.appointmentsRepository,
    this.clinicalRecordsOwner,
    this.membershipReader,
    this.reentry,
    this.pushUpEnabledOverride,
    this.pushUpScreenBuilder,
  });

  @override
  State<ToolsScreen> createState() => _ToolsScreenState();
}

class _ToolsScreenState extends State<ToolsScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final ToolOrderStore _store;
  late List<ToolTile> _tiles;
  bool get _pushUpEnabled => widget.pushUpEnabledOverride ?? pushUpViewEnabled;
  // Push-Up View now lives with workouts in Body Info. Keep its
  // search shortcut, but never promote a stale saved id into the grid.
  List<ToolTile> get _availableTiles => [...defaultToolTiles];

  ClinicalEventsApi? _ownedClinicalRecords;

  /// Upcoming Appointments store for the same verified owner. Null
  /// (undeployed route, or no owner) hides the Appointments section.
  AppointmentsApi? _ownedAppointments;
  int _appointmentsProbe = 0;
  int _clinicalProbe = 0;
  HealthRecordsRepository? get _clinicalRecords =>
      widget.healthRecordsRepository ?? _ownedClinicalRecords;

  Future<void> _probeClinicalRecords() async {
    if (widget.healthRecordsRepository != null || _ownedClinicalRecords?.active == true) return;
    final owner = widget.clinicalRecordsOwner;
    if (owner == null || owner.trim().isEmpty) return;
    final request = ++_clinicalProbe;
    final result = await ClinicalEventsApi.connect(expectedOwner: owner);
    if (!mounted || _clinicalProbe != request ||
        widget.clinicalRecordsOwner != owner || widget.healthRecordsRepository != null) {
      result?.dispose();
      return;
    }
    if (result == null) return;
    _ownedClinicalRecords = result;
    result.addListener(_clinicalOwnerChanged);
    setState(() => _tiles = _ordered(_tiles.map((tile) => tile.id).toList()));
    unawaited(_probeAppointments(owner));
  }

  /// Probes the Appointments route for the SAME owner the clinical
  /// probe just verified. A failure leaves the section hidden; it
  /// never blocks Health Records.
  Future<void> _probeAppointments(String owner) async {
    if (_ownedAppointments?.active == true) return;
    final request = ++_appointmentsProbe;
    final result = await AppointmentsApi.connect(expectedOwner: owner);
    if (!mounted ||
        _appointmentsProbe != request ||
        widget.clinicalRecordsOwner != owner ||
        _ownedClinicalRecords?.active != true) {
      result?.dispose();
      return;
    }
    if (result == null) return;
    setState(() => _ownedAppointments = result);
  }

  void _clinicalOwnerChanged() {
    if (_ownedClinicalRecords?.active != false) return;
    final old = _ownedClinicalRecords!;
    old.removeListener(_clinicalOwnerChanged);
    _ownedClinicalRecords = null;
    if (mounted) setState(() => _tiles = _ordered(_tiles.map((tile) => tile.id).toList()));
    scheduleMicrotask(old.dispose);
  }

  void _disposeClinicalRecords() {
    _clinicalProbe++;
    _appointmentsProbe++;
    final appointments = _ownedAppointments;
    _ownedAppointments = null;
    appointments?.dispose();
    final old = _ownedClinicalRecords;
    _ownedClinicalRecords = null;
    old?.removeListener(_clinicalOwnerChanged);
    old?.dispose();
  }

  bool _editMode = false;
  bool _sizesReady = false;
  Map<String, ToolTileSpan> _tileSpans = {};
  _ToolResizePreview? _resizePreview;
  Future<void> _sizeWrite = Future<void>.value();
  bool _showPremiumOutlines = false;
  int _membershipRequest = 0;

  /// Labs (DRAFT): founder display gate, resolved async ([LabsGate]).
  bool _labsEnabled = false;
  List<String> _savedOrder = const [];

  late final AnimationController _enter;
  bool _enterScheduled = false;

  /// Live glances for the featured cards, keyed by tool id.
  Map<String, ToolLive> _live = const {};
  int _labsLiveGeneration = 0;
  late final Map<String, ToolsLiveRead> _liveReads;
  late final Map<String, ToolsLiveRead> _cachedReads;
  // Keep-alive tabs (Dec 22, 2026): not `final` any more. A remount
  // used to re-capture this epoch on every visit to the tab; the
  // screen now survives the switch, so the reentry refresh
  // re-captures it instead, and the staleness check in
  // [_loadLiveGlance] keeps comparing against the CURRENT visit's
  // epoch rather than the one from the session's first visit.
  late Future<PatternsCacheEpoch?> _liveOwner;

  late final TextEditingController _search;
  late final ScrollController _scroll;
  late String _query;

  @override
  void initState() {
    super.initState();
    _tiles = _availableTiles;
    WidgetsBinding.instance.addObserver(this);
    final browse = widget.browseState;
    widget.reentry?.addListener(_onTabReentered);
    _query = browse?._query ?? '';
    _search = TextEditingController(text: _query);
    _scroll = ScrollController(
      initialScrollOffset: browse?._offset ?? 0,
      // The snapshot is scoped to this shell, not the Navigator route.
      keepScrollOffset: false,
    );
    if (browse != null) {
      _scroll.addListener(() => browse._offset = _scroll.offset);
    }
    _store = widget.orderStore ?? ToolOrderStore();
    _tiles = _ordered(const []);
    _enter = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _liveReads = widget.liveReads ?? toolsLiveReads();
    _cachedReads = widget.liveReads == null ? toolsCachedReads() : const {};
    final batch = widget.liveLoader;
    if (batch == null) {
      _liveOwner = _captureLiveOwner();
      for (final id in _liveReads.keys) {
        if (id != 'labs') unawaited(_loadLiveGlance(id));
      }
    } else {
      unawaited(_loadBatchFixture(batch));
    }
    _loadOrder();
    unawaited(_loadSizes());
    _loadLabsGate();
    unawaited(_probeClinicalRecords());
    unawaited(_loadMembership());
  }

  Future<void> _loadMembership({bool refresh = false}) async {
    final request = ++_membershipRequest;
    if (_showPremiumOutlines && mounted) {
      setState(() => _showPremiumOutlines = false);
    }
    bool free = false;
    try {
      final fixture = widget.membershipReader;
      if (fixture != null) {
        free = isConfirmedFreeToolsMembership(await fixture());
      } else {
        final owner = await _captureLiveOwner();
        if (owner == null || !mounted || request != _membershipRequest) return;
        final backend = TabsBackend();
        try {
          // The normal read shares the existing session-scoped pull with
          // Labs and featured glances. Only a relevant route return or
          // resume after a possible upgrade asks for fresh membership.
          if (refresh) backend.invalidateSyncPull();
          final pull = await backend.fetchSyncPull();
          free = isConfirmedFreeToolsMembership(pull) &&
              await _captureLiveOwner() == owner;
        } finally {
          backend.close();
        }
      }
    } catch (_) {
      // The Tools screen remains responsive; unknown never gets gold.
    }
    if (mounted && request == _membershipRequest && free != _showPremiumOutlines) {
      setState(() => _showPremiumOutlines = free);
    }
  }

  /// Keep-alive tabs (Dec 22, 2026) - the shell showed this screen
  /// again. This re-runs the same open-time loads `initState`
  /// fires, which is what returning to this tab did back when
  /// every visit built a brand new screen.
  void _onTabReentered() {
    if (!mounted) return;
    if (widget.liveLoader == null) {
      _liveOwner = _captureLiveOwner();
      for (final id in _liveReads.keys) {
        if (id != 'labs') unawaited(_loadLiveGlance(id));
      }
    }
    _loadOrder();
    _loadLabsGate();
    unawaited(_probeClinicalRecords());
    unawaited(_loadMembership());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_probeClinicalRecords());
      unawaited(_loadMembership(refresh: _showPremiumOutlines));
    }
  }

  Future<void> _loadBatchFixture(ToolsLiveLoader loader) async {
    try {
      final live = await loader();
      if (mounted) setState(() => _live = live);
    } catch (_) {
      // The static cards remain usable.
    }
  }

  Future<PatternsCacheEpoch?> _captureLiveOwner() async {
    try {
      return await PatternsCacheSession.capture();
    } catch (_) {
      return null;
    }
  }

  Future<void> _loadLiveGlance(String id) async {
    final read = _liveReads[id];
    if (read == null) return;
    final labsGeneration = _labsLiveGeneration;
    bool current() =>
        mounted &&
        (id != 'labs' ||
            (_labsEnabled && labsGeneration == _labsLiveGeneration));
    try {
      final owner = await _liveOwner;
      if (owner == null || !current()) return;
      if (id == 'labs' && (await _captureLiveOwner() != owner || !current())) {
        return;
      }
      final cachedRead = _cachedReads[id];
      if (cachedRead != null) {
        final cached = await cachedRead();
        if (cached != null && current() && await _captureLiveOwner() == owner) {
          setState(() => _live = {..._live, id: ToolLive(
            value: cached.value, unit: cached.unit, fill: cached.fill,
            items: cached.items, spark: cached.spark,
            caption: cached.caption == null ? 'Saved' : '${cached.caption} · saved',
          )});
        }
      }
      if (!current()) return;
      final glance = await read();
      if (glance == null || !current()) return;
      // A late reply from a departing account or revoked Labs display
      // generation must not paint, even if the route hasn't disposed yet.
      final activeOwner = await _captureLiveOwner();
      if (activeOwner != owner || !current()) return;
      setState(() => _live = {..._live, id: glance});
    } on LabsApiException catch (error) {
      if (id == 'labs' && error.invalidatesSavedView && current() &&
          await _captureLiveOwner() == await _liveOwner && current()) {
        setState(() => _live = {..._live}..remove(id));
      }
    } catch (_) {
      // A failed source preserves its explicitly labelled saved glance.
    }
  }

  /// Labs (DRAFT): the tile list for this session — defaults, the saved
  /// order applied, and the Labs tile placed when the gate passed.
  List<ToolTile> _ordered(List<String> saved) {
    final defaults = [
      ..._availableTiles,
      if (_clinicalRecords?.active == true) healthRecordsToolTile,
    ];
    if (!_labsEnabled) return applyTileOrder(defaults, saved);
    return placeLabsTile(
        applyTileOrder([...defaults, labsToolTile], saved), saved);
  }

  /// Applies a Labs gate verdict to the tile list (the seed and
  /// the revalidation share this one path).
  void _applyLabsEnabled(bool enabled) {
    if (!mounted) return;
    _labsLiveGeneration++;
    setState(() {
      _labsEnabled = enabled;
      if (!enabled && _live.containsKey('labs')) {
        _live = {..._live}..remove('labs');
      }
      _tiles = _ordered(_savedOrder.isNotEmpty
          ? _savedOrder
          : _tiles.map((t) => t.id).toList());
    });
    if (enabled && widget.liveLoader == null) {
      unawaited(_loadLiveGlance('labs'));
    }
  }

  Future<void> _loadLabsGate() async {
    // Instant paint (Dec 7, 2026; DIAGNOSIS.md in
    // build-labs-tile-delay): seed from the persisted verdict for
    // THIS account so the tile is simply there on the first frame
    // — the verdict is a DISPLAY cache only (see
    // LabsGateVerdictStore); the Labs screen's own data loads and
    // every Labs API call stay server-gated exactly as before.
    final cached = await LabsGate.cachedVerdict();
    if (!mounted) return;
    if (cached != null && cached != _labsEnabled) {
      _applyLabsEnabled(cached);
    }
    // Revalidate with the existing pull, exactly as before. Only
    // a DEFINITIVE verdict replaces the seed: an unknown outcome
    // (offline / failed pull) leaves the painted state standing,
    // and a fresh definitive off removes a tile the cache painted.
    final resolution = await LabsGate.resolve();
    if (!mounted) return;
    if (resolution == LabsGateResolution.unknown) return;
    final enabled = resolution == LabsGateResolution.on;
    if (enabled != _labsEnabled) _applyLabsEnabled(enabled);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Inherited widgets (MediaQuery) can't be read in initState.
    if (_enterScheduled) return;
    _enterScheduled = true;
    if (animationsDisabled(context)) {
      _enter.value = 1.0;
    } else {
      _enter.forward();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disposeClinicalRecords();
    widget.reentry?.removeListener(_onTabReentered);
    _enter.dispose();
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadOrder() async {
    final saved = await _store.loadOrder();
    if (!mounted || saved == null || saved.isEmpty) return;
    // A saved order from before the Session #1 pull may still carry
    // the removed lean-test tile id; applyTileOrder drops unknown
    // ids, so it can never resurrect the tile.
    setState(() {
      _savedOrder = saved;
      _tiles = _ordered(saved);
    });
  }

  @override
  void didUpdateWidget(covariant ToolsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.healthRecordsRepository,
        widget.healthRecordsRepository) ||
        oldWidget.clinicalRecordsOwner != widget.clinicalRecordsOwner) {
      _disposeClinicalRecords();
      _tiles = _ordered(_tiles.map((tile) => tile.id).toList());
      unawaited(_probeClinicalRecords());
    }
  }

  Future<void> _loadSizes() async {
    final sizes = await _store.loadSizes();
    if (!mounted) return;
    final known = {
      ...defaultToolTiles.map((t) => t.id),
      labsToolTile.id, healthRecordsToolTile.id, _migraineAttackTile.id,
    };
    setState(() {
      _tileSpans = {for (final e in sizes.entries)
        if (known.contains(e.key)) e.key: e.value};
      _sizesReady = true;
    });
  }

  ToolTileSpan _defaultSpan(ToolTile tile) =>
      ToolTileSpan(1, _tiles.isNotEmpty && _tiles.first.id == tile.id ? 2 : 1);

  ToolTileSpan _span(ToolTile tile) => _tileSpans[tile.id] ?? _defaultSpan(tile);

  ToolTileSpan _previewSpan(ToolTile tile) {
    final preview = _resizePreview;
    final span = _span(tile);
    if (preview == null || preview.id != tile.id) return span;
    return span.resize(horizontal: preview.horizontal, step: preview.step);
  }

  void _beginResize(ToolTile tile, bool horizontal, bool reverse) {
    if (!_editMode || !_sizesReady || _resizePreview != null) return;
    setState(() => _resizePreview = _ToolResizePreview(
        tile.id, horizontal, reverse, 0));
  }

  void _moveResize(ToolTile tile, bool horizontal, bool reverse, double distance) {
    final preview = _resizePreview;
    if (preview == null || preview.id != tile.id ||
        preview.horizontal != horizontal || preview.reverse != reverse) {
      return;
    }
    if (preview.distance == distance) return;
    setState(() => _resizePreview = _ToolResizePreview(
        tile.id, horizontal, reverse, distance));
  }

  void _finishResize(ToolTile tile, bool horizontal, bool reverse, bool commit) {
    final preview = _resizePreview;
    if (preview == null || preview.id != tile.id ||
        preview.horizontal != horizontal || preview.reverse != reverse) {
      return;
    }
    setState(() => _resizePreview = null);
    if (commit) _resize(tile, horizontal: horizontal, step: preview.step);
  }

  void _resize(ToolTile tile, {required bool horizontal, required int step}) {
    if (!_editMode || !_sizesReady || step == 0) return;
    if (!_tiles.any((t) => t.id == tile.id) &&
        !(tile.id == _migraineAttackTile.id && widget.migraineController != null)) {
      return;
    }
    final current = _span(tile);
    final next = current.resize(horizontal: horizontal, step: step);
    if (next == current) return;
    setState(() {
      if (next == _defaultSpan(tile)) {
        _tileSpans.remove(tile.id);
      } else {
        _tileSpans[tile.id] = next;
      }
    });
  }

  void _saveTileSizes() {
    final snapshot = Map<String, ToolTileSpan>.of(_tileSpans);
    _sizeWrite = _sizeWrite.then((_) => _store.saveSizes(snapshot));
  }

  Future<void> _saveOrder() =>
      _store.saveOrder(_tiles.map((t) => t.id).toList());

  /// Round 18 — tiles now open their real screens (real backend data).
  /// Unknown ids fall back to the placeholder (should never happen).
  void _onTileTap(ToolTile tile) {
    if (_editMode) return;
    final migraine = widget.migraineController;
    if (tile.id == _migraineAttackTile.id && migraine == null) return;
    final records = _clinicalRecords;
    if (tile.id == healthRecordsToolTile.id && records?.active != true) return;
    final Widget screen = switch (tile.id) {
      'migraine_attack' => _MigraineAttackToolPage(controller: migraine!),
      'habits' => const HabitsScreen(),
      'reminders' => const RemindersScreen(),
      'lists' => const ListsScreen(),
      'notes' => const NotesScreen(),
      'project_focus' => const ProjectFocusScreen(),
      'body_info' => BodyInfoScreen(
          pushUpEnabled: _pushUpEnabled,
          pushUpScreenBuilder: widget.pushUpScreenBuilder,
        ),
      'tips_and_tricks' => TipsTricksScreen(
          billingService: widget.billingService,
          revenueCatService: widget.revenueCatService,
        ),
      'key_metrics' => const KeyMetricsScreen(),
      'trends' => const TrendsScreen(),
      'blood_pressure' => const BloodPressureToolScreen(),
      'food' => const FoodToolScreen(),
      'research' => ResearchToolScreen(
        billingService: widget.billingService,
        revenueCatService: widget.revenueCatService,
      ),
      'runs' => const RunsToolScreen(),
      'push_up_view' when _pushUpEnabled => widget.pushUpScreenBuilder?.call() ?? const PushUpViewScreen(),
      'labs' => const LabsScreen(),
      'health_records' => HealthRecordsScreen(
        repository: records!,
        appointments: widget.appointmentsRepository ?? _ownedAppointments,
      ),
      'water' => const WaterScreen(),
      'lean_test' => const LeanTestScreen(),
      _ => ToolPlaceholderScreen(tile: tile),
    };
    final route = Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => screen,
      ),
    );
    if (tile.hasPremiumActions || tile.id == 'research') {
      unawaited(route.then<void>((_) async {
        if (mounted) await _loadMembership(refresh: true);
      }));
    }
  }

  void _reorder(String draggedId, String targetId) {
    final next = swapTiles(_tiles, draggedId, targetId);
    if (identical(next, _tiles)) return;
    setState(() => _tiles = next);
    unawaited(_saveOrder());
  }

  void _exitEditMode() {
    setState(() {
      _resizePreview = null;
      _editMode = false;
    });
    unawaited(_saveOrder());
    if (_sizesReady) _saveTileSizes();
  }


  void _onWrappedTap() {
    final route = WrappedEntryScreen.routeForPushTap(
      wrappedService: widget.wrappedService,
      reducedMotion: animationsDisabled(context),
    );
    if (route != null) Navigator.of(context).push(route);
  }

  void _setQuery(String value) {
    _query = value;
    widget.browseState?._query = value;
  }

  List<ToolTile> get _searchResults {
    final q = _query.trim().toLowerCase();
    return [
      for (final t in [
        ..._tiles,
        if (widget.migraineController != null) _migraineAttackTile,
        if (_pushUpEnabled) pushUpToolTile,
      ])
        if (t.title.toLowerCase().contains(q) ||
            t.description.toLowerCase().contains(q))
          t,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final searching = _query.trim().isNotEmpty && !_editMode;
    final content = Scaffold(
      backgroundColor: NotelColors.palette.background,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _header(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) => ListView(
                  key: const ValueKey('tools_scroll'),
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 120),
                  children: [
                    if (_editMode)
                      const _EditHint()
                    else
                      _SearchField(
                        controller: _search,
                        onChanged: (v) => setState(() => _setQuery(v)),
                      ),
                    const SizedBox(height: 16),
                    if (searching)
                      ..._buildResults()
                    else
                      ..._buildBento(constraints.maxWidth - 32),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (animationsDisabled(context)) return content;
    return SlideTransition(
      position: Tween<Offset>(
        begin: const Offset(1.0, 0.0),
        end: Offset.zero,
      ).animate(CurvedAnimation(parent: _enter, curve: Curves.easeOut)),
      child: content,
    );
  }

  Widget _header() {
    final Widget action = _editMode
        ? ConstrainedBox(
            // Audit 6a (Oct 27, 2026) — the visible pill is ~28dp
            // high; only the hit area grows to the 48dp floor.
            constraints: const BoxConstraints(minHeight: 48),
            child: GestureDetector(
              onTap: _exitEditMode,
              behavior: HitTestBehavior.opaque,
              child: Center(
                widthFactor: 1,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                  decoration: BoxDecoration(
                    color: NotelColors.primary,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.check, size: 16, color: Colors.white),
                      SizedBox(width: 6),
                      Text(
                        'Done',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          )
        : _RoundButton(
            icon: Icons.swap_vert,
            semanticLabel: 'Reorder tiles',
            onTap: () => setState(() {
              _editMode = true;
              _search.clear();
              _setQuery('');
            }),
          );
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: NotelColors.legacyDarkHairline),
        ),
      ),
      // Title centered on the screen; the action sits at the right
      // edge and may take whatever width it needs (Done pill).
      child: Stack(
        alignment: Alignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 100),
            child: Text(
              'Tools',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w900,
                letterSpacing: -0.3,
                color: NotelColors.textPrimary,
              ),
            ),
          ),
          Align(alignment: Alignment.centerRight, child: action),
          const SizedBox(height: 48),
        ],
      ),
    );
  }

  List<Widget> _buildResults() {
    final results = _searchResults;
    if (results.isEmpty) {
      return [
        Padding(
          padding: const EdgeInsets.only(top: 32),
          child: Text(
            'No tools match "${_query.trim()}".',
            textAlign: TextAlign.center,
            style: TextStyle(color: NotelColors.textSecondary, fontSize: 14),
          ),
        ),
      ];
    }
    return [
      for (final t in results)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _ResultRow(
            tile: t,
            showPremiumOutline: _showPremiumOutlines && t.hasPremiumActions,
            live: _live[t.id],
            onTap: () => _onTileTap(t),
          ),
        ),
    ];
  }

  /// The bento: featured row A (one tall + two stacked), the wide
  /// Wrapped card, featured row B (two), then More tools.
  List<Widget> _buildBento(double width) {
    const gap = 10.0;
    // Existing text-scale sizing and default layout are unchanged.
    final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
    final extra = (scale - 1).clamp(0.0, 2.0);
    final rowH = 118.0 + extra * 70;
    final featured = _tiles.take(kFeaturedToolSlots).toList();
    final more = _tiles.skip(kFeaturedToolSlots).toList();
    final first = featured.take(3).toList();
    final second = featured.skip(3).toList();
    final moreItems = [
      ...more,
      if (widget.migraineController != null) _migraineAttackTile,
    ];
    final wide = width >= TabletContentShell.wideBreakpoint - 32;
    final cols = wide ? 6 : 4;
    final moreH = 88.0 + extra * 50;

    Widget featuredCard(ToolTile tile) => _slot(
      tile,
      (dragging, highlighted) => LayoutBuilder(
        builder: (context, cell) => _FeaturedCard(
          tile: tile,
          showPremiumOutline: _showPremiumOutlines && tile.hasPremiumActions,
          live: _live[tile.id],
          // Only show the tall card's extra content once the animated
          // geometry actually has space for it.
          size: cell.maxHeight >= rowH * 2 + gap - 0.5
              ? _CardSize.tall : _CardSize.regular,
          editMode: _editMode,
          dragging: dragging,
          highlighted: highlighted,
          onTap: () => _onTileTap(tile),
        ),
      ),
    );

    Widget moreCard(ToolTile tile) {
      if (tile.id == _migraineAttackTile.id) {
        return _resizeFrame(tile, _MoreTile(
          key: const ValueKey('tools_migraine_attack'),
          tile: tile,
          editMode: _editMode,
          dragging: false,
          highlighted: false,
          onTap: () => _onTileTap(tile),
        ));
      }
      final unitWidth = (width - gap * (cols - 1)) / cols;
      return _slot(tile, (dragging, highlighted) => LayoutBuilder(
        builder: (context, cell) {
          if (cell.maxWidth >= unitWidth * 2 + gap - 0.5 &&
              cell.maxHeight >= moreH * 2 + gap - 0.5) {
            return _FeaturedCard(
              tile: tile,
              showPremiumOutline: _showPremiumOutlines && tile.hasPremiumActions,
              live: _live[tile.id],
              size: _CardSize.regular,
              editMode: _editMode,
              dragging: dragging,
              highlighted: highlighted,
              onTap: () => _onTileTap(tile),
            );
          }
          return _MoreTile(
            tile: tile,
            showPremiumOutline: _showPremiumOutlines && tile.hasPremiumActions,
            editMode: _editMode,
            dragging: dragging,
            highlighted: highlighted,
            onTap: () => _onTileTap(tile),
          );
        },
      ));
    }

    Widget packed(List<ToolTile> tools, int columns, double unitHeight,
        Widget Function(ToolTile tile) render, {Key? key}) {
      if (tools.isEmpty) return const SizedBox.shrink();
      // The committed placement is the drag origin; the proposed grid is
      // packed separately. Never replace the Stack or the handle while a
      // pointer is down, even when crossing a discrete size boundary.
      final original = packToolTiles(tools.map(_span).toList(), columns);
      final placements = _resizePreview == null
          ? original
          : packToolTiles(tools.map(_previewSpan).toList(), columns);
      final unitWidth = (width - gap * (columns - 1)) / columns;
      final motion = MediaQuery.of(context).disableAnimations
          ? Duration.zero
          : const Duration(milliseconds: 150);
      Rect rectFor(ToolTilePlacement p) => Rect.fromLTWH(
          p.column * (unitWidth + gap),
          p.row * (unitHeight + gap),
          p.span.columns * unitWidth + (p.span.columns - 1) * gap,
          p.span.rows * unitHeight + (p.span.rows - 1) * gap);
      final active = tools.indexWhere((tile) => tile.id == _resizePreview?.id);
      final rects = placements.map(rectFor).toList();
      if (active >= 0) {
        final preview = _resizePreview!;
        final base = rectFor(original[active]);
        final delta = preview.reverse ? -preview.distance : preview.distance;
        if (preview.horizontal) {
          final w = (base.width + delta)
              .clamp(unitWidth, 2 * unitWidth + gap).toDouble();
          final x = (preview.reverse ? base.right - w : base.left)
              .clamp(0.0, width - w).toDouble();
          rects[active] = Rect.fromLTWH(x, base.top, w, base.height);
        } else {
          final h = (base.height + delta)
              .clamp(unitHeight, 2 * unitHeight + gap).toDouble();
          final y = (preview.reverse ? base.bottom - h : base.top)
              .clamp(0.0, double.infinity).toDouble();
          rects[active] = Rect.fromLTWH(base.left, y, base.width, h);
        }
      }
      var height = 0.0;
      for (final rect in rects) {
        if (rect.bottom > height) height = rect.bottom;
      }
      // Paint the held card above the others. Stable keyed children preserve
      // their gesture recognizers through every preview/repack.
      final order = [
        for (var i = 0; i < tools.length; i++)
          if (i != active) i,
        if (active >= 0) active,
      ];
      return AnimatedContainer(
        key: key,
        duration: _editMode ? motion : Duration.zero,
        curve: Curves.easeOutCubic,
        width: width,
        height: height,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (final i in order)
              AnimatedPositioned.fromRect(
                key: ValueKey('packed_tool_${tools[i].id}'),
                duration: i == active || !_editMode ? Duration.zero : motion,
                curve: Curves.easeOutCubic,
                rect: rects[i],
                child: render(tools[i]),
              ),
          ],
        ),
      );
    }

    Widget featuredPacked(List<ToolTile> tiles) => packed(
      tiles, 2, rowH,
      featuredCard,
    );

    return [
      featuredPacked(first),
      const SizedBox(height: gap),
      _WrappedCard(
        controller: widget.migraineController,
        onTap: _editMode ? null : _onWrappedTap,
        onMigraineTap: _editMode ? null : () => _onTileTap(_migraineAttackTile),
      ),
      const SizedBox(height: gap),
      featuredPacked(second),
      if (moreItems.isNotEmpty) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 24, 4, 10),
          child: Text(
            'MORE TOOLS',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.6,
              color: NotelColors.textSecondary,
            ),
          ),
        ),
        packed(moreItems, cols, moreH, moreCard,
            key: const ValueKey('tools_more_grid')),
      ],
    ];
  }

  /// Edges are siblings of the long-press draggable; an edge drag resizes
  /// rather than fighting the center's existing swap gesture. Keep the
  /// frame mounted in browse mode so starting a long press does not replace
  /// the draggable underneath it.
  Widget _resizeFrame(ToolTile tile, Widget child) {
    final span = _span(tile);
    return Stack(
      key: ValueKey('tools_cell_${tile.id}'),
      fit: StackFit.expand,
      children: [
        child,
        if (_editMode && _sizesReady) ...[
          Positioned.fill(
            child: Align(
              alignment: Alignment.centerLeft,
              child: _ToolResizeHandle(
                key: ValueKey('tools_resize_width_left_${tile.id}'),
                label: 'Resize ${tile.title} width from left',
                horizontal: true,
                reverse: true,
                current: span.columns,
                onResize: (step) => _resize(tile, horizontal: true, step: step),
                onStart: () => _beginResize(tile, true, true),
                onMove: (distance) => _moveResize(tile, true, true, distance),
                onFinish: (commit) => _finishResize(tile, true, true, commit),
              ),
            ),
          ),
          Positioned.fill(
            child: Align(
              alignment: Alignment.topCenter,
              child: _ToolResizeHandle(
                key: ValueKey('tools_resize_height_top_${tile.id}'),
                label: 'Resize ${tile.title} height from top',
                horizontal: false,
                reverse: true,
                current: span.rows,
                onResize: (step) => _resize(tile, horizontal: false, step: step),
                onStart: () => _beginResize(tile, false, true),
                onMove: (distance) => _moveResize(tile, false, true, distance),
                onFinish: (commit) => _finishResize(tile, false, true, commit),
              ),
            ),
          ),
          Positioned.fill(
            child: Align(
              alignment: Alignment.centerRight,
              child: _ToolResizeHandle(
                key: ValueKey('tools_resize_width_${tile.id}'),
                label: 'Resize ${tile.title} width',
                horizontal: true,
                current: span.columns,
                onResize: (step) => _resize(tile, horizontal: true, step: step),
                onStart: () => _beginResize(tile, true, false),
                onMove: (distance) => _moveResize(tile, true, false, distance),
                onFinish: (commit) => _finishResize(tile, true, false, commit),
              ),
            ),
          ),
          Positioned.fill(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: _ToolResizeHandle(
                key: ValueKey('tools_resize_height_${tile.id}'),
                label: 'Resize ${tile.title} height',
                horizontal: false,
                current: span.rows,
                onResize: (step) => _resize(tile, horizontal: false, step: step),
                onStart: () => _beginResize(tile, false, false),
                onMove: (distance) => _moveResize(tile, false, false, distance),
                onFinish: (commit) => _finishResize(tile, false, false, commit),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// A drag source + drop target around one tool. Dropping tool A
  /// on tool B swaps them; each then renders in its new space.
  Widget _slot(
    ToolTile tile,
    Widget Function(bool dragging, bool highlighted) build,
  ) {
    // The feedback takes the cell's own (tight) size, so the lifted
    // tool always matches the space it came from (Juno C4).
    return LayoutBuilder(
      builder: (context, cell) => _resizeFrame(tile, DragTarget<ToolTile>(
        onWillAcceptWithDetails: (details) => details.data.id != tile.id,
        onAcceptWithDetails: (details) => _reorder(details.data.id, tile.id),
        builder: (context, candidate, rejected) {
          final card = build(false, candidate.isNotEmpty);
          return LongPressDraggable<ToolTile>(
            data: tile,
            delay: const Duration(milliseconds: 350),
            onDragStarted: () {
              if (!_editMode) {
                setState(() {
                  _editMode = true;
                  _search.clear();
                  _setQuery('');
                });
              }
            },
            feedback: Material(
              color: Colors.transparent,
              child: SizedBox(
                width: cell.maxWidth,
                height: cell.maxHeight.isFinite ? cell.maxHeight : null,
                child: build(true, false),
              ),
            ),
            childWhenDragging: Opacity(opacity: 0.25, child: card),
            child: card,
          );
        },
      )),
    );
  }
}

class _ToolResizePreview {
  final String id;
  final bool horizontal;
  final bool reverse;
  // Screen-space displacement from the original pointer, unaffected by a
  // moving handle's local coordinate system.
  final double distance;
  const _ToolResizePreview(this.id, this.horizontal, this.reverse, this.distance);

  int get step => distance.abs() < 22 ? 0 :
      ((distance > 0) != reverse ? 1 : -1);
}

/// A small visible edge grip with a larger gesture target. The active edge
/// follows the pointer while nearby cards reflow; release snaps to a cell.
/// Screen readers get the same two discrete sizes through increase/decrease.
class _ToolResizeHandle extends StatefulWidget {
  final String label;
  final bool horizontal;
  final bool reverse;
  final int current;
  final ValueChanged<int> onResize;
  final VoidCallback onStart;
  final ValueChanged<double> onMove;
  final ValueChanged<bool> onFinish;

  const _ToolResizeHandle({
    super.key,
    required this.label,
    required this.horizontal,
    this.reverse = false,
    required this.current,
    required this.onResize,
    required this.onStart,
    required this.onMove,
    required this.onFinish,
  });

  @override
  State<_ToolResizeHandle> createState() => _ToolResizeHandleState();
}

class _ToolResizeHandleState extends State<_ToolResizeHandle> {
  Offset? _origin;
  int? _pointer;
  bool _active = false;

  void _start(DragStartDetails details) {
    _origin = details.globalPosition;
    setState(() => _active = true);
    widget.onStart();
  }

  void _update(DragUpdateDetails details) {
    final origin = _origin;
    if (origin == null) return;
    final delta = details.globalPosition - origin;
    widget.onMove(widget.horizontal ? delta.dx : delta.dy);
  }

  void _end(DragEndDetails _) => _finish(true);

  void _cancel() => _finish(false);

  void _finish(bool commit) {
    if (!_active) return;
    _origin = null;
    _pointer = null;
    setState(() => _active = false);
    widget.onFinish(commit);
  }

  @override
  Widget build(BuildContext context) {
    final color = _active
        ? NotelColors.primary
        : NotelColors.primaryText.withValues(alpha: 0.85);
    return Semantics(
      label: widget.label,
      value: '${widget.current} of 2 cells',
      increasedValue: widget.current < 2 ? '2 of 2 cells' : null,
      decreasedValue: widget.current > 1 ? '1 of 2 cells' : null,
      onIncrease: widget.current < 2 ? () => widget.onResize(1) : null,
      onDecrease: widget.current > 1 ? () => widget.onResize(-1) : null,
      // An accepted Flutter drag can report a pointer cancellation as
      // DragEndDetails. Observe the raw event first so it never commits.
      child: Listener(
        onPointerDown: (event) => _pointer ??= event.pointer,
        onPointerUp: (event) {
          if (_pointer == event.pointer && !_active) _pointer = null;
        },
        onPointerCancel: (event) {
          if (_pointer != event.pointer) return;
          _pointer = null;
          _cancel();
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: widget.horizontal ? _start : null,
          onHorizontalDragUpdate: widget.horizontal ? _update : null,
          onHorizontalDragEnd: widget.horizontal ? _end : null,
          onHorizontalDragCancel: widget.horizontal ? _cancel : null,
          onVerticalDragStart: widget.horizontal ? null : _start,
          onVerticalDragUpdate: widget.horizontal ? null : _update,
          onVerticalDragEnd: widget.horizontal ? null : _end,
          onVerticalDragCancel: widget.horizontal ? null : _cancel,
          child: SizedBox(
            width: widget.horizontal ? 32 : 48,
            height: widget.horizontal ? 48 : 32,
            child: Align(
              alignment: widget.horizontal
                  ? (widget.reverse ? Alignment.centerLeft : Alignment.centerRight)
                  : (widget.reverse ? Alignment.topCenter : Alignment.bottomCenter),
              child: Container(
                width: widget.horizontal ? 5 : 24,
                height: widget.horizontal ? 24 : 5,
                margin: widget.horizontal
                    ? (widget.reverse ? const EdgeInsets.only(left: 2) : const EdgeInsets.only(right: 2))
                    : (widget.reverse ? const EdgeInsets.only(top: 2) : const EdgeInsets.only(bottom: 2)),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MigraineAttackToolPage extends StatefulWidget {
  const _MigraineAttackToolPage({required this.controller});
  final MigraineController controller;

  @override
  State<_MigraineAttackToolPage> createState() => _MigraineAttackToolPageState();
}

class _MigraineAttackToolPageState extends State<_MigraineAttackToolPage> {
  Timer? _elapsed;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_syncTick);
    _syncTick();
  }

  void _syncTick() {
    if (widget.controller.isActive &&
        widget.controller.activeAttack?.guidedEndTimestamp == null) {
      _elapsed ??= Timer.periodic(const Duration(seconds: 30), (_) {
        if (!mounted || !(ModalRoute.of(context)?.isCurrent ?? false)) return;
        unawaited(widget.controller.refreshNotification());
      });
    } else {
      _elapsed?.cancel();
      _elapsed = null;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncTick);
    _elapsed?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Migraine Attack')),
    body: SafeArea(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [GuidedMigraineFlow(
          controller: widget.controller,
          onOpenLoggedEntry: (id) => Navigator.of(context).push<void>(
            SlidePageRoute<void>(
              reducedMotion: animationsDisabled(context),
              builder: (_) => HistoryScreen(focusEntryId: id),
            ),
          ),
        )],
      ),
    ),
  );
}

enum _CardSize { tall, regular }

/// Opaque, softly muted gold: avoiding blending with the violet
/// theme outline prevents the accent from looking purple on dark cards.
Color get premiumToolBorderColor => NotelColors.brightness == Brightness.dark
    ? const Color(0xff5b4c32)
    : const Color(0xffd7c9aa);

BoxDecoration _cardDecoration(double radius, {Color? border, bool premium = false}) {
  final base = NotelGlass.decoration(
    radius: radius,
    lightFallback: BoxDecoration(
      color: NotelColors.surface,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: NotelColors.cardBorder),
    ),
  );
  if (border != null) {
    return base.copyWith(border: Border.all(color: border, width: 2));
  }
  if (!premium) return base;
  return base.copyWith(border: Border.all(
    color: premiumToolBorderColor,
    width: 1,
  ));
}

class _RoundButton extends StatelessWidget {
  final IconData icon;
  final String semanticLabel;
  final VoidCallback onTap;

  const _RoundButton({
    required this.icon,
    required this.semanticLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: semanticLabel,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Center(
            child: Container(
              width: 44,
              height: 44,
              decoration: NotelGlass.circleDecoration(
                lightFallback: BoxDecoration(
                  shape: BoxShape.circle,
                  color: NotelColors.surface,
                  border: Border.all(color: NotelColors.cardBorder),
                ),
              ),
              child: Icon(icon,
                  size: 22,
                  color: NotelColors.textPrimary,
                  semanticLabel: semanticLabel),
            ),
          ),
        ),
      ),
    );
  }
}

class _SearchField extends StatelessWidget {
  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  const _SearchField({required this.controller, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 50,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: _cardDecoration(25),
      child: Row(
        children: [
          Icon(Icons.search, size: 22, color: NotelColors.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              key: const ValueKey('tools_search'),
              controller: controller,
              onChanged: onChanged,
              textInputAction: TextInputAction.search,
              style: TextStyle(fontSize: 15, color: NotelColors.textPrimary),
              cursorColor: NotelColors.primary,
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: 'Search tools',
                hintStyle:
                    TextStyle(fontSize: 15, color: NotelColors.textSecondary),
              ),
            ),
          ),
          if (controller.text.isNotEmpty)
            GestureDetector(
              onTap: () {
                controller.clear();
                onChanged('');
              },
              child: Icon(Icons.close,
                  size: 20,
                  color: NotelColors.textSecondary,
                  semanticLabel: 'Clear search'),
            ),
        ],
      ),
    );
  }
}

class _EditHint extends StatelessWidget {
  const _EditHint();

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 50),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: NotelColors.primary.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(25),
      ),
      child: Row(
        children: [
          Icon(Icons.open_with, size: 18, color: NotelColors.primaryText),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              'Drag to swap. Slide edges to resize. Tap Done to save.',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: NotelColors.primaryText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _WrappedCard extends StatefulWidget {
  final MigraineController? controller;
  final VoidCallback? onTap;
  final VoidCallback? onMigraineTap;

  const _WrappedCard({this.controller, this.onTap, this.onMigraineTap});

  @override
  State<_WrappedCard> createState() => _WrappedCardState();
}

class _WrappedCardState extends State<_WrappedCard> {
  Timer? _tick;

  bool get _running {
    final attack = widget.controller?.activeAttack;
    return attack != null && attack.guidedEndTimestamp == null;
  }

  @override
  void initState() {
    super.initState();
    widget.controller?.addListener(_onAttackChanged);
    _scheduleMinute();
  }

  @override
  void didUpdateWidget(covariant _WrappedCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_onAttackChanged);
      widget.controller?.addListener(_onAttackChanged);
      _scheduleMinute();
    }
  }

  void _onAttackChanged() {
    if (!mounted) return;
    setState(() {});
    _scheduleMinute();
  }

  void _scheduleMinute() {
    _tick?.cancel();
    _tick = null;
    final controller = widget.controller;
    final attack = controller?.activeAttack;
    if (controller == null || attack == null ||
        attack.guidedEndTimestamp != null) {
      return;
    }
    const minuteMs = Duration.millisecondsPerMinute;
    final elapsedMs = controller.nowMs() - attack.startTimestamp;
    final delay = elapsedMs < 0 ? minuteMs : minuteMs - elapsedMs % minuteMs;
    _tick = Timer(Duration(milliseconds: delay), _onAttackChanged);
  }

  @override
  void dispose() {
    _tick?.cancel();
    widget.controller?.removeListener(_onAttackChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final running = _running;
    final minutes = controller == null
        ? 0
        : controller.activeAttack?.elapsedMinutes(controller.nowMs()) ?? 0;
    final onTap = running ? widget.onMigraineTap : widget.onTap;
    final face = Row(
      key: ValueKey(running),
      children: [
        Icon(running ? Icons.timer_outlined : Icons.celebration,
            size: 40, color: Colors.white),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                running ? '$minutes MIN ELAPSED' : 'YEAR IN REVIEW',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.6,
                  color: Color(0xFFC8C0FF),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                running ? 'Migraine in progress' : 'Wrapped 2026',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return Semantics(
      button: onTap != null,
      label: running
          ? 'Migraine in progress. $minutes minutes elapsed. Open attack.'
          : 'Wrapped 2026, year in review.',
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('tools_wrapped_entry'),
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: NotelColors.cardBorder),
              gradient: LinearGradient(
                // Dark: purple melting into the card surface, as on
                // the mock. Light: an all-purple band so the white
                // text keeps its contrast end to end.
                colors: NotelGlass.isActive
                    ? [const Color(0xFF3A2B8A), NotelColors.surface]
                    : const [Color(0xFF4B3BB8), Color(0xFF7C6EFF)],
                stops: const [0.0, 0.85],
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            child: Row(
              children: [
                Expanded(
                  child: animationsDisabled(context)
                      ? face
                      : AnimatedSwitcher(
                          duration: const Duration(milliseconds: 240),
                          transitionBuilder: (child, animation) => FadeTransition(
                            opacity: animation,
                            child: ScaleTransition(
                              scale: Tween<double>(begin: 0.98, end: 1)
                                  .animate(animation),
                              alignment: Alignment.centerLeft,
                              child: child,
                            ),
                          ),
                          child: face,
                        ),
                ),
                const Icon(Icons.chevron_right, color: Colors.white, size: 24),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Small purple icon badge, as on Home's tiles.
class _Badge extends StatelessWidget {
  final IconData icon;
  final double size;
  const _Badge(this.icon, {this.size = 34});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: NotelColors.primary.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Icon(icon, size: size * 0.55, color: NotelColors.primaryText),
    );
  }
}

class _FeaturedCard extends StatelessWidget {
  final ToolTile tile;
  final bool showPremiumOutline;
  final ToolLive? live;
  final _CardSize size;
  final bool editMode;
  final bool dragging;
  final bool highlighted;
  final VoidCallback onTap;

  const _FeaturedCard({
    required this.tile,
    this.showPremiumOutline = false,
    required this.live,
    required this.size,
    required this.editMode,
    required this.dragging,
    required this.highlighted,
    required this.onTap,
  });

  String get _semantics {
    final l = live;
    if (l == null || l.value == null) return '${tile.title}, ${tile.description}';
    return [
      tile.title,
      '${l.value}${l.unit ?? ''}',
      if (l.caption != null) l.caption!,
    ].join(', ');
  }

  @override
  Widget build(BuildContext context) {
    final l = live;
    final tall = size == _CardSize.tall;
    final hasValue = l?.value != null;
    final border = dragging
        ? NotelColors.primary
        : highlighted
            ? NotelColors.primary
            : editMode
                ? NotelColors.primary.withValues(alpha: 0.45)
                : null;

    final header = Row(
      children: [
        if (tall) ...[
          _Badge(tile.icon),
          const SizedBox(width: 10),
        ],
        Expanded(
          child: Text(
            tile.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: NotelColors.textPrimary,
            ),
          ),
        ),
        if (editMode && !dragging)
          Icon(Icons.drag_indicator,
              size: 20,
              color: NotelColors.primary.withValues(alpha: 0.7),
              semanticLabel: 'Drag handle')
        else if (!tall)
          Icon(tile.icon, size: 22, color: NotelColors.primaryText),
      ],
    );

    final valueText = hasValue
        ? Text.rich(
            TextSpan(children: [
              TextSpan(
                text: l!.value,
                style: TextStyle(
                  fontSize: tall ? 40 : 26,
                  fontWeight: FontWeight.w900,
                  height: 1.1,
                  color: NotelColors.textPrimary,
                ),
              ),
              if (l.unit != null)
                TextSpan(
                  text: l.unit,
                  style: TextStyle(
                    fontSize: l.unit!.startsWith('/') ? (tall ? 40 : 26) : 13,
                    fontWeight: l.unit!.startsWith('/')
                        ? FontWeight.w900
                        : FontWeight.w500,
                    color: NotelColors.textSecondary.withValues(
                        alpha: l.unit!.startsWith('/') ? 0.6 : 1),
                  ),
                ),
            ]),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          )
        : null;

    final caption = Text(
      hasValue ? (l!.caption ?? '') : tile.description,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 13, color: NotelColors.textSecondary),
    );

    final showSpark = !tall && (l?.spark.length ?? 0) >= 3;

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        if (showSpark) ...[
          const SizedBox(height: 8),
          Expanded(
            child: CustomPaint(
              size: Size.infinite,
              painter: _SparkPainter(l!.spark, NotelColors.heartRateRed),
            ),
          ),
          const SizedBox(height: 4),
          caption,
        ] else if (valueText != null) ...[
          SizedBox(height: tall ? 14 : 10),
          Flexible(
            flex: tall ? 3 : 1,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: valueText,
            ),
          ),
          caption,
        ] else ...[
          const Spacer(),
          if (tall) ...[
            Text(
              tile.description,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style:
                  TextStyle(fontSize: 15, color: NotelColors.textSecondary),
            ),
          ] else
            caption,
        ],
        if (tall && (l?.items.isNotEmpty ?? false)) ...[
          const Spacer(),
          for (final item in l!.items)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Icon(
                    item.done
                        ? Icons.check_circle
                        : Icons.radio_button_unchecked,
                    size: 18,
                    color: item.done
                        ? NotelColors.primary
                        : NotelColors.textSecondary.withValues(alpha: 0.5),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: item.done
                            ? NotelColors.textPrimary
                            : NotelColors.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ] else if (tall && valueText != null && (l?.spark.length ?? 0) >= 3) ...[
          const SizedBox(height: 12),
          Expanded(
            child: CustomPaint(
              size: Size.infinite,
              painter: _SparkPainter(l!.spark, NotelColors.heartRateRed),
            ),
          ),
        ] else if (tall && valueText != null) ...[
          const Spacer(),
          Text(
            tile.description,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13, color: NotelColors.textSecondary),
          ),
        ],
      ],
    );

    final fill = l?.fill;
    Widget card = Container(
      decoration: _cardDecoration(20, border: border, premium: showPremiumOutline),
      clipBehavior: Clip.antiAlias,
      // Tools keeps the dark glass fill and border, without the lit rim.
      child: Stack(
        children: [
            if (fill != null && fill > 0)
              Positioned.fill(
                child: FractionallySizedBox(
                  alignment: Alignment.bottomCenter,
                  heightFactor: fill,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          NotelColors.info.withValues(alpha: 0.38),
                          NotelColors.info.withValues(alpha: 0.14),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            Padding(
              padding: EdgeInsets.all(tall ? 16 : 16),
              child: LayoutBuilder(
                builder: (context, cell) {
                  // The available interior can be smaller than the nominal
                  // row during a snap. Keep the habit glance genuinely
                  // compact instead of letting its tall item list overflow.
                  if (cell.maxHeight < 144 &&
                      (l?.items.isNotEmpty ?? false) &&
                      valueText != null) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        header,
                        const SizedBox(height: 6),
                        Expanded(
                          flex: 2,
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerLeft,
                            child: valueText,
                          ),
                        ),
                        Flexible(child: caption),
                      ],
                    );
                  }
                  return body;
                },
              ),
            ),
        ],
      ),
    );
    if (dragging) {
      card = Transform.scale(
        scale: 1.04,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.5),
                blurRadius: 18,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: card,
        ),
      );
    }
    return Semantics(
      button: !editMode,
      label: showPremiumOutline ? '$_semantics, Premium features' : _semantics,
      excludeSemantics: true,
      child: GestureDetector(
        onTap: editMode || dragging ? null : onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          child: KeyedSubtree(key: ValueKey('${tile.id}-$size'), child: card),
        ),
      ),
    );
  }
}

/// A "More tools" box: the icon with the tool's name inside the box
/// (founder, Dec 18, 2026: people should know what each tool is
/// before they tap it).
class _MoreTile extends StatelessWidget {
  final ToolTile tile;
  final bool showPremiumOutline;
  final bool editMode;
  final bool dragging;
  final bool highlighted;
  final VoidCallback onTap;

  const _MoreTile({
    super.key,
    required this.tile,
    this.showPremiumOutline = false,
    required this.editMode,
    required this.dragging,
    required this.highlighted,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final border = dragging || highlighted
        ? NotelColors.primary
        : editMode
            ? NotelColors.primary.withValues(alpha: 0.45)
            : null;
    Widget box = Container(
      decoration: _cardDecoration(18, border: border, premium: showPremiumOutline),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
            Icon(tile.icon, size: 26, color: NotelColors.primaryText),
            const SizedBox(height: 6),
            Text(
              tile.title,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                height: 1.15,
                fontWeight: FontWeight.w600,
                color: NotelColors.textPrimary,
              ),
            ),
        ],
      ),
    );
    if (dragging) box = Transform.scale(scale: 1.08, child: box);
    return Semantics(
      button: !editMode,
      label: '${tile.title}, ${tile.description}${showPremiumOutline ? ', Premium features' : ''}',
      excludeSemantics: true,
      child: GestureDetector(
        onTap: editMode || dragging ? null : onTap,
        behavior: HitTestBehavior.opaque,
        child: box,
      ),
    );
  }
}

class _ResultRow extends StatelessWidget {
  final ToolTile tile;
  final bool showPremiumOutline;
  final ToolLive? live;
  final VoidCallback onTap;

  const _ResultRow({required this.tile, required this.showPremiumOutline, required this.live, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final l = live;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: _cardDecoration(18, premium: showPremiumOutline),
        child: Row(
          children: [
            _Badge(tile.icon, size: 40),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(tile.title,
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: NotelColors.textPrimary)),
                  Text(tile.description,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 13, color: NotelColors.textSecondary)),
                ],
              ),
            ),
            if (l?.value != null)
              Text('${l!.value}${l.unit ?? ''}',
                  style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: NotelColors.textPrimary)),
            Icon(Icons.chevron_right,
                size: 20, color: NotelColors.textSecondary),
          ],
        ),
      ),
    );
  }
}

class _SparkPainter extends CustomPainter {
  final List<double> values;
  final Color color;

  _SparkPainter(this.values, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2 || size.isEmpty) return;
    var lo = values.first, hi = values.first;
    for (final v in values) {
      if (v < lo) lo = v;
      if (v > hi) hi = v;
    }
    final span = (hi - lo) == 0 ? 1.0 : hi - lo;
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final y = size.height - 2 - (size.height - 4) * (values[i] - lo) / span;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_SparkPainter old) =>
      old.values != values || old.color != color;
}
