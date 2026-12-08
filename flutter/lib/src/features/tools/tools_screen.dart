import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:tabs_lab/src/data/billing_service.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/revenuecat_service.dart';
import 'package:tabs_lab/src/data/water_strings.dart';
import 'package:tabs_lab/src/features/tools/blood_pressure_tool_screen.dart';
import 'package:tabs_lab/src/features/tools/body_info_screen.dart';
import 'package:tabs_lab/src/features/tools/food_screen.dart';
import 'package:tabs_lab/src/features/tools/habits_screen.dart';
import 'package:tabs_lab/src/features/tools/health_coach_screen.dart';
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
import 'package:tabs_lab/src/features/tools/trends_screen.dart';
import 'package:tabs_lab/src/features/tools/water_screen.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_entry_screen.dart';
import 'package:tabs_lab/src/features/shell/tablet_content_shell.dart';
import 'package:tabs_lab/src/theme/animations.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

/// Round 17 — the Tools screen (native `InfoScreen.kt`), UI only.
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
const List<ToolTile> defaultToolTiles = [
  ToolTile('habits', 'Habits', Icons.check_circle, 'Daily routine tracking'),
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
  ToolTile(
    'health_coach',
    'Health Coach',
    Icons.question_mark,
    'Personalized Advice',
  ),
  ToolTile('key_metrics', 'Key Metrics', Icons.bar_chart, 'Your Body Data'),
  ToolTile('trends', 'Trends', Icons.trending_up, 'Patterns over time'),
  ToolTile(
    'blood_pressure',
    'Blood Pressure',
    Icons.favorite,
    'Systolic & Diastolic',
  ),
  ToolTile('food', 'Food', Icons.restaurant, 'Sensitivity Checker'),
  ToolTile('research', 'Research', Icons.menu_book, 'Health research library'),
  // Runs tool (Nov 29, 2026) — Juno §E tile copy, verbatim.
  ToolTile('runs', 'Runs', Icons.directions_run, 'Imported runs & heart rate'),
  // Water / Liquid Intake (Dec 5, 2026) — all users, no gate; copy
  // lives in water_strings.dart for the Juno pass (inventory 1–2).
  ToolTile('water', WaterStrings.tileTitle, Icons.water_drop,
      WaterStrings.tileDescription),
  // Push-Up View (Dec 7, 2026) — all users, no gate; description
  // is Juno-ruled (JUNO-STRING-PASS §1) in push_up_view_strings.
  ToolTile('push_up_view', 'Push-Up View', Icons.fitness_center,
      PushUpViewStrings.tileDescription),
];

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
}

// Session #1 safety decision (2026-11-09): the guided lean test's
// Tools tile entry point is PULLED. The guided flow is an
// unsupervised orthostatic provocation test and must not be
// startable from the app. The guided screens and the session
// store stay in the tree, dormant and unreachable; users'
// recorded lean-test entries stay viewable in History (they are
// ordinary log entries filed under Symptoms). See
// team/memory/decisions/2026-11-09-lean-test-guided-flow-pulled.md.

class ToolsScreen extends StatefulWidget {
  /// Injectable for tests.
  final ToolOrderStore? orderStore;

  /// The app-owned billing service (single instance), forwarded
  /// to Research → its pushed Settings screen.
  final BillingService? billingService;

  /// The app-owned RevenueCat service (single instance, iOS),
  /// forwarded beside [billingService] to Research → its pushed
  /// Settings screen.
  final RevenueCatService? revenueCatService;

  const ToolsScreen({
    super.key,
    this.orderStore,
    this.billingService,
    this.revenueCatService,
  });

  @override
  State<ToolsScreen> createState() => _ToolsScreenState();
}

class _ToolsScreenState extends State<ToolsScreen>
    with SingleTickerProviderStateMixin {
  late final ToolOrderStore _store;
  List<ToolTile> _tiles = defaultToolTiles;
  bool _editMode = false;

  /// Labs (DRAFT): founder display gate, resolved async ([LabsGate]).
  bool _labsEnabled = false;
  List<String> _savedOrder = const [];

  late final AnimationController _enter;
  bool _enterScheduled = false;

  @override
  void initState() {
    super.initState();
    _store = widget.orderStore ?? ToolOrderStore();
    _enter = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );
    _loadOrder();
    _loadLabsGate();
  }

  /// Labs (DRAFT): the tile list for this session — defaults, the saved
  /// order applied, and the Labs tile placed when the gate passed.
  List<ToolTile> _ordered(List<String> saved) {
    if (!_labsEnabled) return applyTileOrder(defaultToolTiles, saved);
    return placeLabsTile(
        applyTileOrder([...defaultToolTiles, labsToolTile], saved), saved);
  }

  /// Applies a Labs gate verdict to the tile list (the seed and
  /// the revalidation share this one path).
  void _applyLabsEnabled(bool enabled) {
    if (!mounted) return;
    setState(() {
      _labsEnabled = enabled;
      _tiles = _ordered(_savedOrder.isNotEmpty
          ? _savedOrder
          : _tiles.map((t) => t.id).toList());
    });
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
    _enter.dispose();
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

  Future<void> _saveOrder() =>
      _store.saveOrder(_tiles.map((t) => t.id).toList());

  /// Round 18 — tiles now open their real screens (real backend data).
  /// Unknown ids fall back to the placeholder (should never happen).
  void _onTileTap(ToolTile tile) {
    if (_editMode) return;
    final Widget screen = switch (tile.id) {
      'habits' => const HabitsScreen(),
      'reminders' => const RemindersScreen(),
      'lists' => const ListsScreen(),
      'notes' => const NotesScreen(),
      'project_focus' => const ProjectFocusScreen(),
      'body_info' => const BodyInfoScreen(),
      'tips_and_tricks' => const TipsTricksScreen(),
      'health_coach' => const HealthCoachScreen(),
      'key_metrics' => const KeyMetricsScreen(),
      'trends' => const TrendsScreen(),
      'blood_pressure' => const BloodPressureToolScreen(),
      'food' => const FoodToolScreen(),
      'research' => ResearchToolScreen(
        billingService: widget.billingService,
        revenueCatService: widget.revenueCatService,
      ),
      'runs' => const RunsToolScreen(),
      'labs' => const LabsScreen(),
      'water' => const WaterScreen(),
      'push_up_view' => const PushUpViewScreen(),
      _ => ToolPlaceholderScreen(tile: tile),
    };
    Navigator.of(context).push(
      SlidePageRoute(
        reducedMotion: animationsDisabled(context),
        builder: (_) => screen,
      ),
    );
  }

  void _reorder(String draggedId, String targetId) {
    final next = moveTile(_tiles, draggedId, targetId);
    if (identical(next, _tiles)) return;
    setState(() => _tiles = next);
    unawaited(_saveOrder());
  }

  void _exitEditMode() {
    setState(() => _editMode = false);
    unawaited(_saveOrder());
  }

  @override
  Widget build(BuildContext context) {
    final content = Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        automaticallyImplyLeading: false,
        title: Text(
          'Tools',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        actions: [
          if (_editMode)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                // Audit 6a (Oct 27, 2026) — the visible pill is ~28dp
                // high; expand ONLY the hit area to the 48dp floor
                // with the in-app ConstrainedBox(minHeight: 48)
                // pattern (today_summary_card / medications_screen).
                // The pill's on-screen size is unchanged: the inner
                // Container keeps its own padding/radius and is
                // centered inside the taller hit box.
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: GestureDetector(
                    onTap: _exitEditMode,
                    behavior: HitTestBehavior.opaque,
                    child: Center(
                      widthFactor: 1,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 6,
                        ),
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
                ),
              ),
            )
          else
            IconButton(
              onPressed: () => setState(() => _editMode = true),
              icon: Icon(
                Icons.swap_vert,
                semanticLabel: 'Reorder tiles',
                color: NotelColors.textSecondary,
              ),
            ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: _InfoBanner(editMode: _editMode),
          ),
          // Tabs Wrapped (Dec 2026) — the quiet permanent Tools
          // entry (DESIGN §2): a plain row above the tile grid,
          // deliberately NOT a tile (the tile list is the native
          // DEFAULT_INFO_TILES contract). The entry screen fetches
          // the year's payload and opens the viewer, or shows its
          // not-ready state.
          if (!_editMode)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: Material(
                color: NotelColors.surface,
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  key: const ValueKey('tools_wrapped_entry'),
                  borderRadius: BorderRadius.circular(16),
                  onTap: () => Navigator.of(context).push(
                    SlidePageRoute(
                      reducedMotion: animationsDisabled(context),
                      builder: (_) => const WrappedEntryScreen(),
                    ),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 14),
                    child: Row(
                      children: [
                        Icon(Icons.celebration,
                            color: NotelColors.primary, size: 22),
                        SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Wrapped — your year in review',
                            style: TextStyle(
                              color: NotelColors.textPrimary,
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        Icon(Icons.chevron_right,
                            size: 20, color: NotelColors.textSecondary),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          Expanded(
            // MERGE (tablet + GAP-13): column count follows the
            // EFFECTIVE content width (LayoutBuilder constraints, so
            // split panes behave like phones) — 2 below
            // TabletContentShell.wideBreakpoint, 4 at/above it —
            // while the row extent grows with the effective text
            // scale (GAP-13: a fixed square overflows its Column at
            // 2.0x/3.0x; +100dp per scale step above 1.0, capped at
            // 3.0, measured for the tile's title/description block).
            // The grid scrolls, so taller rows stay usable.
            child: LayoutBuilder(
              builder: (context, constraints) {
                final crossAxisCount =
                    constraints.maxWidth >= TabletContentShell.wideBreakpoint
                        ? 4
                        : 2;
                final cellWidth = (constraints.maxWidth -
                        32 -
                        (crossAxisCount - 1) * 14) /
                    crossAxisCount;
                final scale = MediaQuery.textScalerOf(context).scale(15) / 15;
                final extra = (scale - 1).clamp(0.0, 2.0) * 100;
                return GridView(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: crossAxisCount,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
                    mainAxisExtent: cellWidth + extra,
                  ),
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 110),
                  children: [
                    for (final tile in _tiles) _reorderableCell(tile)
                  ],
                );
              },
            ),
          ),
        ],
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

  Widget _reorderableCell(ToolTile tile) {
    final card = _ToolCard(
      tile: tile,
      editMode: _editMode,
      onTap: () => _onTileTap(tile),
    );
    // The feedback tile takes its width from the grid cell's own
    // LayoutBuilder constraints — the effective (post-cap) cell
    // width by construction, so the dragged tile always matches the
    // cell it came from at every window size and column count. No
    // raw screen/MediaQuery width is consulted (Juno C4).
    return LayoutBuilder(
      builder: (context, cellConstraints) => DragTarget<ToolTile>(
        onWillAcceptWithDetails: (details) => details.data.id != tile.id,
        onAcceptWithDetails: (details) => _reorder(details.data.id, tile.id),
        builder: (context, candidate, rejected) {
          return LongPressDraggable<ToolTile>(
            data: tile,
            delay: const Duration(milliseconds: 350),
            onDragStarted: () {
              if (!_editMode) setState(() => _editMode = true);
            },
            feedback: Material(
              color: Colors.transparent,
              child: SizedBox(
                width: cellConstraints.maxWidth,
                child: _ToolCard(tile: tile, editMode: true, dragging: true),
              ),
            ),
            childWhenDragging: Opacity(opacity: 0.25, child: card),
            child: card,
          );
        },
      ),
    );
  }
}

class _InfoBanner extends StatelessWidget {
  final bool editMode;

  const _InfoBanner({required this.editMode});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: editMode
            ? NotelColors.primary.withValues(alpha: 0.12)
            : NotelColors.surfaceHigh.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(
            editMode ? Icons.open_with : Icons.touch_app,
            size: 16,
            color: editMode
                ? NotelColors.primaryText
                : NotelColors.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              editMode
                  ? "Drag tiles to reorder. Tap 'Done' to save."
                  : 'Explore your health resources. Long-press to reorder.',
              style: TextStyle(
                fontSize: 12,
                fontWeight: editMode ? FontWeight.bold : FontWeight.w500,
                color: editMode
                    ? NotelColors.primaryText
                    : NotelColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ToolCard extends StatelessWidget {
  final ToolTile tile;
  final bool editMode;
  final bool dragging;
  final VoidCallback? onTap;

  const _ToolCard({
    required this.tile,
    this.editMode = false,
    this.dragging = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final borderColor = dragging
        ? NotelColors.primary
        : editMode
        ? NotelColors.primary.withValues(alpha: 0.45)
        : NotelColors.cardBorder;
    final card = Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: borderColor, width: dragging ? 2 : 1),
        boxShadow: dragging
            ? [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.4),
                  blurRadius: 16,
                  offset: const Offset(0, 8),
                ),
              ]
            : null,
      ),
      child: Stack(
        children: [
          Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: NotelColors.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  tile.icon,
                  size: 22,
                  color: NotelColors.primary,
                  semanticLabel: tile.title,
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    tile.title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      height: 1.27,
                      color: NotelColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    tile.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.27,
                      color: NotelColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (editMode && !dragging)
            Positioned(
              top: 0,
              right: 0,
              child: Icon(
                Icons.drag_handle,
                size: 20,
                color: NotelColors.primary.withValues(alpha: 0.6),
                semanticLabel: 'Drag handle',
              ),
            ),
        ],
      ),
    );

    final scaled = dragging ? Transform.scale(scale: 1.05, child: card) : card;

    if (onTap == null || editMode) return scaled;
    return GestureDetector(onTap: onTap, child: scaled);
  }
}
