import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/home_data_cache.dart';
import 'package:tabs_lab/src/data/log_entry_outbox.dart';
import 'package:tabs_lab/src/data/quick_log_cache.dart';
import 'package:tabs_lab/src/data/quick_log_models.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';
import 'package:tabs_lab/src/data/widget_sync.dart';
import 'package:tabs_lab/src/data/voice_input.dart';
import 'package:tabs_lab/src/features/quicklog/quick_log_screen.dart';
import 'package:tabs_lab/src/features/quicklog/voice_speak_screen.dart';

import 'test_helpers.dart';

/// Founder report (Nov 9, 2026, with his own screenshot): dictating a
/// note into Quick Log with voice-to-text, the details field ends up
/// holding the FULL sentence ("feeling very tired after a long week")
/// while the "Your quick note" card below shows only the first words
/// ("feeling very") — his words: it "doesn't capture everything
/// because it's typing too fast."
///
/// The preview listens to content independently of the rest of the form,
/// so subsequent deliveries show the latest sentence without rebuilding
/// the entire Quick Log page.
const _cat = QuickLogCategory(
  id: '3',
  name: 'Symptoms',
  icon: 'circle',
  colorHex: '#4ECDC4',
  isDefault: true,
  sortOrder: 0,
);

TabsBackend _backend({FakeSessionStore? session, Map<String, dynamic>? voiceParse}) {
  final store = session ?? (FakeSessionStore()..token = 'test-token');
  final client = MockClient((request) async {
    if (request.url.path == '/api/sync/pull') {
      return http.Response(
        jsonEncode({
          'entries': <dynamic>[],
          'categories': [_cat.toSyncJson()],
          'profile': <String, dynamic>{},
          'isUnlimited': true,
          'isAdmin': false,
        }),
        200,
      );
    }
    if (request.url.path == '/api/ai/parse-voice-log' && voiceParse != null) {
      return http.Response(jsonEncode({'result': voiceParse}), 200);
    }
    return http.Response('not found', 404);
  });
  return TabsBackend(client: client, sessionStore: store);
}

/// The "Your quick note" card's composed-text widget: the one plain
/// [Text] on screen whose data starts with the dictated words (the
/// details field itself is an [EditableText], not a [Text]).
String? _cardText(WidgetTester tester) {
  final texts = tester
      .widgetList<Text>(find.byWidgetPredicate(
        (w) => w is Text && (w.data?.startsWith('feeling') ?? false),
      ))
      .toList();
  if (texts.isEmpty) return null;
  return texts.single.data;
}

/// Dec 2026: the mic opens the speak screen, which drives a
/// [VoiceSession]. This one never touches a platform channel — it just
/// holds the microphone "open" until the test says otherwise.
class _FakeVoiceSession extends VoiceSession {
  _FakeVoiceSession({this.heard});

  /// What the recognizer "hears" once listening starts.
  final String? heard;

  final started = Completer<void>();

  @override
  Future<bool> isRecognitionAvailable() async => true;

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<void> start() async {
    if (!started.isCompleted) started.complete();
    if (heard != null) onTranscript?.call(heard!);
  }

  @override
  Future<String> stop() async => '';

  @override
  Future<void> cancel() async {}

  @override
  Future<void> dispose() async {}
}

class _DelayedSession extends FakeSessionStore {
  Completer<String?>? pendingEmail;

  @override
  Future<String?> readEmail() => pendingEmail?.future ?? super.readEmail();
}

void main() {
  setUp(() {
    final outboxDisk = <String, String>{};
    LogEntryOutbox.instance.debugReset();
    LogEntryOutbox.instance.debugSetStore(
      read: (key) async => outboxDisk[key],
      write: (key, value) async => outboxDisk[key] = value,
      delete: (key) async => outboxDisk.remove(key),
    );
    final quickDisk = <String, String>{};
    QuickLogCache.instance.debugReset();
    QuickLogCache.instance.debugSetStore(
      read: (key) async => quickDisk[key],
      write: (key, value) async => quickDisk[key] = value,
      delete: (key) async => quickDisk.remove(key),
    );
    final homeDisk = <String, String>{};
    HomeDataCache.instance.debugReset();
    HomeDataCache.instance.debugSetStore(
      read: (key) async => homeDisk[key],
      write: (key, value) async => homeDisk[key] = value,
      delete: (key) async => homeDisk.remove(key),
    );
    WidgetSync.debugSetBridge(
      save: (key, value) async {},
      update: () async {},
    );
  });

  tearDown(() {
    LogEntryOutbox.instance.debugReset();
    QuickLogCache.instance.debugReset();
    HomeDataCache.instance.debugReset();
    WidgetSync.debugResetBridge();
  });

  Future<void> pumpScreen(
    WidgetTester tester, {
    FakeSessionStore? session,
    VoiceSession? voiceSession,
    TabsBackend? backend,
  }) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: QuickLogScreen(
        backend: backend ?? _backend(session: session),
        voiceSession: voiceSession,
        outbox: LogEntryOutbox.instance,
      ),
    ));
    // Let the background refresh fully land BEFORE any dictation, so
    // no refresh setState can mask the card-freeze mid-stream.
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.byType(TextField), findsOneWidget);
  }

  testWidgets(
      'control: a single full-sentence delivery shows in full in the '
      'quick note card', (tester) async {
    await pumpScreen(tester);
    await tester.enterText(
      find.byType(TextField),
      'feeling very tired after a long week',
    );
    await tester.pump();
    expect(find.text('Your quick note'), findsOneWidget);
    expect(_cardText(tester), 'feeling very tired after a long week');
  });

  testWidgets(
      'dictation-speed successive deliveries: the quick note card must '
      'end up with the COMPLETE final text, not the first delivery',
      (tester) async {
    await pumpScreen(tester);
    // Android voice typing streams successive full-value results into
    // the field, faster than frames matter. Deliver the sentence the
    // way the founder's recognizer did.
    const deliveries = [
      'feeling',
      'feeling very',
      'feeling very tired',
      'feeling very tired after',
      'feeling very tired after a long',
      'feeling very tired after a long week',
    ];
    await tester.enterText(find.byType(TextField), deliveries.first);
    await tester.pump();
    final originalAppBar = tester.widget<AppBar>(find.byType(AppBar));
    for (final chunk in deliveries.skip(1)) {
      await tester.enterText(find.byType(TextField), chunk);
      await tester.pump();
      expect(tester.widget<AppBar>(find.byType(AppBar)), same(originalAppBar));
    }
    expect(find.text('Your quick note'), findsOneWidget);
    expect(
      _cardText(tester),
      'feeling very tired after a long week',
      reason:
          'the card froze at an early dictation delivery while the field '
          'itself holds the full sentence — the founder-reported loss',
    );
  });

  testWidgets('the mic opens the speak screen, not a system dialog',
      (tester) async {
    await pumpScreen(tester, voiceSession: _FakeVoiceSession());
    await tester.tap(find.byTooltip('Voice Input'));
    // Never pumpAndSettle here: the sparkle animation repeats forever.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(VoiceSpeakScreen), findsOneWidget);
    expect(find.byKey(const Key('voiceSpeakTimer')), findsOneWidget);
  });

  testWidgets('leaving Quick Log while the speak screen is open is ignored',
      (tester) async {
    await pumpScreen(tester, voiceSession: _FakeVoiceSession());
    await tester.tap(find.byTooltip('Voice Input'));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Add to log saves the entry under the sorted category',
      (tester) async {
    // Dec 24, 2026 (Tyson, on the first build): "Shouldn't it go to
    // symptoms and auto log it?" — Add to log used to park the words in
    // the details field, leaving him to tap Log a second time.
    final backend = _backend(voiceParse: const {
      'categoryId': '3',
      'text': 'Feeling some lower back pain.',
      'symptom': 'Lower back pain',
      'severity': null,
      'alsoNoted': <String>[],
    });
    await pumpScreen(
      tester,
      backend: backend,
      voiceSession: _FakeVoiceSession(heard: 'feeling some lower back pain'),
    );
    await tester.tap(find.byTooltip('Voice Input'));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byKey(const Key('voiceSpeakDone')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byKey(const Key('voiceSortedConfirm')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    final saved = LogEntryOutbox.instance.entries.single;
    expect(saved.body, 'Feeling some lower back pain.');
    expect(saved.categoryId, '3',
        reason: 'the sorted category, not the chipless-note "general" rule');
    // The draft is untouched: a spoken entry is its own entry.
    expect(tester.widget<TextField>(find.byType(TextField)).controller?.text,
        isEmpty);
  });

  testWidgets('tap Log saves that draft and preserves edits made while saving',
      (tester) async {
    const owner = 'fixture@example.test';
    final session = _DelayedSession()
      ..token = 'test-token'
      ..email = owner;
    await pumpScreen(tester, session: session);
    final field = find.byType(TextField);
    await tester.enterText(field, 'first draft');
    await tester.pump();
    final delayedOwner = Completer<String?>();
    session.pendingEmail = delayedOwner;
    await tester.tap(find.byTooltip('Log typed note'));
    await tester.pump();

    await tester.enterText(field, 'second draft');
    session.pendingEmail = null;
    delayedOwner.complete(owner);
    await tester.pumpAndSettle();
    final saved = LogEntryOutbox.instance.entries.single;
    expect(saved.body, 'first draft');
    expect(saved.manualText, 'first draft');
    expect(tester.widget<TextField>(field).controller?.text, 'second draft');
    expect(find.byTooltip('Log typed note'), findsOneWidget);
  });
  testWidgets('empty account can add its first category and save a note',
      (tester) async {
    const owner = 'first-category@example.test';
    final session = FakeSessionStore()
      ..token = 'first-category-token'
      ..email = owner;
    var categories = <dynamic>[];
    var categoryPosts = 0;
    final backend = TabsBackend(
      sessionStore: session,
      client: MockClient((request) async {
        if (request.url.path == '/api/sync/pull') {
          return http.Response(
            jsonEncode({
              'entries': <dynamic>[],
              'categories': categories,
              'profile': <String, dynamic>{},
              'isUnlimited': false,
              'isAdmin': false,
            }),
            200,
          );
        }
        if (request.url.path == '/api/sync/categories' &&
            request.method == 'POST') {
          categoryPosts++;
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['complete'], isTrue);
          categories = body['categories'] as List<dynamic>;
          return http.Response('{}', 200);
        }
        // Keep the note in the device outbox for the durability assertion.
        return http.Response('not found', 404);
      }),
    );
    await pumpScreen(tester, backend: backend);
    await tester.pumpAndSettle();
    expect(find.text('No categories found on your account.'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Add category'));
    await tester.pumpAndSettle();
    expect(find.text('New category'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Category name…'),
        'Personal notes');
    await tester.tap(find.widgetWithText(TextButton, 'Add'));
    await tester.pumpAndSettle();
    expect(categoryPosts, 1);
    final category = QuickLogCategory.fromJson(
      categories.single as Map<String, dynamic>,
    );
    expect(category.name, 'Personal notes');
    expect(find.text('Personal notes'), findsOneWidget);
    expect(find.text('No categories found on your account.'), findsNothing);
    await tester.enterText(find.byType(TextField), 'First note');
    await tester.pump();
    await tester.tap(find.byTooltip('Log typed note'));
    await tester.pumpAndSettle();
    final entry = LogEntryOutbox.instance.entries.single;
    expect(entry.categoryId, category.id);
    expect(entry.body, 'First note');
  });

}
