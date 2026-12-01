import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/home/checkin_sheets.dart';
import 'package:tabs_lab/src/features/home/flare_day_logging.dart';

/// Reminders train, item 3 (Dec 1, 2026; Juno §2): the kind
/// sheet's writing vocabulary is Dizzy / Pain / Fog / **Tired**
/// (`Crash` retired from writing, kept forever on the READ path
/// for legacy records), plus the fifth **Custom** option — a
/// full-width tile under the 2×2 grid that reveals a one-word
/// input in place. The custom word flows through the exact
/// preset plumbing (flareBody / flareChips / flareTypesOf), so
/// it displays exactly like a preset everywhere.
void main() {
  final now = DateTime(2026, 11, 30, 10, 0);

  group('vocabulary', () {
    test('writing vocabulary is Dizzy/Pain/Fog/Tired — Crash is '
        'not offered for writing', () {
      expect(flareTypes, ['Dizzy', 'Pain', 'Fog', 'Tired']);
      expect(flareTypes.contains('Crash'), isFalse);
      expect(flareTypeIcons['Tired'], Icons.bedtime);
    });

    test('the read list keeps Crash forever, with its icon', () {
      expect(flareReadTypes, contains('Crash'));
      expect(flareTypeIcons['Crash'], Icons.battery_alert);
    });

    test('a LEGACY Crash record still surfaces as the day\'s '
        'type, body and chips untouched', () {
      final entry = buildFlareEntry(
        id: '1',
        categoryId: '3',
        severity: 'Rough',
        type: 'Crash',
        now: now,
      );
      expect(entry.body, 'Flare day · Rough · Crash');
      expect(flareTypesOf(entry), ['Crash']);
      expect(flareSeverityOf(entry), 'Rough');
    });

    test('Tired writes and reads exactly like the presets it '
        'replaced Crash beside', () {
      final entry = buildFlareEntry(
        id: '2',
        categoryId: '3',
        severity: 'Really bad',
        type: 'Tired',
        now: now,
      );
      expect(entry.body, 'Flare day · Really bad · Tired');
      expect(flareTypesOf(entry), ['Tired']);
    });
  });

  group('custom word — plumbing', () {
    test('a custom word flows through flareBody/flareChips '
        'identically in shape to a preset', () {
      expect(flareBody(severity: 'Rough', type: 'Nausea'),
          'Flare day · Rough · Nausea');
      expect(flareChips(severity: 'Rough', type: 'Nausea'),
          flareChips(severity: 'Rough', type: 'Dizzy')
              .replaceAll('Dizzy', 'Nausea'));
      final entry = buildFlareEntry(
        id: '3',
        categoryId: '3',
        severity: 'Rough',
        type: 'Nausea',
        now: now,
      );
      // And the read path surfaces it, so Home's logged-state
      // display shows the user's own word.
      expect(flareTypesOf(entry), ['Nausea']);
    });

    test('a severity-shaped or tag-shaped chip is never '
        'mistaken for a custom type', () {
      final severityOnly = buildFlareEntry(
        id: '4',
        categoryId: '3',
        severity: 'Rough',
        now: now,
      );
      expect(flareTypesOf(severityOnly), isEmpty);
    });
  });

  group('custom word — validation (Juno §2c verbatim)', () {
    test('a phrase with a space → the one-word error', () {
      expect(flareCustomTypeError('brain fog'),
          flareCustomErrorOneWord);
      expect(flareCustomErrorOneWord, 'Use one word only.');
    });

    test('empty / whitespace-only → the one-word error', () {
      expect(flareCustomTypeError(''), flareCustomErrorOneWord);
      expect(flareCustomTypeError('   '), flareCustomErrorOneWord);
    });

    test('a digit or punctuation word → the letters-only error', () {
      expect(flareCustomTypeError('Nausea2'), flareCustomErrorLetters);
      expect(flareCustomTypeError('ill!'), flareCustomErrorLetters);
      expect(flareCustomErrorLetters, 'Use letters only.');
    });

    test('over 20 letters → the length error', () {
      expect(flareCustomTypeError('A' * 21), flareCustomErrorLength);
      expect(flareCustomErrorLength, 'Keep it to 20 letters or less.');
      expect(flareCustomTypeError('A' * 20), isNull);
    });

    test('a preset word in a different case → the '
        'already-an-option error; Crash and severities too', () {
      expect(flareCustomTypeError('dizzy'), flareCustomErrorTaken);
      expect(flareCustomTypeError('TIRED'), flareCustomErrorTaken);
      expect(flareCustomTypeError('crash'), flareCustomErrorTaken);
      expect(flareCustomTypeError('Rough'), flareCustomErrorTaken);
      expect(flareCustomTypeError('Custom'), flareCustomErrorTaken);
      expect(flareCustomErrorTaken, 'That word is already an option.');
    });

    test('a valid word passes and is stored exactly as typed '
        '(trimmed, case preserved)', () {
      expect(flareCustomTypeError('Nausea'), isNull);
      expect(flareCustomTypeError('  Nausea  '), isNull);
      expect(flareCustomTypeError('Ménière'), isNull,
          reason: 'Unicode letters are letters');
    });

    test('an internal tab or newline → the one-word error '
        '(delta: whitespace is whitespace, not just spaces)', () {
      expect(flareCustomTypeError('brain\tfog'),
          flareCustomErrorOneWord);
      expect(flareCustomTypeError('brain\nfog'),
          flareCustomErrorOneWord);
    });

    test('an emoji-containing word → the letters-only error', () {
      expect(flareCustomTypeError('sick🤒'), flareCustomErrorLetters);
      expect(flareCustomTypeError('🔥'), flareCustomErrorLetters);
    });

    test('a hyphenated word → the letters-only error', () {
      expect(flareCustomTypeError('light-headed'),
          flareCustomErrorLetters);
    });

    test('the remaining blocklist words collide too: Pain, Fog, '
        'and the legacy severity Bad', () {
      expect(flareCustomTypeError('Pain'), flareCustomErrorTaken);
      expect(flareCustomTypeError('Fog'), flareCustomErrorTaken);
      expect(flareCustomTypeError('Bad'), flareCustomErrorTaken);
    });
  });

  group('kind sheet — the Custom tile', () {
    Future<void> pumpOpener(
      WidgetTester tester,
      void Function(BuildContext context) open,
    ) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => open(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('offers Tired and Custom, never Crash; tapping '
        'Custom reveals the input in place and commits nothing',
        (tester) async {
      final kinds = <String>[];
      await pumpOpener(
        tester,
        (context) => showCheckInKindSheet(
          context: context,
          onKind: (kind) async {
            kinds.add(kind);
            return true;
          },
          onJustLog: () async => true,
        ),
      );
      expect(find.text('Tired'), findsOneWidget);
      expect(find.text('Crash'), findsNothing);
      expect(find.text('Custom'), findsOneWidget);
      expect(find.text('Your word for it'), findsNothing);

      await tester.tap(find.text('Custom'));
      await tester.pumpAndSettle();
      // Input revealed IN PLACE; the presets and Just log this
      // are still there; nothing committed by the reveal.
      expect(find.text('Your word for it'), findsOneWidget);
      expect(find.text('Dizzy'), findsOneWidget);
      expect(find.text('Just log this'), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(kinds, isEmpty);
      expect(find.text('Flare day'), findsOneWidget,
          reason: 'the sheet is still open');
    });

    testWidgets('a pasted phrase is REFUSED wholesale by the '
        'formatter: the field is left unchanged, never '
        'strip-and-joined (Juno §2c rule 2, delta fix)',
        (tester) async {
      final kinds = <String>[];
      await pumpOpener(
        tester,
        (context) => showCheckInKindSheet(
          context: context,
          onKind: (kind) async {
            kinds.add(kind);
            return true;
          },
          onJustLog: () async => true,
        ),
      );
      await tester.tap(find.text('Custom'));
      await tester.pumpAndSettle();
      // Paste/enter a phrase into the EMPTY field through the
      // formatter path: the whole edit is refused, the field
      // stays empty — it does NOT become 'brainfog'.
      await tester.enterText(find.byType(TextField), 'brain fog');
      await tester.pump();
      var field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, '',
          reason: 'a spaced paste is refused, never joined');
      // A valid word lands; a later spaced edit is refused too
      // and leaves the valid word untouched.
      await tester.enterText(find.byType(TextField), 'brain');
      await tester.pump();
      field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'brain');
      await tester.enterText(find.byType(TextField), 'brain fog');
      await tester.pump();
      field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller!.text, 'brain',
          reason: 'the refused edit leaves the old value in place');
      expect(kinds, isEmpty);
    });

    testWidgets('tab and newline edits are refused through the '
        'formatter path too', (tester) async {
      await pumpOpener(
        tester,
        (context) => showCheckInKindSheet(
          context: context,
          onKind: (kind) async => true,
          onJustLog: () async => true,
        ),
      );
      await tester.tap(find.text('Custom'));
      await tester.pumpAndSettle();
      for (final spaced in ['brain\tfog', 'brain\nfog', ' brain']) {
        await tester.enterText(find.byType(TextField), spaced);
        await tester.pump();
        final field =
            tester.widget<TextField>(find.byType(TextField));
        expect(field.controller!.text, '',
            reason: 'edit ${spaced.replaceAll('\t', r'\t').replaceAll('\n', r'\n')} '
                'contains whitespace and must be refused');
      }
    });

    testWidgets('Done on an empty field errors in place without '
        'closing, and the helper line stays visible WITH the '
        'error showing (Juno §2c: always visible)', (tester) async {
      final kinds = <String>[];
      await pumpOpener(
        tester,
        (context) => showCheckInKindSheet(
          context: context,
          onKind: (kind) async {
            kinds.add(kind);
            return true;
          },
          onJustLog: () async => true,
        ),
      );
      await tester.tap(find.text('Custom'));
      await tester.pumpAndSettle();
      // Helper visible before any error.
      expect(find.text('One word only, up to 20 letters.'),
          findsOneWidget);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(find.text('Use one word only.'), findsOneWidget);
      // ...and STILL visible while the error shows (the old
      // InputDecoration.helperText vanished at exactly this
      // moment).
      expect(find.text('One word only, up to 20 letters.'),
          findsOneWidget);
      expect(find.text('Flare day'), findsOneWidget);
      expect(kinds, isEmpty);
    });

    testWidgets('amend sheet: a day whose current kind is a '
        'custom word shows that word on the Custom tile in the '
        'selected state (delta fix)', (tester) async {
      await pumpOpener(
        tester,
        (context) => showCheckInAmendSheet(
          context: context,
          showKindSection: true,
          currentKind: 'Nausea',
          onKind: (kind) async => true,
          showFlareAddSection: false,
          showGoodSection: false,
        ),
      );
      expect(find.text('Nausea'), findsOneWidget);
      final tile = tester.widget<CheckInSheetOption>(
        find.widgetWithText(CheckInSheetOption, 'Nausea'),
      );
      expect(tile.selected, isTrue,
          reason: 'the custom word is the selected kind');
      // No preset is selected, and the plain Custom label is
      // replaced by the word itself.
      expect(find.text('Custom'), findsNothing);
      for (final preset in ['Dizzy', 'Pain', 'Fog', 'Tired']) {
        final presetTile = tester.widget<CheckInSheetOption>(
          find.widgetWithText(CheckInSheetOption, preset),
        );
        expect(presetTile.selected, isFalse);
      }
    });

    testWidgets('a valid word commits exactly as typed through '
        'onKind', (tester) async {
      final kinds = <String>[];
      await pumpOpener(
        tester,
        (context) => showCheckInKindSheet(
          context: context,
          onKind: (kind) async {
            kinds.add(kind);
            return true;
          },
          onJustLog: () async => true,
        ),
      );
      await tester.tap(find.text('Custom'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Nausea');
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      expect(kinds, ['Nausea']);
    });
  });
}
