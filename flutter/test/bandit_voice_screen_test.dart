import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/features/tools/bandit_voice_screen.dart';

class _VoiceBackend extends TabsBackend {
  final int remaining;
  bool requestedStart = false;
  _VoiceBackend(this.remaining);

  @override
  Future<({String owner, int generation})?> captureCoachActionSession() async =>
      (owner: 'synthetic@example.test', generation: 1);

  @override
  Future<({int status, Map<String, dynamic>? body})?> banditVoiceRequest({
    required bool start, required int generation,
  }) async {
    if (start) requestedStart = true;
    return (status: 200, body: {
      'available': true, 'remainingMicros': remaining,
    });
  }
}
void main() {
  testWidgets('voice screen requires affirmative call consent and shows compact exit controls', (tester) async {
    final backend = _VoiceBackend(2000000);
    await tester.pumpWidget(MaterialApp(home: BanditVoiceScreen(backend: backend)));
    await tester.pumpAndSettle();
    expect(find.text('Agree & start call'), findsOneWidget);
    expect(find.textContaining('Meta Muse'), findsOneWidget);
    expect(find.byTooltip('Return to text chat'), findsOneWidget);
    expect(find.byTooltip('End call'), findsOneWidget);
    expect(find.byKey(const ValueKey('bandit_voice_control_pill')), findsOneWidget);
    expect(backend.requestedStart, isFalse);
  });
  testWidgets('exhausted shared budget does not open microphone or provider', (tester) async {
    final backend = _VoiceBackend(0);
    await tester.pumpWidget(MaterialApp(home: BanditVoiceScreen(backend: backend)));
    await tester.pumpAndSettle();
    expect(find.text(banditVoiceBudgetMessage), findsOneWidget);
    expect(find.text('Agree & start call'), findsNothing);
    expect(backend.requestedStart, isFalse);
  });
}
