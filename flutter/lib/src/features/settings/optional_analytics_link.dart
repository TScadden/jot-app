import 'package:flutter/material.dart';

import '../../data/analytics_consent.dart';
import '../../data/first_party_analytics_config.dart';

/// Optional, separate from mandatory health consent / Terms. A private
/// pilot pass is never bundled, persisted as a pass, or part of an account.
Future<String?> requestAnalyticsEnrollmentPass(BuildContext context) async {
  var pass = '';
  return await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Private analytics pilot'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Enter the one-use enrollment pass provided privately. '
              'Sharing is optional; cancel to keep using Tabs without analytics.'),
          TextField(
            onChanged: (value) => pass = value,
            obscureText: true, autocorrect: false, enableSuggestions: false,
            decoration: const InputDecoration(labelText:'One-use pass'),
          ),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx),child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx,pass.trim()),
              child: const Text('Enroll')),
        ],
      ),
    );
}

class OptionalAnalyticsLink extends StatelessWidget {
  const OptionalAnalyticsLink({super.key, required this.preAccount, this.controller});
  final bool preAccount;
  final AnalyticsConsentController? controller;
  @override
  Widget build(BuildContext context) {
    // Existing releases and ordinary onboarding layout remain untouched
    // while transport is held off. Tests can inject an isolated controller.
    if (!FirstPartyAnalyticsConfig.enabled && controller == null) {
      return const SizedBox.shrink();
    }
    final consent = controller ?? AnalyticsConsentController();
    return TextButton(
      key: const ValueKey('optional_analytics_link'),
      onPressed: () async {
        final enabled = preAccount
            ? await consent.anonymousChoiceEnabled() : await consent.enabled();
        if (!context.mounted) return;
        final choice = await showDialog<bool>(
          context: context,
          builder:(ctx)=>AlertDialog(
            title:const Text('Optional usage analytics'),
            content:Text(
              'Share basic counts of app features and onboarding steps with Tabs '
              'to help improve the app. No health records, typed text, account '
              'identifiers, or session recordings are sent. Counts are combined '
              'and cannot be linked back or removed individually. '
              'You can use all Tabs features without sharing. '
              'Current choice: ${enabled ? 'On' : 'Off'}.',
            ),
            actions:[
              TextButton(onPressed:()=>Navigator.pop(ctx,false),child:const Text('Keep off / turn off')),
              TextButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Close')),
              FilledButton(onPressed:()=>Navigator.pop(ctx,true),child:const Text('Allow optional analytics')),
            ],
          ),
        );
        if (choice == null || !context.mounted) return;
        try {
          String? pass;
          if (choice && await consent.requiresEnrollmentPass(preAccount:preAccount)) {
          if (!context.mounted) return;
          pass = await requestAnalyticsEnrollmentPass(context);
          if (pass == null || !context.mounted) return;
          }
          final saved = preAccount
              ? await consent.setAnonymousChoice(choice,enrollmentPass:pass)
              : await consent.setChoice(choice,enrollmentPass:pass);
          if (!context.mounted) return;
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content:Text(
            choice && !saved ? 'Analytics remains off' :
                choice ? 'Optional analytics preference saved' : 'Analytics turned off')));
        } catch (_) {
          if (context.mounted) {
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              const SnackBar(content: Text('Could not save analytics preference')));
          }
        }
      },
      child: const Text('Usage analytics (optional)'),
    );
  }
}
