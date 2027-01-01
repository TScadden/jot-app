import 'package:flutter/material.dart';
import '../../data/auth_api.dart';
import '../../data/tabs_environment.dart';

/// An optional mailbox-first path in the red app only. The existing
/// supervised signup form is never used as an implicit fallback.
class StagingEnrollmentDialog extends StatefulWidget {
  const StagingEnrollmentDialog({
    super.key,
    required this.api,
    required this.initialEmail,
    required this.ageConfirmed,
  });

  final AuthApiClient api;
  final String initialEmail;
  final bool ageConfirmed;

  @override
  State<StagingEnrollmentDialog> createState() => _StagingEnrollmentDialogState();
}

class _StagingEnrollmentDialogState extends State<StagingEnrollmentDialog> {
  late final _email = TextEditingController(text: widget.initialEmail);
  final _code = TextEditingController();
  final _password = TextEditingController();
  String? _challenge;
  String? _proof;
  String? _message;
  bool _busy = false;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _password.dispose();
    _challenge = null;
    _proof = null;
    super.dispose();
  }

  Future<void> _advance() async {
    if (_busy || !TabsEnvironment.isStaging || !widget.ageConfirmed) return;
    setState(() { _busy = true; _message = null; });
    if (_challenge == null) {
      final challenge = await widget.api.startStagingEnrollment(
          email: _email.text.trim());
      if (!mounted) return;
      setState(() {
        _busy = false;
        _challenge = challenge;
        if (challenge == null) {
          _message = 'Approved-email signup is unavailable. Please try later.';
        }
      });
    } else if (_proof == null) {
      final proof = await widget.api.verifyStagingEnrollment(
          challenge: _challenge!, code: _code.text);
      if (!mounted) return;
      _code.clear();
      setState(() {
        _busy = false;
        _proof = proof;
        if (proof == null) _message = 'That code did not work. Try again or start over.';
      });
    } else {
      final result = await widget.api.completeStagingEnrollment(
        proof: _proof!, email: _email.text, password: _password.text,
        ageConfirmed: widget.ageConfirmed,
      );
      if (!mounted) return;
      _password.clear();
      if (result is LoginSuccess && result.emailVerified) {
        Navigator.of(context).pop(result);
      } else {
        setState(() {
          _busy = false;
          _message = 'Could not complete signup. Log in if your account was created, or start over.';
        });
      }
    }
  }

  void _restart() {
    if (_busy) return;
    _code.clear();
    _password.clear();
    setState(() { _challenge = null; _proof = null; _message = null; });
  }

  @override
  Widget build(BuildContext context) {
    final enteringEmail = _challenge == null;
    final enteringCode = !enteringEmail && _proof == null;
    return AlertDialog(
      title: const Text('Approved-email signup'),
      content: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(enteringEmail
              ? 'Use your approved staging email. Verify it before choosing a password.'
              : enteringCode
                ? 'If your email is approved, a code was sent. Enter it within 10 minutes. Never share it.'
                : 'Email verified. Choose a new password only for Tabs Staging.'),
          const SizedBox(height: 16),
          if (enteringEmail)
            TextField(key: const ValueKey('stage_enroll_email'), controller: _email,
                keyboardType: TextInputType.emailAddress, enabled: !_busy,
                decoration: const InputDecoration(labelText: 'Approved email'))
          else if (enteringCode)
            TextField(key: const ValueKey('stage_enroll_code'), controller: _code,
                keyboardType: TextInputType.number, enabled: !_busy, maxLength: 6,
                decoration: const InputDecoration(labelText: 'Verification code'))
          else
            TextField(key: const ValueKey('stage_enroll_password'), controller: _password,
                obscureText: true, enabled: !_busy, enableSuggestions: false,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'New staging password', helperText: 'At least 8 characters')),
          if (_message != null) ...[const SizedBox(height: 12), Text(_message!)],
        ],
      )),
      actions: [
        TextButton(onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel')),
        if (!enteringEmail)
          TextButton(onPressed: _busy ? null : _restart, child: const Text('Start over')),
        FilledButton(key: const ValueKey('stage_enroll_next'),
            onPressed: _busy ? null : _advance,
            child: Text(_busy ? 'Please wait…' : enteringEmail ? 'Send code'
                : enteringCode ? 'Verify email' : 'Create account')),
      ],
    );
  }
}
