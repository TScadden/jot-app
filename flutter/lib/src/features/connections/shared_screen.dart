import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/labs_ai_integration_api.dart';
import 'package:tabs_lab/src/data/labs_api.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/connections/connect_ai_screen.dart';
import 'package:tabs_lab/src/features/tools/labs_mcp_people_section.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Shared Home (Shared Home package, Dec 6, 2026) — sharing's
/// dedicated home, reached from its own "Shared" entry on the
/// Connected Apps page (founder direction, Dec 6, 2026: its own
/// entry, NOT inside the AI Apps / Connect an AI area).
///
/// The screen shows who you're sharing with and the settings for
/// that sharing, in both directions, plus — only while the server
/// delegate flag is live — the Labs people section. EVERY piece
/// of state here is the same state the Connect an AI screen's
/// sharing sections read and write (the `data_shares` rows via
/// the same [TabsBackend] calls) and the same Labs grant state
/// (the EXISTING [LabsMcpPeopleSection] widget, embedded, under
/// the same ai-features flag condition the Labs screen uses).
/// Nothing here keeps a copy of a setting.
///
/// Differences from the Connect an AI surface, by design:
/// - The per-person category toggles are GROUPED (taxonomy v2):
///   a group header carries a bulk switch over its member keys
///   (the founder's "one Heart toggle covers everything
///   heart-related"), and expanding a group shows its member
///   toggles — the same flat keys the Connect an AI manage view
///   toggles, written through the same update call.
/// - There is NO client Premium gate on this screen. Creating a
///   share is Premium-enforced by the server (its refusal
///   surfaces through the existing error pattern); viewing and
///   revoking existing shares is a privacy control and is never
///   paywalled here.
/// - No recipient-side remove on accepted incoming shares —
///   parity with the shipped Connect an AI surface, which
///   surfaces none because it has no signed copy (Juno flag 8
///   in the original sharing package). The server path exists;
///   a future Juno pass can sign it.
///
/// All sharing copy is Juno's signed text ([ShareCopy] for the
/// flows carried over, [SharedCopy] for this screen's own
/// strings, build-shared-home/JUNO-RULING.md).
class SharedScreen extends StatefulWidget {
  final TabsBackend? backend;
  final LabsApi? labsApi;

  const SharedScreen({super.key, this.backend, this.labsApi});

  @override
  State<SharedScreen> createState() => _SharedScreenState();
}

class _SharedScreenState extends State<SharedScreen> {
  late final TabsBackend _backend;
  late final LabsApi _labsApi;

  // Null until the first shares load lands; a failed load sets
  // [_sharesLoadError] and NEVER renders an empty-state claim
  // (the ConnectAiScreen discipline).
  List<FriendDto>? _friends;
  List<DataShareDto>? _outgoing;
  List<DataShareDto>? _incoming;
  List<ShareLastReadDto>? _lastReads;
  bool _sharesLoaded = false;
  String? _sharesLoadError;

  /// Labs people section gate (SPEC §3c): renders ONLY when GET
  /// /api/labs/ai-features reports `mcp_delegates: true` — with
  /// the server flag off the delegate surface stays dark.
  /// aiFeatures() is fail-closed, so an unreadable response
  /// leaves it hidden.
  bool _mcpDelegates = false;

  /// The friend whose category step is open in the picker, and
  /// its working toggle set (Juno §a2: everything starts off).
  String? _pickerFriendId;
  final Set<String> _pickerCategories = {};

  /// Per-share working category sets for the manage view,
  /// seeded from the share row when its manage view opens.
  final Map<String, Set<String>> _manageCategories = {};
  final Set<String> _manageOpen = {};

  /// Expanded category groups, keyed 'shareId|groupLabel'.
  final Set<String> _groupsOpen = {};

  /// Share/friend ids with a write in flight.
  final Set<String> _shareBusy = {};
  bool _sending = false;

  /// Friends the user declined an offer from this session —
  /// Juno §b2's declined line renders for them until refresh.
  final Set<String> _declinedThisSession = {};

  @override
  void initState() {
    super.initState();
    _backend = widget.backend ?? TabsBackend();
    _labsApi = widget.labsApi ?? LabsApi(backend: _backend);
    _load();
  }

  Future<void> _load() async {
    await Future.wait([_loadShares(), _loadFeatures()]);
  }

  Future<void> _loadFeatures() async {
    final features = await _labsApi.aiFeatures();
    if (!mounted) return;
    setState(() => _mcpDelegates = features.mcpDelegates);
  }

  /// Loads every sharing input. Any failure fails closed with
  /// the honest error line (never an empty-state claim); partial
  /// successes are kept so a retry only needs the rest. (Same
  /// loader discipline as ConnectAiScreen.)
  Future<void> _loadShares() async {
    List<FriendDto>? friends;
    var friendsFailed = false;
    try {
      friends = await _backend.fetchFriendsList();
    } catch (_) {
      friendsFailed = true;
    }
    List<DataShareDto>? outgoing;
    List<DataShareDto>? incoming;
    List<ShareLastReadDto>? lastReads;
    try {
      outgoing = await _backend.fetchOutgoingShares();
    } catch (_) {
      outgoing = null;
    }
    try {
      incoming = await _backend.fetchIncomingShares();
    } catch (_) {
      incoming = null;
    }
    try {
      lastReads = await _backend.fetchShareLastReads();
    } catch (_) {
      lastReads = null;
    }
    if (!mounted) return;
    setState(() {
      if (!friendsFailed && friends != null) _friends = friends;
      if (outgoing != null) _outgoing = outgoing;
      if (incoming != null) _incoming = incoming;
      if (lastReads != null) _lastReads = lastReads;
      final failed = friendsFailed ||
          outgoing == null ||
          incoming == null ||
          lastReads == null;
      _sharesLoaded = !failed &&
          _friends != null &&
          _outgoing != null &&
          _incoming != null &&
          _lastReads != null;
      _sharesLoadError = _sharesLoaded ? null : ShareCopy.sharesLoadError;
    });
  }

  /// The screen's snackbar-only ERRORS route through here — 8s
  /// on screen plus a close icon (the ConnectAiScreen pattern).
  void _showErrorSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 8),
        showCloseIcon: true,
      ),
    );
  }

  void _shareErrorSnack() {
    _showErrorSnack(ShareCopy.shareActionError);
  }

  Future<void> _sendShare() async {
    final friendId = _pickerFriendId;
    if (friendId == null || _sending) return;
    if (_pickerCategories.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(ShareCopy.nothingSelected)),
      );
      return;
    }
    setState(() => _sending = true);
    DataShareDto? created;
    try {
      created = await _backend.createDataShare(
          friendId, _orderedKeys(_pickerCategories));
    } catch (_) {
      created = null;
    }
    if (!mounted) return;
    setState(() => _sending = false);
    if (created == null) {
      _shareErrorSnack();
      return;
    }
    // The create answer carries flat ids only; re-fetch so the
    // pending row renders with the friend's name.
    await _loadShares();
    if (!mounted) return;
    setState(() {
      _pickerFriendId = null;
      _pickerCategories.clear();
    });
  }

  Future<void> _cancelPending(DataShareDto share) async {
    // Juno §a5's Cancel request IS the sharer's revoke on a
    // pending share (the server's revoke covers pending).
    await _revokeShare(share);
  }

  Future<void> _confirmRevoke(DataShareDto share) async {
    final name = share.otherNickname;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text(
          ShareCopy.revokeConfirmTitle(name),
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          ShareCopy.revokeConfirmBody,
          style: TextStyle(color: NotelColors.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              ShareCopy.revokeCancelButton,
              style: TextStyle(color: NotelColors.textSecondary),
            ),
          ),
          TextButton(
            key: const ValueKey('confirm_stop_sharing'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              ShareCopy.revokeConfirmButton,
              style: TextStyle(color: NotelColors.error),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _revokeShare(share);
  }

  Future<void> _revokeShare(DataShareDto share) async {
    if (_shareBusy.contains(share.id)) return;
    setState(() => _shareBusy.add(share.id));
    var ok = false;
    try {
      ok = await _backend.revokeDataShare(share.id);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _shareBusy.remove(share.id);
      if (ok) {
        _outgoing = _outgoing
            ?.map((s) => s.id == share.id
                ? s.copyWith(status: 'revoked')
                : s)
            .toList();
        _manageOpen.remove(share.id);
      }
    });
    if (!ok) _shareErrorSnack();
  }

  /// One write path for member AND group toggles: the working
  /// set is committed optimistically and reverted on failure,
  /// exactly like ConnectAiScreen's category toggle. An empty
  /// result is refused locally (the server rejects it too —
  /// ending a share is Stop sharing, not an empty list).
  Future<void> _applyCategorySet(
      DataShareDto share, Set<String> next) async {
    if (next.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text(ShareCopy.nothingSelected)),
      );
      return;
    }
    final current =
        _manageCategories[share.id] ?? share.categories.toSet();
    setState(() => _manageCategories[share.id] = next);
    var ok = false;
    try {
      ok = await _backend.updateDataShareCategories(
          share.id, _orderedKeys(next));
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (ok) {
      setState(() {
        _outgoing = _outgoing
            ?.map((s) => s.id == share.id
                ? s.copyWith(categories: _orderedKeys(next))
                : s)
            .toList();
      });
    } else {
      setState(() => _manageCategories[share.id] = current);
      _shareErrorSnack();
    }
  }

  Future<void> _toggleMember(
      DataShareDto share, String key, bool on) async {
    final current = {
      ...(_manageCategories[share.id] ?? share.categories.toSet())
    };
    if (on) {
      current.add(key);
    } else {
      current.remove(key);
    }
    await _applyCategorySet(share, current);
  }

  /// The group (bulk) toggle: ON adds every member key, OFF
  /// removes every member key. A mixed group reads as OFF on
  /// the switch, so the first tap turns the whole group on —
  /// the member rows below always show the true per-key state.
  Future<void> _toggleGroup(
      DataShareDto share, ShareCategoryGroup group, bool on) async {
    final current = {
      ...(_manageCategories[share.id] ?? share.categories.toSet())
    };
    if (on) {
      current.addAll(group.memberKeys);
    } else {
      current.removeAll(group.memberKeys);
    }
    await _applyCategorySet(share, current);
  }

  Future<void> _respondIncoming(DataShareDto share, bool accept) async {
    if (_shareBusy.contains(share.id)) return;
    setState(() => _shareBusy.add(share.id));
    var ok = false;
    try {
      ok = accept
          ? await _backend.acceptDataShare(share.id)
          : await _backend.declineDataShare(share.id);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _shareBusy.remove(share.id);
      if (ok) {
        _incoming = _incoming
            ?.map((s) => s.id == share.id
                ? s.copyWith(
                    status: accept ? 'accepted' : 'declined',
                    respondedAt: accept ? DateTime.now() : s.respondedAt)
                : s)
            .toList();
        if (!accept) _declinedThisSession.add(share.id);
      }
    });
    if (!ok) _shareErrorSnack();
  }

  /// Recipient-side Remove (sharing-audit-fixes (a)): confirm,
  /// then end the accepted incoming share. On success the row
  /// flips to 'revoked' locally and leaves the active list.
  Future<void> _confirmRemoveIncoming(DataShareDto share) async {
    final name = share.otherNickname;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: NotelColors.surface,
        title: Text(
          ShareCopy.removeIncomingConfirmTitle(name),
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontWeight: FontWeight.bold,
          ),
        ),
        content: Text(
          ShareCopy.removeIncomingConfirmBody(name),
          style: TextStyle(color: NotelColors.textPrimary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(
              ShareCopy.revokeCancelButton,
              style: TextStyle(color: NotelColors.textSecondary),
            ),
          ),
          TextButton(
            key: const ValueKey('confirm_remove_incoming'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(
              ShareCopy.removeIncomingConfirmButton,
              style: TextStyle(color: NotelColors.error),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _removeIncoming(share);
  }

  Future<void> _removeIncoming(DataShareDto share) async {
    if (_shareBusy.contains(share.id)) return;
    setState(() => _shareBusy.add(share.id));
    var ok = false;
    try {
      ok = await _backend.removeIncomingDataShare(share.id);
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _shareBusy.remove(share.id);
      if (ok) {
        _incoming = _incoming
            ?.map((s) =>
                s.id == share.id ? s.copyWith(status: 'revoked') : s)
            .toList();
      }
    });
    if (!ok) _shareErrorSnack();
  }

  static List<String> _orderedKeys(Set<String> keys) {
    final list = keys.toList();
    list.sort((a, b) => dataShareCategoryKeys
        .indexOf(a)
        .compareTo(dataShareCategoryKeys.indexOf(b)));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: NotelColors.palette.background,
      appBar: AppBar(
        backgroundColor: NotelColors.palette.background,
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).pop(),
          icon: const Icon(Icons.arrow_back, color: NotelColors.primary),
          tooltip: 'Back',
        ),
        title: Text(
          SharedCopy.title,
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
            color: NotelColors.textPrimary,
          ),
        ),
        centerTitle: true,
        actions: const [SizedBox(width: 48)],
      ),
      body: RefreshIndicator(
        color: NotelColors.primary,
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              SharedCopy.explainer,
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 14,
                height: 20 / 14,
              ),
            ),
            const SizedBox(height: 24),
            ..._outgoingChildren(),
            ..._incomingChildren(),
            if (_mcpDelegates) ...[
              const SizedBox(height: 32),
              LabsMcpPeopleSection(api: _labsApi),
            ],
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }

  // ── You're sharing with (Juno Shared Home item 3) ──
  List<Widget> _outgoingChildren() {
    final children = <Widget>[
      const _SectionLabel(SharedCopy.outgoingLabel),
      const SizedBox(height: 8),
    ];
    if (!_sharesLoaded) {
      if (_sharesLoadError != null) {
        children.add(Text(
          _sharesLoadError!,
          style: TextStyle(color: NotelColors.error, fontSize: 13),
        ));
      } else {
        children.add(const _LoadingRow());
      }
      return children;
    }
    final outgoing = _outgoing!;
    final active =
        outgoing.where((s) => s.isPending || s.isAccepted).toList();
    final incomingActive = (_incoming ?? const <DataShareDto>[])
        .where((s) => s.isPending || s.isAccepted)
        .toList();
    if (active.isEmpty && incomingActive.isEmpty && !_mcpDelegates) {
      // Juno item 6: the both-directions empty state.
      children.add(Padding(
        padding: EdgeInsets.only(left: 4),
        child: Text(
          SharedCopy.emptyState,
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 14,
            height: 20 / 14,
          ),
        ),
      ));
      children.add(const SizedBox(height: 16));
    } else if (active.isEmpty) {
      children.add(Padding(
        padding: EdgeInsets.only(left: 4),
        child: Text(
          ShareCopy.noSharesEmpty,
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 14,
            height: 20 / 14,
          ),
        ),
      ));
      children.add(const SizedBox(height: 16));
    } else {
      for (var i = 0; i < active.length; i++) {
        if (i > 0) children.add(const SizedBox(height: 12));
        children.add(active[i].isPending
            ? _pendingShareCard(active[i])
            : _acceptedShareCard(active[i]));
      }
      children.add(const SizedBox(height: 16));
    }
    children.addAll(_pickerChildren());
    return children;
  }

  Widget _pendingShareCard(DataShareDto share) {
    final name = share.otherNickname;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            ShareCopy.pendingLabel(name),
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            ShareCopy.pendingExplainer(name),
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 13,
              height: 18 / 13,
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              key: ValueKey('cancel_share_${share.id}'),
              onPressed: _shareBusy.contains(share.id)
                  ? null
                  : () => _cancelPending(share),
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 48),
                foregroundColor: NotelColors.error,
              ),
              child: const Text(ShareCopy.cancelRequestLabel),
            ),
          ),
        ],
      ),
    );
  }

  Widget _acceptedShareCard(DataShareDto share) {
    final name = share.otherNickname;
    final open = _manageOpen.contains(share.id);
    final lastRead = _lastReadFor(share);
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  name,
                  style: TextStyle(
                    color: NotelColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              TextButton(
                key: ValueKey('manage_share_${share.id}'),
                onPressed: () => setState(() {
                  if (open) {
                    _manageOpen.remove(share.id);
                  } else {
                    _manageOpen.add(share.id);
                    _manageCategories[share.id] =
                        share.categories.toSet();
                  }
                }),
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                ),
                child: Text(open ? 'Done' : 'Manage'),
              ),
            ],
          ),
          Text(
            lastRead,
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 12,
              height: 16 / 12,
            ),
          ),
          if (open) ...[
            const SizedBox(height: 8),
            Text(
              ShareCopy.manageHeading(name),
              style: TextStyle(
                color: NotelColors.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            const _SectionLabel(ShareCopy.toggleHeading),
            Text(
              ShareCopy.toggleSubline,
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 13,
                height: 18 / 13,
              ),
            ),
            const SizedBox(height: 4),
            for (final group in shareCategoryGroups)
              ..._groupChildren(share, group),
            Text(
              ShareCopy.turnOnNote(name),
              style: TextStyle(
                color: NotelColors.textSecondary,
                fontSize: 13,
                height: 18 / 13,
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: ValueKey('stop_sharing_${share.id}'),
                onPressed: _shareBusy.contains(share.id)
                    ? null
                    : () => _confirmRevoke(share),
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  foregroundColor: NotelColors.error,
                ),
                child: const Text(ShareCopy.revokeLabel),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// One taxonomy group inside a person's manage view: a
  /// header row (bulk switch + expand) and, when expanded, the
  /// member toggles with Juno's name + description per member.
  List<Widget> _groupChildren(
      DataShareDto share, ShareCategoryGroup group) {
    final working =
        _manageCategories[share.id] ?? share.categories.toSet();
    final onCount =
        group.memberKeys.where(working.contains).length;
    final allOn = onCount == group.memberKeys.length;
    final groupKey = '${share.id}|${group.label}';
    final expanded = _groupsOpen.contains(groupKey);
    final busy = _shareBusy.contains(share.id);
    final children = <Widget>[
      Row(
        children: [
          Expanded(
            child: InkWell(
              key: ValueKey('group_expand_${share.id}_${group.label}'),
              onTap: () => setState(() {
                if (expanded) {
                  _groupsOpen.remove(groupKey);
                } else {
                  _groupsOpen.add(groupKey);
                }
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        group.label,
                        style: TextStyle(
                          color: NotelColors.textPrimary,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    Icon(
                      expanded
                          ? Icons.expand_less
                          : Icons.expand_more,
                      color: NotelColors.textSecondary,
                      size: 20,
                    ),
                  ],
                ),
              ),
            ),
          ),
          Switch(
            key: ValueKey('group_toggle_${share.id}_${group.label}'),
            value: allOn,
            onChanged: busy
                ? null
                : (v) => _toggleGroup(share, group, v),
          ),
        ],
      ),
    ];
    if (expanded) {
      for (final key in group.memberKeys) {
        final entry = ShareCopy.categories
            .firstWhere((c) => c.$1 == key);
        children.add(SwitchListTile(
          key: ValueKey('manage_cat_${share.id}_$key'),
          contentPadding: const EdgeInsets.only(left: 16),
          title: Text(
            entry.$2,
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 14,
            ),
          ),
          subtitle: Text(
            entry.$3,
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 12,
              height: 16 / 12,
            ),
          ),
          value: working.contains(key),
          onChanged: busy
              ? null
              : (v) => _toggleMember(share, key, v),
        ));
      }
    }
    return children;
  }

  /// Juno §a7: the latest read for this share's friend, or the
  /// never-read line. (Same computation as ConnectAiScreen.)
  String _lastReadFor(DataShareDto share) {
    final name = share.otherNickname;
    final rows = (_lastReads ?? const <ShareLastReadDto>[])
        .where((r) =>
            r.recipientId == share.otherId && r.readAt != null)
        .toList()
      ..sort((a, b) => b.readAt!.compareTo(a.readAt!));
    if (rows.isEmpty) return ShareCopy.neverReadLine(name);
    final latest = rows.first;
    return ShareCopy.lastReadLine(
      name,
      ShareCopy.categoryName(latest.category),
      _formatShareWhen(latest.readAt!),
    );
  }

  List<Widget> _pickerChildren() {
    final friends = _friends!;
    final children = <Widget>[
      const _SectionLabel(ShareCopy.pickerHeading),
      Padding(
        padding: EdgeInsets.only(left: 4),
        child: Text(
          ShareCopy.pickerSubline,
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 13,
            height: 18 / 13,
          ),
        ),
      ),
      const SizedBox(height: 8),
    ];
    if (friends.isEmpty) {
      children.add(Padding(
        padding: EdgeInsets.only(left: 4),
        child: Text(
          ShareCopy.pickerEmpty,
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 14,
            height: 20 / 14,
          ),
        ),
      ));
      return children;
    }
    // Picker population is fetchFriendsList() output exactly —
    // accepted friends by construction (the server's friends
    // table). (Same note as ConnectAiScreen.)
    final sharedIds = (_outgoing ?? const <DataShareDto>[])
        .where((s) => s.isPending || s.isAccepted)
        .map((s) => s.otherId)
        .toSet();
    for (final friend in friends) {
      if (sharedIds.contains(friend.id)) continue;
      children.add(_Card(
        child: InkWell(
          key: ValueKey('pick_friend_${friend.id}'),
          onTap: () => setState(() {
            if (_pickerFriendId == friend.id) {
              _pickerFriendId = null;
            } else {
              _pickerFriendId = friend.id;
              _pickerCategories.clear();
            }
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    friend.nickname,
                    style: TextStyle(
                      color: NotelColors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Icon(
                  _pickerFriendId == friend.id
                      ? Icons.expand_less
                      : Icons.expand_more,
                  color: NotelColors.textSecondary,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ));
      children.add(const SizedBox(height: 8));
      if (_pickerFriendId == friend.id) {
        children.addAll(_categoryStepChildren());
        children.add(const SizedBox(height: 8));
      }
    }
    return children;
  }

  List<Widget> _categoryStepChildren() {
    return [
      const _SectionLabel(ShareCopy.categoryStepHeading),
      Padding(
        padding: EdgeInsets.only(left: 4),
        child: Text(
          ShareCopy.categoryStepSubline,
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 13,
            height: 18 / 13,
          ),
        ),
      ),
      const SizedBox(height: 4),
      for (final cat in ShareCopy.categories)
        SwitchListTile(
          key: ValueKey('pick_cat_${cat.$1}'),
          contentPadding: EdgeInsets.zero,
          title: Text(
            cat.$2,
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
          subtitle: Text(
            cat.$3,
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 12,
              height: 16 / 12,
            ),
          ),
          value: _pickerCategories.contains(cat.$1),
          onChanged: (v) => setState(() {
            if (v) {
              _pickerCategories.add(cat.$1);
            } else {
              _pickerCategories.remove(cat.$1);
            }
          }),
        ),
      const SizedBox(height: 8),
      // Juno §a4: the honesty block sits directly above the send
      // button, every time.
      Text(
        ShareCopy.thirdPartyLine,
        style: TextStyle(
          color: NotelColors.textSecondary,
          fontSize: 13,
          height: 18 / 13,
        ),
      ),
      const SizedBox(height: 8),
      Text(
        ShareCopy.cantPullBackLine,
        style: TextStyle(
          color: NotelColors.textSecondary,
          fontSize: 13,
          height: 18 / 13,
        ),
      ),
      const SizedBox(height: 12),
      SizedBox(
        width: double.infinity,
        child: ElevatedButton(
          key: const ValueKey('send_share_request'),
          style: ElevatedButton.styleFrom(
            backgroundColor: NotelColors.primary,
            foregroundColor: NotelColors.onPrimary,
            minimumSize: const Size(64, 48),
          ),
          onPressed: _sending ? null : _sendShare,
          child: const Text(
            ShareCopy.sendLabel,
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
      ),
    ];
  }

  // ── Shared with you (Juno §b) ──
  // The section renders only when there is something to show;
  // the both-directions empty state lives in the outgoing
  // section above.
  List<Widget> _incomingChildren() {
    if (!_sharesLoaded) return const [];
    final incoming = _incoming!;
    final pending = incoming.where((s) => s.isPending).toList();
    final accepted = incoming.where((s) => s.isAccepted).toList();
    final declined = incoming
        .where((s) =>
            s.status == 'declined' &&
            _declinedThisSession.contains(s.id))
        .toList();
    if (pending.isEmpty && accepted.isEmpty && declined.isEmpty) {
      return const [];
    }
    final children = <Widget>[
      const SizedBox(height: 32),
      const _SectionLabel(ShareCopy.sharedWithYouTitle),
      const SizedBox(height: 8),
    ];
    var first = true;
    for (final share in pending) {
      if (!first) children.add(const SizedBox(height: 12));
      first = false;
      children.add(_incomingOfferCard(share));
    }
    for (final share in accepted) {
      if (!first) children.add(const SizedBox(height: 12));
      first = false;
      children.add(_activeIncomingCard(share));
    }
    for (final share in declined) {
      if (!first) children.add(const SizedBox(height: 12));
      first = false;
      children.add(Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Text(
          ShareCopy.declinedLine(share.otherNickname),
          style: TextStyle(
            color: NotelColors.textSecondary,
            fontSize: 13,
            height: 18 / 13,
          ),
        ),
      ));
    }
    return children;
  }

  Widget _incomingOfferCard(DataShareDto share) {
    final name = share.otherNickname;
    final cats = ShareCopy.categoryList(share.categories);
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            ShareCopy.offerHeading(name),
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            ShareCopy.offerBody(name, cats),
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 13,
              height: 18 / 13,
            ),
          ),
          const SizedBox(height: 8),
          // Juno §b2: both honesty lines directly above Accept.
          Text(
            ShareCopy.incomingThirdPartyLine(name),
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 13,
              height: 18 / 13,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            ShareCopy.incomingCantPullBackLine(name),
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 13,
              height: 18 / 13,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                key: ValueKey('decline_share_${share.id}'),
                onPressed: _shareBusy.contains(share.id)
                    ? null
                    : () => _respondIncoming(share, false),
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  foregroundColor: NotelColors.textSecondary,
                ),
                child: const Text(ShareCopy.declineLabel),
              ),
              const SizedBox(width: 8),
              ElevatedButton(
                key: ValueKey('accept_share_${share.id}'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: NotelColors.primary,
                  foregroundColor: NotelColors.onPrimary,
                  minimumSize: const Size(64, 48),
                ),
                onPressed: _shareBusy.contains(share.id)
                    ? null
                    : () => _respondIncoming(share, true),
                child: const Text(
                  ShareCopy.acceptLabel,
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _activeIncomingCard(DataShareDto share) {
    final since = share.respondedAt ?? share.createdAt;
    return _Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            share.otherNickname,
            style: TextStyle(
              color: NotelColors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            ShareCopy.activeRowLine(
              ShareCopy.categoryList(share.categories),
              since == null ? '' : _formatShareDate(since),
            ),
            style: TextStyle(
              color: NotelColors.textSecondary,
              fontSize: 12,
              height: 16 / 12,
            ),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              key: ValueKey('remove_incoming_${share.id}'),
              onPressed: _shareBusy.contains(share.id)
                  ? null
                  : () => _confirmRemoveIncoming(share),
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 48),
                foregroundColor: NotelColors.error,
              ),
              child: const Text(ShareCopy.removeIncomingLabel),
            ),
          ),
        ],
      ),
    );
  }
}

/// The Connect an AI screen's _SectionLabel, mirrored exactly
/// (signed strings render as-is — no case transform).
class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4, bottom: 4),
      child: Text(
        text,
        style: TextStyle(
          color: NotelColors.textSecondary,
          fontSize: 14,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _LoadingRow extends StatelessWidget {
  const _LoadingRow();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 8),
      child: LinearProgressIndicator(),
    );
  }
}

/// The Connect an AI screen's _ShareCard decoration, mirrored
/// (that widget is library-private to connect_ai_screen.dart).
class _Card extends StatelessWidget {
  final Widget child;
  const _Card({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: NotelColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: NotelColors.surfaceHigh.withValues(alpha: 0.3),
          width: 1,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Material(color: Colors.transparent, child: child),
      ),
    );
  }
}

/// Same computation as connect_ai_screen.dart's private
/// formatter (library-private there; mirrored here so the
/// last-read lines read identically on both surfaces).
String _formatShareWhen(DateTime readAt, {DateTime? now}) {
  final n = now ?? DateTime.now();
  // UTC-built dates (A1 M3): local midnights across a
  // spring-forward differ by 24n−1 h, one day short.
  final today = DateTime.utc(n.year, n.month, n.day);
  final readDay = DateTime.utc(readAt.year, readAt.month, readAt.day);
  final days = today.difference(readDay).inDays;
  if (days <= 0) return 'today';
  if (days == 1) return 'yesterday';
  if (days < 7) {
    const weekdays = [
      '', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday',
      'Saturday', 'Sunday'
    ];
    return 'on ${weekdays[readAt.weekday]}';
  }
  return 'on ${_formatShareDate(readAt)}';
}

/// `{Month D, YYYY}` in full — Juno §a7/§b3's long form.
String _formatShareDate(DateTime d) {
  const months = [
    '', 'January', 'February', 'March', 'April', 'May', 'June',
    'July', 'August', 'September', 'October', 'November',
    'December'
  ];
  return '${months[d.month]} ${d.day}, ${d.year}';
}
