import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/notification_service.dart';
import 'package:tabs_lab/src/data/reminder_alarm_sync.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/reminders_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Developer Terminal "Notification diagnostics" card
/// (Reminders train, item 2 fix spec (f), Dec 1, 2026).
///
/// Placement fence — identical to the WorkoutSyncDiagnosticsCard's:
/// this card renders ONLY when the caller gates it on the
/// signed-in account's pulled `dev_access` flag (the Developer
/// Terminal's debug page).
///
/// Why it exists: the enabled-reminder-never-fires bug was
/// convicted as an open loop — the app wiped and re-armed reminder
/// alarms without ever reading the pending set back, so an enabled
/// reminder could hold ZERO alarms with no trace anywhere. This
/// card is the on-device read-back surface that closes the loop
/// for support: the shipped build's screenshot of this card IS
/// the pending-notifications acceptance evidence.
///
/// IDS, COUNTS, AND STATES ONLY (Juno ruling, Dec 1, 2026 —
/// binding): the card shows the pending-request count, the
/// pending plugin notification ids, and per enabled reminder its
/// numeric reminder id, its expected slot ids, and its ARMED /
/// MISSING state. Reminder TITLES never render here, and no
/// pending request's title, body, or payload ever crosses into
/// this widget — the service surface it reads
/// ([ReminderNotificationService.pendingRequests]) returns ids
/// only, by construction. The card is READ-ONLY: its one action
/// re-reads state; it cancels, schedules, and deletes nothing.
class NotificationDiagnosticsCard extends StatefulWidget {
  final ReminderNotificationService? service;
  final TabsBackend? backend;

  const NotificationDiagnosticsCard({super.key, this.service, this.backend});

  ReminderNotificationService get _service =>
      service ?? LocalReminderNotificationService();
  TabsBackend get _backend => backend ?? TabsBackend();

  @override
  State<NotificationDiagnosticsCard> createState() =>
      _NotificationDiagnosticsCardState();
}

/// One enabled reminder's armed state, computed from the shared
/// expected-slot helpers — ids only, never the reminder's title.
class _ReminderArmState {
  final int reminderId;
  final List<int> expectedIds;
  final List<int> missingIds;

  const _ReminderArmState({
    required this.reminderId,
    required this.expectedIds,
    required this.missingIds,
  });

  bool get armed => expectedIds.isNotEmpty && missingIds.isEmpty;

  /// An enabled reminder with an EMPTY expected slot set (an
  /// out-of-range id, a zero-length interval) holds no slots at
  /// all: it is NOT ARMED, and it must never render as ARMED
  /// (delta fix, Dec 1, 2026). Its distinct ids-only state label
  /// is `NO SLOTS`.
  bool get noSlots => expectedIds.isEmpty;

  String get stateLabel =>
      noSlots ? 'NO SLOTS' : (armed ? 'ARMED' : 'MISSING');
}

class _NotificationDiagnosticsCardState
    extends State<NotificationDiagnosticsCard> {
  bool _loading = false;
  List<int>? _pendingIds;
  List<_ReminderArmState> _reminders = const [];
  bool _profileUnavailable = false;
  String? _errorCode;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  /// Read-only: pulls the pending id set and the profile's
  /// reminder rows, then computes each enabled reminder's armed
  /// state from the SAME helpers the sync and the startup heal
  /// use ([expectedReminderPluginIds]).
  Future<void> _refresh() async {
    if (_loading) return;
    setState(() => _loading = true);
    try {
      final pending = (await widget._service.pendingRequests()).toSet();
      final profile = await widget._backend.fetchProfile();
      // A null profile is NOT "no reminders": the card must say
      // the profile could not be read instead of rendering the
      // misleading 'Enabled reminders: none' (delta fix).
      final profileUnavailable = profile == null;
      final rows = profileUnavailable
          ? const <Map<String, dynamic>>[]
          : TabsBackend.decodeProfileList(profile['reminders']);
      final models = parseReminderModels(rows);
      final states = <_ReminderArmState>[];
      for (final r in models) {
        if (!r.isEnabled) continue;
        final expected = expectedReminderPluginIds(r).toList()..sort();
        states.add(_ReminderArmState(
          reminderId: r.id,
          expectedIds: expected,
          missingIds: [
            for (final id in expected)
              if (!pending.contains(id)) id,
          ],
        ));
      }
      if (!mounted) return;
      setState(() {
        _pendingIds = pending.toList()..sort();
        _reminders = states;
        _profileUnavailable = profileUnavailable;
        _errorCode = null;
      });
    } on NotificationServiceException catch (e) {
      if (!mounted) return;
      setState(() => _errorCode = e.code);
    } catch (_) {
      if (!mounted) return;
      setState(() => _errorCode = 'UNEXPECTED');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(color: NotelColors.textSecondary, fontSize: 13);
    final pending = _pendingIds;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Notification diagnostics',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        if (_errorCode != null)
          Text('Read failed: $_errorCode', style: style)
        else if (pending == null)
          Text('Pending notifications: not read yet', style: style)
        else ...[
          Text('Pending notifications: ${pending.length}', style: style),
          const SizedBox(height: 4),
          Text('Pending ids: ${pending.join(', ')}', style: style),
          const SizedBox(height: 4),
          if (_profileUnavailable)
            Text('Profile unavailable', style: style)
          else if (_reminders.isEmpty)
            Text('Enabled reminders: none', style: style)
          else
            for (final r in _reminders) ...[
              Text(
                'Reminder ${r.reminderId}: ${r.stateLabel}',
                style: style,
              ),
              const SizedBox(height: 4),
              Text('Expected ids: ${r.expectedIds.join(', ')}',
                  style: style),
              if (r.missingIds.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text('Missing ids: ${r.missingIds.join(', ')}',
                    style: style),
              ],
              const SizedBox(height: 4),
            ],
        ],
        const SizedBox(height: 8),
        TextButton(
          onPressed: _loading ? null : () => unawaited(_refresh()),
          child: Text(_loading ? 'Refreshing…' : 'Refresh'),
        ),
      ],
    );
  }
}
