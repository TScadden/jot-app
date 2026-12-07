import 'dart:async';

import 'package:flutter/material.dart';

import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';

/// Developer Terminal friend-streak nudge self-test control
/// (D13 founder rider, Dec 3, 2026).
///
/// Placement fence — identical to the DevGemsEntry's and the
/// NotificationDiagnosticsCard's: this entry renders ONLY when
/// the caller gates it on the signed-in account's pulled
/// `dev_access` flag (the Developer Terminal's debug page, the
/// same surface that hosts the chest SIM). That gate is a
/// display convenience, NOT the security: the endpoint itself
/// is authorized server-side — POST
/// /api/friends/streaks/nudge-self-test answers 403 and writes
/// nothing for any account without `dev_access`.
///
/// What a tap does: ONE POST through
/// [TabsBackend.nudgeFriendStreakSelfTest]. The server inserts
/// a REAL `friend_streak_nudge` notification addressed to the
/// signed-in account itself (sender = recipient = the caller)
/// through `createNotification`, so the shipped FCM path
/// dispatches a real tray push to the caller's own devices —
/// no local stub, no pair premise, no cap row. The outcome
/// (sent / failed) renders inline here and nowhere else; this
/// control is dev-only and carries no user-facing copy.
class NudgeSelfTestEntry extends StatefulWidget {
  final TabsBackend? backend;

  const NudgeSelfTestEntry({super.key, this.backend});

  TabsBackend get _backend => backend ?? TabsBackend();

  @override
  State<NudgeSelfTestEntry> createState() => _NudgeSelfTestEntryState();
}

class _NudgeSelfTestEntryState extends State<NudgeSelfTestEntry> {
  bool _sending = false;
  String? _status;
  bool _statusIsError = false;

  Future<void> _onTap() async {
    if (_sending) return;
    setState(() {
      _sending = true;
      _status = null;
      _statusIsError = false;
    });
    ({int? statusCode, Map<String, dynamic>? body})? result;
    try {
      result = await widget._backend.nudgeFriendStreakSelfTest();
    } catch (_) {
      // A throwing transport is a failed send, surfaced inline
      // like every other failure — never propagated.
      result = null;
    }
    if (!mounted) return;
    final sent =
        result?.statusCode == 200 && result?.body?['success'] == true;
    setState(() {
      _sending = false;
      if (sent) {
        _status = 'Test nudge sent.';
        _statusIsError = false;
      } else {
        final code = result?.statusCode;
        _status = code == null
            ? 'Test nudge failed.'
            : 'Test nudge failed (HTTP $code).';
        _statusIsError = true;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Friend streak nudge test',
          style: TextStyle(
            color: NotelColors.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          'Dev only. Sends a real friend-streak nudge notification '
          'to your own account.',
          style: TextStyle(color: NotelColors.textSecondary, fontSize: 11),
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton(
            key: const Key('friendStreakNudgeSelfTestButton'),
            style: ElevatedButton.styleFrom(
              backgroundColor: NotelColors.primary,
              foregroundColor: Colors.white,
            ),
            onPressed: _sending ? null : () => unawaited(_onTap()),
            child: const Text('Send test friend-streak nudge'),
          ),
        ),
        if (_status != null) ...[
          const SizedBox(height: 8),
          Text(
            _status!,
            key: const Key('friendStreakNudgeSelfTestStatus'),
            style: TextStyle(
              color: _statusIsError
                  ? NotelColors.error
                  : NotelColors.textPrimary,
              fontSize: 13,
            ),
          ),
        ],
      ],
    );
  }
}
