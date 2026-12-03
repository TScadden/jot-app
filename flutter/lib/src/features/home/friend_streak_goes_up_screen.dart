import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/streak_engine.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/home/streak_screen.dart';
import 'package:tabs_lab/src/theme/slide_page_route.dart';

/// The outcome of one nudge POST, mapped from the status-aware
/// result per ACCEPTANCE D5: sent (200 success or 409 cap),
/// refetch (PREMISE_FAILED or 404/403 — the rows are stale), or
/// failure (anything else — the button returns to ready).
enum NudgeOutcome { sent, refetch, failure }

typedef NudgeSender = Future<NudgeOutcome> Function(String pairId);

/// Maps a status-aware nudge result to its [NudgeOutcome] (D5,
/// binding literals).
NudgeOutcome nudgeOutcomeFor(int? statusCode, Map<String, dynamic>? body) {
  if (statusCode == 200 && body?['success'] == true) {
    return NudgeOutcome.sent;
  }
  if (statusCode == 409) return NudgeOutcome.sent;
  if (statusCode == 200 &&
      body?['success'] == false &&
      body?['code'] == 'PREMISE_FAILED') {
    return NudgeOutcome.refetch;
  }
  if (statusCode == 404 || statusCode == 403) return NudgeOutcome.refetch;
  return NudgeOutcome.failure;
}

enum _NudgeState { ready, sending, sent }

/// The Friend Streak goes-up screen (Dec 3, 2026): presented
/// after the personal celebration when a completion lands, it
/// mirrors the FRIENDS tab's heading + card + pair rows exactly
/// (shared widgets in streak_screen.dart). Per pair, keyed on the
/// PARTNER flag (D3): partner finished today -> the full goes-up
/// row at the DTO count with the both-finished line; partner not
/// finished -> the gray row at the standing count with a Nudge
/// pill. While shown, an app-resume re-fetch flips gray rows live
/// (D8); an in-flight SENDING state survives a re-fetch.
class FriendStreakGoesUpScreen extends StatefulWidget {
  final FriendStreaksDto dto;
  final String dayKey;
  final String clientTabsDate;
  final Future<FriendStreaksDto?> Function()? refetch;
  final NudgeSender? nudgeSender;
  final TabsBackend? backend;

  const FriendStreakGoesUpScreen({
    super.key,
    required this.dto,
    required this.dayKey,
    required this.clientTabsDate,
    this.refetch,
    this.nudgeSender,
    this.backend,
  });

  static Future<void> show(
    BuildContext context, {
    required FriendStreaksDto dto,
    required String dayKey,
    required String clientTabsDate,
    Future<FriendStreaksDto?> Function()? refetch,
    NudgeSender? nudgeSender,
    TabsBackend? backend,
  }) async {
    if (!context.mounted) return;
    await Navigator.of(context).push(
      InPlacePageRoute<void>(
        builder: (_) => FriendStreakGoesUpScreen(
          dto: dto,
          dayKey: dayKey,
          clientTabsDate: clientTabsDate,
          refetch: refetch,
          nudgeSender: nudgeSender,
          backend: backend,
        ),
      ),
    );
  }

  @override
  State<FriendStreakGoesUpScreen> createState() =>
      FriendStreakGoesUpScreenState();
}

class FriendStreakGoesUpScreenState extends State<FriendStreakGoesUpScreen>
    with WidgetsBindingObserver {
  late FriendStreaksDto _dto;
  final Map<String, _NudgeState> _nudgeStates = {};

  TabsBackend get _backend => widget.backend ?? TabsBackend();

  @override
  void initState() {
    super.initState();
    _dto = widget.dto;
    _seedNudgeStates(_dto);
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _seedNudgeStates(FriendStreaksDto dto) {
    for (final pair in dto.pairs) {
      if (pair.viewerNudgedToday) {
        _nudgeStates[pair.pairId] = _NudgeState.sent;
      } else {
        _nudgeStates.putIfAbsent(pair.pairId, () => _NudgeState.ready);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(refetchNow());
    }
  }

  /// Re-fetch the rows (D8 live flip). An in-flight SENDING state
  /// survives: a pair whose nudge is still in flight keeps its
  /// sending state regardless of the (stale) fetched flags, and a
  /// locally-sent pair never regresses.
  Future<void> refetchNow() async {
    FriendStreaksDto? next;
    try {
      if (widget.refetch != null) {
        next = await widget.refetch!();
      } else {
        next = await _backend.fetchFriendStreaksOrNull(
          clientTabsDate: tabsDayStr(DateTime.now()),
        );
      }
    } catch (_) {
      return;
    }
    if (next == null || !mounted) return;
    final sending = <String>{
      for (final e in _nudgeStates.entries)
        if (e.value == _NudgeState.sending) e.key,
    };
    final sent = <String>{
      for (final e in _nudgeStates.entries)
        if (e.value == _NudgeState.sent) e.key,
    };
    setState(() {
      _dto = next!;
      _nudgeStates.clear();
      for (final pair in next.pairs) {
        if (sending.contains(pair.pairId)) {
          _nudgeStates[pair.pairId] = _NudgeState.sending;
        } else if (sent.contains(pair.pairId) || pair.viewerNudgedToday) {
          _nudgeStates[pair.pairId] = _NudgeState.sent;
        } else {
          _nudgeStates[pair.pairId] = _NudgeState.ready;
        }
      }
    });
  }

  Future<NudgeOutcome> _sendNudge(String pairId) async {
    if (widget.nudgeSender != null) return widget.nudgeSender!(pairId);
    final result = await _backend.nudgeFriendStreak(
      pairId,
      clientTabsDate: widget.clientTabsDate,
    );
    return nudgeOutcomeFor(result.statusCode, result.body);
  }

  Future<void> _tapNudge(FriendStreakPairDto pair) async {
    if (_nudgeStates[pair.pairId] != _NudgeState.ready) return;
    setState(() => _nudgeStates[pair.pairId] = _NudgeState.sending);
    NudgeOutcome outcome;
    try {
      outcome = await _sendNudge(pair.pairId);
    } catch (_) {
      outcome = NudgeOutcome.failure;
    }
    if (!mounted) return;
    switch (outcome) {
      case NudgeOutcome.sent:
        setState(() => _nudgeStates[pair.pairId] = _NudgeState.sent);
      case NudgeOutcome.failure:
        setState(() => _nudgeStates[pair.pairId] = _NudgeState.ready);
      case NudgeOutcome.refetch:
        // The premise moved under the tap: clear the sending
        // state and re-fetch — the row flips (or drops) from
        // fresh data instead of showing an error (D5).
        setState(() => _nudgeStates[pair.pairId] = _NudgeState.ready);
        await refetchNow();
    }
  }

  Widget _nudgePill(FriendStreakPairDto pair) {
    final state = _nudgeStates[pair.pairId] ?? _NudgeState.ready;
    if (state == _NudgeState.sent) {
      return Container(
        key: Key('friendStreakNudged-${pair.pairId}'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFF39434E), width: 1.2),
        ),
        child: const Text(
          FriendStreaksCopy.nudgeSent,
          style: TextStyle(
            fontFamily: 'Nunito',
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: Color(0xFF9A9AA3),
          ),
        ),
      );
    }
    final sending = state == _NudgeState.sending;
    return InkWell(
      key: Key('friendStreakNudge-${pair.pairId}'),
      onTap: sending ? null : () => unawaited(_tapNudge(pair)),
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFF7C6EFF), width: 1.2),
        ),
        child: Text(
          FriendStreaksCopy.nudgeButton,
          style: TextStyle(
            fontFamily: 'Nunito',
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: Color(0xFF7C6EFF).withValues(alpha: sending ? 0.45 : 1),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pairs = _dto.pairs.where((p) => p.status != 'ended').toList();
    final rows = <Widget>[
      for (final pair in pairs)
        if (pair.partnerFinishedToday)
          FriendStreakPairRow(
            pairId: pair.pairId,
            avatarId: pair.avatarId,
            nickname: pair.nickname,
            count: pair.count,
            statusLine: FriendStreaksCopy.statusBothDone,
            variant: pair.freezeKeptAlive
                ? FriendStreakRowVariant.fullBlue
                : FriendStreakRowVariant.full,
          )
        else
          FriendStreakPairRow(
            pairId: pair.pairId,
            avatarId: pair.avatarId,
            nickname: pair.nickname,
            count: pair.count,
            statusLine: FriendStreaksCopy.statusPartnerOpen,
            variant: FriendStreakRowVariant.gray,
            trailing: _nudgePill(pair),
          ),
    ];
    return Scaffold(
      backgroundColor: const Color(0xFF0A0A0B),
      body: SafeArea(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: IconButton(
                    key: const Key('friendStreakGoesUpClose'),
                    tooltip: 'Close',
                    icon: const Icon(
                      Icons.close,
                      size: 24,
                      color: Color(0xFFF0EEFF),
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ),
                const FriendStreakHeadingRow(showEditToggle: false),
                const SizedBox(height: 12),
                FriendStreakOutlinedCard(
                  key: const ValueKey('friendStreakGoesUp'),
                  radius: 16,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 6,
                  ),
                  child: Column(
                    children: [
                      for (var i = 0; i < rows.length; i++) ...[
                        if (i > 0)
                          const Divider(
                            height: 1,
                            thickness: 1,
                            indent: 11,
                            endIndent: 11,
                            color: Color(0xFF2A343C),
                          ),
                        rows[i],
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
