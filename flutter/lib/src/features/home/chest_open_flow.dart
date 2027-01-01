import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/chest_service.dart';
import 'package:tabs_lab/src/features/home/chest_art.dart';
import 'package:tabs_lab/src/data/gem_service.dart';
import 'package:tabs_lab/src/data/streak_store.dart';
import 'package:tabs_lab/src/data/xp_service.dart';

/// Chest open flow (CHESTS package, Nov 26, 2026; redesigned Dec 19,
/// 2026 as option B "Reel", picked by the founder from the
/// side-by-side mock — chest-popup-redesign in the project files):
///
/// - Lab black stage. The tier name sits in a slot REEL at the top
///   ("DAILY" / "STREAK" / "MEGA" in tier colors) with "Worth N
///   gems" under it; the chest sits below in a soft glow of its
///   tier color. No ribbon, no confetti, no orange arrow dots.
/// - Chances phase: three segments fill one per tap; the prompt
///   reads "Tap to spin" / "1 spin left". Each tap spins the reel
///   one full loop while the chest hops; it lands on the same tier
///   or the next one up when the server script says so, and the
///   chest art, glow and "Worth" line change on landing (with a
///   glow pulse on an upgrade). A tap during a spin lands the
///   running spin at once and spins again, so taps never get lost.
/// - After the last spin lands: segments fade, "Tap to open".
/// - Open tap: the chest hops high and flips once, turning to the
///   pre-rendered GOLD sprite, lands, and six gems fly out and
///   gather into one big gem; "+N" rolls in like an odometer over
///   "gems", then the caption, the new total pill and CONTINUE.
///
/// The flow calls `POST /chests/:id/open` ON ENTRY (via
/// [ChestService.openChest]) and animates the returned script —
/// gems are granted server-side in that call, so abandoning the
/// animation never loses them.
///
/// DEFERRED START (chest auto-present package, Dec 3, 2026): when
/// the flow is AUTO-PRESENTED for a fresh drop (the presenter path,
/// never the manual inbox path), entry must NOT consume the chest.
/// In deferred mode the screen sits in a pre-engagement phase —
/// the chest stage exactly as the chances phase renders it — and
/// the open call fires on the user's FIRST chance tap, spending
/// that chance when the script lands. Closing the flow before the
/// first tap makes no open call at all: the chest stays unopened
/// in the inbox, exactly the old prompt's "Later".

/// Rarity label colors for the reel. The first three keep the
/// banked tier colours (Bram, Nov 26, 2026) so nothing shifts for
/// an ordinary chest; the three above them climb towards gold, so
/// the reel reads as a ladder even with the sound off. The CHEST
/// SET package (Dec 22, 2026) replaced the three tiers with six
/// rarities, and the reel now spins through those.
abstract final class ChestRarityColors {
  static const Color common = Color(0xFFC9A7EB);
  static const Color uncommon = Color(0xFFA78BFA);
  static const Color rare = Color(0xFF6EE7F0);
  static const Color epic = Color(0xFFFFD74A);
  static const Color mythic = Color(0xFFFF8DC6);
  static const Color legendary = Color(0xFFFFF1A8);

  static Color of(ChestRarity rarity) => switch (rarity) {
    ChestRarity.common => common,
    ChestRarity.uncommon => uncommon,
    ChestRarity.rare => rare,
    ChestRarity.epic => epic,
    ChestRarity.mythic => mythic,
    ChestRarity.legendary => legendary,
  };
}

enum ChestOpenPhase {
  /// Deferred start only: the flow is presented but the user has
  /// not engaged yet — no open call has been made. The first
  /// chance tap engages (fires the call, spends chance #1 when
  /// the script lands).
  preEngagement,

  /// The open call is in flight (entered the flow, no script yet).
  loading,

  /// The open call failed; the chest stays in the inbox.
  loadFailed,

  /// Chances phase: taps spend dots and may upgrade the label.
  chances,

  /// All chances spent; "Tap to open!" is showing.
  readyToOpen,

  /// The squash/stretch/gold sequence is playing.
  opening,

  /// The gem-pile reward card is showing.
  reveal,
}

/// The open flow's state machine — pure Dart, driven by the screen
/// (which owns the clocks), so scripted outcomes are unit-testable
/// without timers: no upgrade / one upgrade / two upgrades / MEGA
/// start.
class ChestOpenController extends ChangeNotifier {
  ChestOpenController({
    required this.chest,
    required this._opener,
    this._onBalance,
    this._onRewardLanded,
    this.deferredStart = false,
  }) : _phase = deferredStart
           ? ChestOpenPhase.preEngagement
           : ChestOpenPhase.loading;

  final ChestItem chest;
  final Future<ChestOpenResult?> Function(String chestId) _opener;
  final void Function(int newBalance)? _onBalance;

  /// Fired the moment the open call lands, NOT when the reward
  /// screen is reached. By then the server has already granted
  /// everything this chest pays — the gems, and a free level,
  /// double-gems token or streak freeze if it rolled one — so the
  /// local state has to catch up right here. Swiping the app away
  /// mid-flow then costs nothing (Tyson, Dec 23 2026).
  final void Function(ChestOpenResult result)? _onRewardLanded;

  /// Deferred start (auto-present path only): the open call is
  /// gated on the user's first chance tap — see [engage]. The
  /// manual inbox path leaves this false and opens on entry,
  /// exactly as before.
  final bool deferredStart;

  ChestOpenPhase _phase;
  ChestOpenResult? _result;
  int _tapsUsed = 0;
  bool _fetching = false;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  ChestOpenPhase get phase => _phase;
  ChestOpenResult? get result => _result;
  int get tapsUsed => _tapsUsed;
  int get chancesLeft => 3 - _tapsUsed;

  /// The rarity the reel shows right now. The roll was decided when
  /// the chest dropped; the taps only reveal it, one step at a time
  /// (the server sends the step after each tap).
  ChestRarity get displayRarity {
    final r = _result;
    if (r == null) return ChestRarity.common;
    return r.rarityAfter(_tapsUsed);
  }

  /// The chest the roll landed on, once the script is in: before
  /// that the art shows the chest the inbox already named.
  ChestKind get displayKind => _result?.finalKind ?? chest.kind;

  /// Balance the reward counter ticks FROM (the server balance
  /// before this chest's grant).
  int? get balanceBefore =>
      _result == null ? null : _result!.newBalance - _result!.gemsGranted;

  /// Entry: fire the one idempotent open call and adopt the
  /// returned script. The gems land server-side in this call.
  /// Never fires in deferred mode — [engage] owns the call there,
  /// so an auto-presented flow the user closes unengaged has made
  /// NO open call.
  Future<void> start() async {
    if (deferredStart) return;
    if (_phase != ChestOpenPhase.loading || _result != null) return;
    await _fetchScript(spendFirstChance: false);
  }

  /// Deferred start only: the user's first chance tap. Fires the
  /// one idempotent open call; when the script lands, that tap
  /// spends chance #1 (the screen runs its orbit at that moment).
  /// Returns true when the script landed and the chance was
  /// spent. On failure the phase is [ChestOpenPhase.loadFailed]
  /// (Try again / Later, rulings #21–#23) and NO chance is spent —
  /// a retry replays the engagement.
  Future<bool> engage() async {
    if (_phase != ChestOpenPhase.preEngagement) return false;
    return _fetchScript(spendFirstChance: true);
  }

  /// The one open call, shared by entry, engagement and retry.
  /// [spendFirstChance] is the deferred engagement semantics: the
  /// tap that fired the call spends chance #1 when the script
  /// lands.
  Future<bool> _fetchScript({required bool spendFirstChance}) async {
    if (_fetching) return false;
    _fetching = true;
    _phase = ChestOpenPhase.loading;
    notifyListeners();
    ChestOpenResult? result;
    try {
      result = await _opener(chest.id);
    } catch (_) {
      result = null;
    } finally {
      _fetching = false;
    }
    if (result == null) {
      _phase = ChestOpenPhase.loadFailed;
      notifyListeners();
      return false;
    }
    _result = result;
    _onBalance?.call(result.newBalance);
    _onRewardLanded?.call(result);
    if (spendFirstChance) _tapsUsed = 1;
    _phase = ChestOpenPhase.chances;
    notifyListeners();
    return true;
  }

  /// Ruling #22: retry the same open call after a failure. Safe
  /// because the endpoint is idempotent — a lost response replays
  /// the recorded outcome, never a second grant. In deferred mode
  /// the retry IS the engagement: a success spends chance #1,
  /// exactly as the first tap would have.
  Future<void> retry() async {
    if (_phase != ChestOpenPhase.loadFailed) return;
    await _fetchScript(spendFirstChance: deferredStart);
  }

  /// One chance tap. Returns true when the tap spent a chance (the
  /// screen runs the ribbon orbit + rock impulse); the dot spends
  /// and any scripted upgrade applies at orbit start — i.e. here.
  bool tapChance() {
    if (_phase != ChestOpenPhase.chances || _tapsUsed >= 3) return false;
    _tapsUsed++;
    notifyListeners();
    return true;
  }

  /// After the final orbit + the fade/beat, show "Tap to open!".
  void completeChances() {
    if (_phase != ChestOpenPhase.chances || _tapsUsed < 3) return;
    _phase = ChestOpenPhase.readyToOpen;
    notifyListeners();
  }

  /// The open tap: only from [ChestOpenPhase.readyToOpen].
  bool beginOpen() {
    if (_phase != ChestOpenPhase.readyToOpen) return false;
    _phase = ChestOpenPhase.opening;
    notifyListeners();
    return true;
  }

  /// The open sequence finished; the reward card takes the stage.
  void showReveal() {
    if (_phase != ChestOpenPhase.opening) return;
    _phase = ChestOpenPhase.reveal;
    notifyListeners();
  }
}

/// Push the open flow for [chest]. [service] is injectable for
/// tests; production uses [ChestService.instance].
///
/// [opener] / [onBalance] are the dev-SIM seam (chest popup test,
/// Nov 26, 2026): when supplied they replace the production wiring
/// wholesale — the opener fabricates the script locally and the
/// balance sink updates ONLY the caller's in-memory simulated
/// balance. Production call sites pass NEITHER, and with both
/// absent the wiring is exactly the pre-seam behavior (opener:
/// the service's open call; onBalance: adopt the server balance
/// into the real gem balance).
///
/// [deferredStart] is the auto-present path's engagement gate
/// (ACCEPTANCE D2): the open call fires on the first chance tap
/// instead of on entry. The manual inbox path never sets it.
Future<void> showChestOpenFlow(
  BuildContext context, {
  required ChestItem chest,
  ChestService? service,
  Future<ChestOpenResult?> Function(String chestId)? opener,
  void Function(int newBalance)? onBalance,
  void Function(ChestOpenResult result)? onRewardLanded,
  bool deferredStart = false,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => ChestOpenScreen(
        chest: chest,
        service: service,
        opener: opener,
        onBalance: onBalance,
        onRewardLanded: onRewardLanded,
        deferredStart: deferredStart,
      ),
      fullscreenDialog: true,
    ),
  );
}

class ChestOpenScreen extends StatefulWidget {
  final ChestItem chest;
  final ChestService? service;

  /// Dev-SIM seam: see [showChestOpenFlow]. Null in production.
  final Future<ChestOpenResult?> Function(String chestId)? opener;
  final void Function(int newBalance)? onBalance;

  /// Test seam for the catch-up that runs when the open call
  /// lands; production syncs XP and the streak state.
  final void Function(ChestOpenResult result)? onRewardLanded;

  /// Auto-present engagement gate: see [showChestOpenFlow].
  final bool deferredStart;

  const ChestOpenScreen({
    super.key,
    required this.chest,
    this.service,
    this.opener,
    this.onBalance,
    this.onRewardLanded,
    this.deferredStart = false,
  });

  @override
  State<ChestOpenScreen> createState() => _ChestOpenScreenState();
}

/// Reel layout (Dec 19, 2026 redesign, option B "Reel"): positions
/// are fractions of an 844-tall stage and sizes scale with width
/// from a 390-wide design.
abstract final class _Reel {
  static const Color bg = Color(0xFF0A0A0B);
  static const Color txt2 = Color(0xFF9A9AA3);
  static const Color line = Color(0xFF26262C);
  static const Color purple = Color(0xFF7C6EFF);
  static const Color gemText = Color(0xFFB7A8FF);
  static const Color gold = Color(0xFFFFCD50);

  /// One reel spin per chance tap.
  static const Duration spin = Duration(milliseconds: 640);

  /// The open + reveal sequence length, in seconds.
  static const double seqSeconds = 2.4;

  /// When the reward takes the stage (gems have left the chest).
  static const double revealAt = 1.25;

  static const int flyingGems = 6;
}

class _ChestOpenScreenState extends State<ChestOpenScreen>
    with TickerProviderStateMixin {
  late final ChestOpenController _controller;

  /// Idle clock: drives the gentle sway, the glow breathing and
  /// the "Tap to open" pulse. 11.2s repeats seamlessly.
  late final AnimationController _clock;

  /// One reel spin + chest hop per chance tap.
  late final AnimationController _spin;

  /// Glow pulse when a spin lands on a higher tier.
  late final AnimationController _upPulse;

  /// Open + reveal sequence (hop, flip to gold, gems, reward).
  late final AnimationController _seq;

  /// Reel indices: word i in the strip shows rarity i % 6. The reel
  /// animates from [_reelFrom] to [_reelTo]; [_reelTo] always
  /// shows the controller's current rarity.
  double _reelFrom = 0;
  int _reelTo = 0;

  /// The rarity the reel has landed on (the glow and "Worth" line
  /// follow the reel, not the script).
  ChestRarity _landedRarity = ChestRarity.common;

  /// Deferred start: an engagement tap's open call is in flight
  /// (further stage taps are ignored until the script lands).
  bool _engaging = false;

  /// Taps spent that have already been turned into a spin.
  int _spunTaps = 0;

  @override
  void initState() {
    super.initState();
    _controller = ChestOpenController(
      chest: widget.chest,
      // Seam resolution: an injected opener wins outright (the
      // production service is never even resolved on that path);
      // with no injection this is the pre-seam wiring, unchanged.
      opener:
          widget.opener ?? (widget.service ?? ChestService.instance).openChest,
      onBalance:
          widget.onBalance ?? (b) => GemService.instance.adoptServerBalance(b),
      onRewardLanded: widget.onRewardLanded ?? _adoptReward,
      deferredStart: widget.deferredStart,
    )..addListener(_onPhase);
    _reelTo = _reelCycle; // the reel starts on common
    _reelFrom = _reelTo.toDouble();
    _clock = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 11200),
    )..repeat();
    _spin = AnimationController(vsync: this, duration: _Reel.spin)
      ..addStatusListener((s) {
        if (s == AnimationStatus.completed) _land();
      });
    _upPulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _seq = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: (_Reel.seqSeconds * 1000).round()),
    );
    // Deferred start makes NO open call on entry: the first
    // chance tap engages (see _onStageTap). Manual entry opens
    // on entry, exactly as before.
    if (!widget.deferredStart) unawaited(_controller.start());
  }

  @override
  void dispose() {
    _controller.removeListener(_onPhase);
    _controller.dispose();
    _clock.dispose();
    _spin.dispose();
    _upPulse.dispose();
    _seq.dispose();
    super.dispose();
  }

  double get _reelIndex =>
      _reelFrom + (_reelTo - _reelFrom) * _easeOut(_spin.value);

  /// One full turn of the strip.
  static int get _reelCycle => ChestRarity.values.length;

  ChestRarity get _reelTargetRarity =>
      ChestRarity.values[_reelTo % _reelCycle];

  /// The spin finished: the glow and "Worth" line adopt the rarity
  /// the reel landed on, with a pulse when it went up.
  void _land() {
    final target = _reelTargetRarity;
    if (target.index > _landedRarity.index) {
      unawaited(_upPulse.forward(from: 0));
    }
    _landedRarity = target;
  }

  /// Start one spin toward the controller's current tier. A tap
  /// during a spin lands the running one at once and spins again,
  /// so no tap is ever swallowed.
  void _startSpin() {
    if (_spin.isAnimating) {
      _reelFrom = _reelIndex;
      _land();
    } else {
      _reelFrom = _reelTo.toDouble();
    }
    final rarityIdx = _controller.displayRarity.index;
    var next = _reelTo + _reelCycle;
    while (next % _reelCycle != rarityIdx) {
      next++;
    }
    _reelTo = next;
    _spunTaps = _controller.tapsUsed;
    unawaited(_spin.forward(from: 0));
  }

  /// Catch the local state up with what the server just granted.
  /// Runs off the open call, so it has happened before the user
  /// can reach the reward screen — or leave without it.
  void _adoptReward(ChestOpenResult result) {
    // XP always: a chest can pay a free level, and the level the
    // Profile screen shows must not lag behind the grant.
    unawaited(XpService.instance.sync());
    // A streak freeze lands in the profile's purchased-freeze
    // column, which the server has already incremented. Mirror
    // that one step locally (clamped to 3 there as here), the way
    // a verified gem purchase does, so the freeze shows on every
    // surface now instead of after the next settle.
    if (result.reward == ChestReward.freeze) {
      final held = StreakStore.instance.state?.purchasedFreezes ?? 0;
      unawaited(StreakStore.instance.adoptPurchasedFreezes(held + 1));
    }
  }

  void _onPhase() {
    if (!mounted) return;
    if (_controller.phase == ChestOpenPhase.opening) {
      unawaited(_seq.forward(from: 0));
    }
    if (_controller.phase == ChestOpenPhase.chances &&
        _controller.tapsUsed == 1 &&
        _spunTaps == 0) {
      // Deferred start: the engagement tap (or its loadFailed
      // retry) just landed the script and spent chance #1 — spin
      // for that tap now. Fires exactly once.
      _startSpin();
    }
    setState(() {});
  }

  void _onStageTap() {
    switch (_controller.phase) {
      case ChestOpenPhase.preEngagement:
        // The engagement tap: fire the open call. When the script
        // lands the tap has spent chance #1 and _onPhase spins
        // for it. A failed call lands in loadFailed (no spin, no
        // spent chance).
        if (_engaging) return;
        _engaging = true;
        unawaited(() async {
          await _controller.engage();
          _engaging = false;
        }());
      case ChestOpenPhase.chances:
        // Mark the spin as ours before tapChance notifies, so
        // _onPhase doesn't spin for this tap a second time.
        _spunTaps = _controller.tapsUsed + 1;
        if (!_controller.tapChance()) {
          _spunTaps = _controller.tapsUsed;
          return;
        }
        _startSpin();
        if (_controller.tapsUsed >= 3) {
          // "Tap to open" appears once the last spin has landed.
          Future<void>.delayed(_Reel.spin, () {
            if (!mounted) return;
            _controller.completeChances();
          });
        }
      case ChestOpenPhase.readyToOpen:
        _controller.beginOpen();
      default:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    // Like the streak celebration, keep the chest takeover on stage
    // during Android back / predictive-back and edge-swipe gestures.
    // The explicit Close, Later and Continue buttons still pop it.
    return PopScope(
      canPop: false,
      child: Scaffold(
        // Ship marker (chest auto-present package): the deferred
        // (auto-presented) flow screen carries this key; the manual
        // inbox flow never does.
        key: widget.deferredStart ? const ValueKey('chest_auto_present') : null,
        backgroundColor: _Reel.bg,
        body: GestureDetector(
          key: const Key('chestOpenStage'),
          behavior: HitTestBehavior.opaque,
          onTap: _onStageTap,
          child: AnimatedBuilder(
            animation: Listenable.merge([_clock, _spin, _upPulse, _seq]),
            builder: (context, _) => _buildStage(context),
          ),
        ),
      ),
    );
  }

  Widget _buildStage(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final w = size.width;
    final h = size.height;
    final s = w / 390;
    double y(double designY) => h * designY / 844;
    final phase = _controller.phase;
    final o = _seq.value * _Reel.seqSeconds;
    final opening =
        phase == ChestOpenPhase.opening || phase == ChestOpenPhase.reveal;
    if (phase == ChestOpenPhase.opening && o >= _Reel.revealAt) {
      // Hand the phase over once the gems are out (post-frame
      // safe: the controller guards on phase).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _controller.showReveal();
      });
    }
    final uiFade = opening ? 1 - _ph(o, 0, 0.26) : 1.0;
    final chestTop = y(320);
    final chestW = 210 * s;
    final chestCx = w / 2;
    final chestCy = chestTop + chestW * 0.5;

    return Stack(
      fit: StackFit.expand,
      children: [
        ..._buildChest(w, h, s, chestTop, chestW, o, opening),
        if (opening) ..._buildFlyingGems(s, chestCx, chestCy, y(238), o),

        // ── Reel + "Worth N gems" ────────────────────────────
        Positioned(
          left: 0,
          right: 0,
          top: y(150),
          child: Opacity(
            opacity: uiFade,
            child: Center(child: _buildReel(s)),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: y(150) + 72 * s,
          child: Opacity(
            opacity: uiFade,
            child: Text(
              _worthLine(),
              key: const Key('chestWorth'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15 * s, color: _Reel.txt2),
            ),
          ),
        ),

        // ── Chances: three segments + prompt ─────────────────
        if (phase == ChestOpenPhase.loadFailed)
          _buildLoadFailed(w, h, s)
        else if (!opening) ...[
          Positioned(
            left: 0,
            right: 0,
            top: y(590),
            child: Center(child: _buildSegments(s)),
          ),
          _buildPrompt(s, y(614)),
        ],

        // ── Reward ───────────────────────────────────────────
        if (opening) ..._buildReward(w, s, y, o),

        // ── Abandon affordance (pre-open phases only). The gems
        // are already granted server-side once the script loads,
        // so leaving early never loses them. In the pre-engagement
        // phase no open call has been made at all: closing files
        // the chest to the inbox unopened.
        if (!opening)
          Positioned(
            left: 8,
            top: MediaQuery.paddingOf(context).top + 4,
            child: IconButton(
              key: const Key('chestOpenClose'),
              icon: const Icon(Icons.close, color: Colors.white70),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),
      ],
    );
  }

  Widget _buildReel(double s) {
    final wordH = 60 * s;
    return Container(
      width: 230 * s,
      height: wordH,
      decoration: BoxDecoration(
        color: const Color(0xFF111115),
        borderRadius: BorderRadius.circular(16 * s),
        border: Border.all(color: _Reel.line, width: 1.5),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16 * s),
        child: ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0x00000000),
              Color(0xFF000000),
              Color(0xFF000000),
              Color(0x00000000),
            ],
            stops: [0, 0.28, 0.72, 1],
          ).createShader(r),
          child: OverflowBox(
            alignment: Alignment.topCenter,
            maxHeight: double.infinity,
            child: Transform.translate(
              offset: Offset(0, -wordH * _reelIndex),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // _reelTo advances by at least one full cycle per tap.
                  // Keep the entire active spin and one following word;
                  // the controller admits at most three taps.
                  for (var i = 0; i <= _reelTo + 1; i++)
                    SizedBox(
                      height: wordH,
                      child: Center(
                        child: Text(
                          ChestRarity.values[i % _reelCycle].stageLabel,
                          // The word the reel lands on carries the
                          // stage label key: it always names the
                          // controller's current rarity.
                          key: i == _reelTo
                              ? const Key('chestTierLabel')
                              : null,
                          style: TextStyle(
                            fontSize: 30 * s,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 1,
                            color: ChestRarityColors.of(
                              ChestRarity.values[i % _reelCycle],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The line under the reel. Mythic and legendary pay no gems at
  /// all, so naming a number there would be a lie — they name what
  /// they actually pay instead.
  String _worthLine() {
    final reward = _controller.result?.reward;
    if (_landedRarity.payout == 0 && reward != null) return reward.label;
    return ChestCopy.worth(_landedRarity.payout);
  }

  List<Widget> _buildChest(
    double w,
    double h,
    double s,
    double top,
    double chestW,
    double o,
    bool opening,
  ) {
    final t = _clock.value * 11.2;
    final k = _spin.value;
    var dy = 0.0;
    var sx = 1.0;
    var sy = 1.0;
    if (_spin.isAnimating || (k > 0 && k < 1)) {
      // Hop with the spin, land with it.
      dy = -46 * s * math.sin(math.pi * math.min(1.0, k * 1.15));
      final lk = _ph(k, 0.85, 1);
      sx += 0.08 * _bump(lk);
      sy -= 0.12 * _bump(lk);
    }
    // Open (Tyson's pick, Dec 22 2026 — option C of three): the
    // chest squashes, pops, and the LID BREAKS INTO TWO HALVES that
    // tumble out while light fans from the mouth. It no longer flips
    // to a gold sprite; the burst is the payoff instead.
    var gold = false;
    var fade = 1.0;
    var burst = 0.0;
    if (opening) {
      // Anticipation first: the squash is what makes the pop land.
      final ak = _ph(o, 0, 0.22);
      final pk = _ph(o, 0.22, 0.44);
      sy -= 0.09 * math.sin(ak * math.pi * 0.5);
      sx += 0.07 * math.sin(ak * math.pi * 0.5);
      sy += 0.14 * _bump(pk);
      sx -= 0.06 * _bump(pk);
      final hk = _ph(o, 0.18, 0.70);
      dy =
          6 * s * math.sin(ak * math.pi * 0.5) -
          86 * s * math.sin(math.pi * hk);
      burst = _ph(o, 0.18, 1.10);
      gold = _landedRarity.index >= ChestRarity.epic.index;
      fade = 1 - _ph(o, 0.90, 1.15);
    }
    final sway = 1.0 * math.sin(2 * math.pi * t / 1.4) * math.pi / 180;
    final kind = _controller.displayKind;
    final glowColor = gold ? _Reel.gold : ChestRarityColors.of(_landedRarity);
    final glowK =
        (0.32 +
            0.05 * math.sin(2 * math.pi * t / 3.2) +
            0.9 * _bump(_upPulse.value) +
            // The burst's own rays now carry light, so the halo
            // boost is smaller than it was for the gold flip.
            (opening ? 0.45 * _ph(o, 0.5, 0.8) : 0)) *
        fade;
    final cx = w / 2;
    final cy = top + chestW * 0.55;
    return [
      Positioned(
        left: cx - 150 * s,
        top: cy - 150 * s,
        width: 300 * s,
        height: 300 * s,
        child: Opacity(
          opacity: glowK.clamp(0.0, 1.0),
          child: DecoratedBox(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [glowColor, glowColor.withValues(alpha: 0)],
              ),
            ),
          ),
        ),
      ),
      // Floor shadow: shrinks as the chest leaves the ground.
      Positioned(
        left: cx - 100 * s,
        top: top + chestW - 113 * s,
        width: 200 * s,
        height: 200 * s,
        child: Opacity(
          opacity: (fade * (1 - math.min(0.6, -dy / (120 * s)))).clamp(
            0.0,
            1.0,
          ),
          child: Transform.scale(
            scaleY: 0.13,
            child: const DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [Color(0xE6000000), Color(0x00000000)],
                ),
              ),
            ),
          ),
        ),
      ),
      Positioned(
        // The art box is wider and taller than the chest so the lid
        // halves and the rays have room; the chest still sits where
        // the sprite used to, on the box's bottom edge.
        left: cx - chestW * ChestArt.widthFactor / 2,
        top: top + dy - chestW * (ChestArt.heightFactor - 230 / 240),
        width: chestW * ChestArt.widthFactor,
        height: chestW * ChestArt.heightFactor,
        child: Opacity(
          opacity: fade,
          child: Transform.rotate(
            angle: sway * 0.6,
            alignment: Alignment.bottomCenter,
            child: Transform(
              alignment: Alignment.bottomCenter,
              transform: Matrix4.diagonal3Values(sx, sy, 1),
              child: ChestArt(
                // The art is the CHEST you rolled, not the rarity:
                // one drawing, recoloured per chest with its own
                // emblem (founder, Dec 22, 2026).
                key: Key('chestSprite_${kind.name}'),
                palette: paletteForChest(kind),
                emblem: emblemForChest(kind),
                chestWidth: chestW,
                burst: burst,
              ),
            ),
          ),
        ),
      ),
    ];
  }

  Widget _buildSegments(double s) {
    final used = _controller.tapsUsed;
    final lastLanded = used >= 3 && !_spin.isAnimating;
    return Opacity(
      opacity: lastLanded ? 0 : 1,
      child: SizedBox(
        width: 180 * s,
        child: Row(
          children: [
            for (var i = 0; i < 3; i++) ...[
              if (i > 0) SizedBox(width: 6 * s),
              Expanded(
                child: ClipRRect(
                  key: Key('chestDot$i'),
                  borderRadius: BorderRadius.circular(3 * s),
                  child: SizedBox(
                    height: 6 * s,
                    child: Stack(
                      children: [
                        const Positioned.fill(
                          child: ColoredBox(color: Color(0xFF23232A)),
                        ),
                        FractionallySizedBox(
                          heightFactor: 1,
                          alignment: Alignment.centerLeft,
                          widthFactor: i < used - 1
                              ? 1
                              : i == used - 1
                              ? _ph(_spin.value, 0, 0.4)
                              : 0,
                          child: const ColoredBox(color: Colors.white),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildPrompt(double s, double top) {
    final phase = _controller.phase;
    String? text;
    Key? key;
    var opacity = 1.0;
    if (phase == ChestOpenPhase.readyToOpen) {
      text = ChestCopy.tapToOpen;
      key = const Key('chestTapToOpen');
      opacity = 0.75 + 0.25 * math.sin(_clock.value * 11.2 * 2 * math.pi / 1.4);
    } else if ((phase == ChestOpenPhase.chances ||
            phase == ChestOpenPhase.preEngagement ||
            phase == ChestOpenPhase.loading) &&
        _controller.chancesLeft > 0) {
      text = _controller.chancesLeft == 1
          ? ChestCopy.oneChanceLeft
          : ChestCopy.tapTap;
      key = const Key('chestChancePrompt');
    }
    if (text == null) {
      return const Positioned(left: 0, top: 0, child: SizedBox.shrink());
    }
    return Positioned(
      left: 0,
      right: 0,
      top: top,
      child: Opacity(
        opacity: opacity,
        child: Text(
          text,
          key: key,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: 17 * s,
            fontWeight: FontWeight.w900,
            color: Colors.white,
          ),
        ),
      ),
    );
  }

  Widget _buildLoadFailed(double w, double h, double s) {
    // Ruling #21–#23: ruled message, retry the same open call, or
    // leave (the chest stays in the inbox either way).
    return Positioned(
      left: 0,
      right: 0,
      top: h * 590 / 844,
      child: Column(
        children: [
          Text(
            ChestCopy.openError,
            key: const Key('chestOpenFailed'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 17 * s,
              fontWeight: FontWeight.w900,
              color: Colors.white,
            ),
          ),
          SizedBox(height: 14 * s),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              TextButton(
                key: const Key('chestOpenLater'),
                onPressed: () => Navigator.of(context).pop(),
                child: const Text(
                  ChestCopy.openLater,
                  style: TextStyle(color: Colors.white70),
                ),
              ),
              const SizedBox(width: 16),
              FilledButton(
                key: const Key('chestOpenRetry'),
                onPressed: () => unawaited(_controller.retry()),
                style: FilledButton.styleFrom(backgroundColor: _Reel.purple),
                child: const Text(ChestCopy.openRetry),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── Open: gems fly out of the chest and gather into one ─────

  static const double _gemStart = 0.95;
  static const double _gemStagger = 0.06;
  static const double _gemFlight = 0.52;

  List<Widget> _buildFlyingGems(
    double s,
    double cx,
    double cy,
    double targetY,
    double o,
  ) {
    final out = <Widget>[];
    final size = 30 * s;
    for (var i = 0; i < _Reel.flyingGems; i++) {
      final k = _ph(
        o,
        _gemStart + i * _gemStagger,
        _gemStart + i * _gemStagger + _gemFlight,
      );
      if (k <= 0 || k >= 1) continue;
      final a = (-150 + i * 24) * math.pi / 180;
      final mx = cx + math.cos(a) * 130 * s;
      final my = cy + math.sin(a) * 130 * s;
      final q = _easeInOut(k);
      final x = (1 - q) * (1 - q) * cx + 2 * (1 - q) * q * mx + q * q * cx;
      final yy =
          (1 - q) * (1 - q) * cy + 2 * (1 - q) * q * my + q * q * targetY;
      final opacity = (math.min(1.0, k * 4) * (1 - _ph(k, 0.85, 1))).clamp(
        0.0,
        1.0,
      );
      out.add(
        Positioned(
          left: x - size / 2,
          top: yy - size / 2,
          width: size,
          height: size,
          child: Opacity(
            opacity: opacity,
            child: Transform.rotate(
              angle: (1 - q) * (i.isOdd ? 0.7 : -0.7),
              child: Transform.scale(
                scale: 1 - 0.3 * q,
                child: Image.asset(GemCopy.iconAsset),
              ),
            ),
          ),
        ),
      );
    }
    return out;
  }

  List<Widget> _buildReward(
    double w,
    double s,
    double Function(double) y,
    double o,
  ) {
    final result = _controller.result;
    if (result == null) return const [];
    var merge = 0.0;
    for (var i = 0; i < _Reel.flyingGems; i++) {
      final land = _gemStart + i * _gemStagger + _gemFlight * 0.87;
      merge += 0.08 * _bump(_ph(o, land, land + 0.17));
    }
    final gk = _ph(o, 1.25, 1.65);
    final gemScale =
        math.max(gk > 0 ? _easeOutBack(gk, 1.7) : 0.0, merge * 3) + merge;
    final gemOpacity = (gk * 2.5 + merge * 4).clamp(0.0, 1.0);
    final rollK = _ph(o, 1.5, 2.1);
    final before = _controller.balanceBefore ?? result.newBalance;
    final shownBalance =
        before + (result.gemsGranted * _easeOut(_ph(o, 1.95, 2.3))).round();
    final bigGem = 96 * s;
    return [
      Positioned(
        left: w / 2 - bigGem / 2,
        top: y(190),
        width: bigGem,
        height: bigGem,
        child: Opacity(
          opacity: gemOpacity,
          child: Transform.scale(
            scale: gemScale,
            child: Image.asset(
              GemCopy.iconAsset,
              key: const Key('chestRewardGem'),
            ),
          ),
        ),
      ),
      Positioned(
        left: 0,
        right: 0,
        top: y(312),
        child: Opacity(
          opacity: _ph(o, 1.5, 1.6),
          child: Center(
            child: Semantics(
              label:
                  '${ChestCopy.plusGems(result.gemsGranted)} '
                  '${ChestCopy.gemsLabel}',
              child: ExcludeSemantics(
                child: rollK >= 1
                    ? Text(
                        ChestCopy.plusGems(result.gemsGranted),
                        key: const Key('chestPlusGems'),
                        style: _bigNumberStyle(s),
                      )
                    : _Odometer(
                        value: result.gemsGranted,
                        progress: rollK,
                        style: _bigNumberStyle(s),
                        digitHeight: 64 * s,
                      ),
              ),
            ),
          ),
        ),
      ),
      Positioned(
        left: 0,
        right: 0,
        top: y(312) + 72 * s,
        child: Opacity(
          opacity: _ph(o, 1.6, 1.85),
          child: Text(
            ChestCopy.gemsLabel,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 18 * s,
              fontWeight: FontWeight.w700,
              color: _Reel.gemText,
            ),
          ),
        ),
      ),
      Positioned(
        left: w * 0.06,
        right: w * 0.06,
        top: y(640),
        child: Opacity(
          opacity: _ph(o, 1.8, 2.05),
          child: Column(
            children: [
              Text(
                ChestCopy.rewardCaption,
                key: const Key('chestRewardCaption'),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16 * s,
                  fontWeight: FontWeight.w700,
                  color: const Color(0xFFD2D2DA),
                ),
              ),
              // The chests that pay something other than gems say so
              // here, under the caption, rather than leaving the
              // screen showing a +0.
              if (result.reward != null) ...[
                SizedBox(height: 8 * s),
                Text(
                  result.reward!.label,
                  key: const Key('chestRewardExtra'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15 * s,
                    fontWeight: FontWeight.w800,
                    color: ChestRarityColors.of(
                      result.rarity ?? ChestRarity.common,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      Positioned(
        left: 0,
        right: 0,
        top: y(684),
        child: Opacity(
          opacity: _ph(o, 1.95, 2.2),
          child: Center(
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: 16 * s,
                vertical: 8 * s,
              ),
              decoration: BoxDecoration(
                color: const Color(0xFF16161B),
                borderRadius: BorderRadius.circular(99),
                border: Border.all(color: _Reel.line),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Image.asset(GemCopy.iconAsset, height: 16 * s),
                  SizedBox(width: 6 * s),
                  Text(
                    '$shownBalance',
                    key: const Key('chestRewardBalance'),
                    style: _pillStyle(s),
                  ),
                  Text(' ${ChestCopy.gemsLabel}', style: _pillStyle(s)),
                ],
              ),
            ),
          ),
        ),
      ),
      Positioned(
        left: 22 * s,
        right: 22 * s,
        bottom: 30 * s + MediaQuery.paddingOf(context).bottom,
        height: 58 * s,
        child: Opacity(
          opacity: _ph(o, 2.0, 2.3),
          child: Transform.translate(
            offset: Offset(0, 20 * s * (1 - _easeOut(_ph(o, 2.0, 2.3)))),
            child: FilledButton(
              key: const Key('chestContinue'),
              onPressed: () => Navigator.of(context).pop(),
              style: FilledButton.styleFrom(
                backgroundColor: _Reel.purple,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16 * s),
                ),
              ),
              child: Text(
                ChestCopy.continueLabel,
                style: TextStyle(
                  fontSize: 19 * s,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.5,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  static TextStyle _bigNumberStyle(double s) => TextStyle(
    fontSize: 64 * s,
    height: 1,
    fontWeight: FontWeight.w900,
    letterSpacing: -2,
    fontFeatures: const [FontFeature.tabularFigures()],
    color: Colors.white,
  );

  static TextStyle _pillStyle(double s) => TextStyle(
    fontSize: 15 * s,
    fontWeight: FontWeight.w700,
    color: _Reel.gemText,
  );

  static double _ph(double t, double a, double b) =>
      ((t - a) / (b - a)).clamp(0.0, 1.0);
  static double _bump(double x) =>
      (x <= 0 || x >= 1) ? 0 : math.sin(math.pi * x);
  static double _easeOut(double t) {
    t = t.clamp(0.0, 1.0);
    return 1 - math.pow(1 - t, 3).toDouble();
  }

  static double _easeInOut(double t) {
    t = t.clamp(0.0, 1.0);
    return t < 0.5 ? 4 * t * t * t : 1 - math.pow(-2 * t + 2, 3).toDouble() / 2;
  }

  static double _easeOutBack(double t, double s) {
    t = t.clamp(0.0, 1.0);
    return 1 +
        (s + 1) * math.pow(t - 1, 3).toDouble() +
        s * math.pow(t - 1, 2).toDouble();
  }
}

/// "+25" rolled in like an odometer: each digit spins through one
/// full loop and lands, the later digits a beat behind.
class _Odometer extends StatelessWidget {
  final int value;
  final double progress;
  final TextStyle style;
  final double digitHeight;

  const _Odometer({
    required this.value,
    required this.progress,
    required this.style,
    required this.digitHeight,
  });

  @override
  Widget build(BuildContext context) {
    final digits = '$value'.split('').map(int.parse).toList();
    final digitW = (TextPainter(
      text: TextSpan(text: '0', style: style),
      textDirection: TextDirection.ltr,
    )..layout()).width;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('+', style: style),
        for (var i = 0; i < digits.length; i++)
          ClipRect(
            child: SizedBox(
              width: digitW,
              height: digitHeight,
              child: OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: double.infinity,
                child: Transform.translate(
                  offset: Offset(
                    0,
                    -digitHeight *
                        (10 + digits[i]) *
                        _ease(
                          (progress * (1 + i * 0.25) - i * 0.25).clamp(
                            0.0,
                            1.0,
                          ),
                        ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (var n = 0; n <= 19; n++)
                        SizedBox(
                          height: digitHeight,
                          child: Text('${n % 10}', style: style),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  static double _ease(double t) => 1 - math.pow(1 - t, 3).toDouble();
}
