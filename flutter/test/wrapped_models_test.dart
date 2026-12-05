import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';

/// Tabs Wrapped payload models (DESIGN §9): parsing of the exact
/// server schema — including share-variant fields and the
/// shareable flag — plus the per-topic color field table (SPEC
/// design of record; ACCEPTANCE F-10 shape).

Map<String, dynamic> _cardJson({
  String cardId = 'heart',
  String fieldId = 'g4',
  bool shareable = true,
  Map<String, dynamic> extra = const {},
}) {
  return {
    'cardId': cardId,
    'streamId': cardId,
    'fieldId': fieldId,
    'kicker': 'YOUR HEART, THE HEADLINER',
    'heroValue': '1,830',
    'heroUnit': null,
    'heroLabel': 'heart-rate spikes this year',
    'body': 'Your heart crossed 100 bpm about 25 times a day.',
    'rows': [
      {'label': 'Time over 100 bpm', 'value': '135 hours'},
      {'label': 'Highest peak', 'value': '199 bpm, Nov 5'},
    ],
    'forScale': 'That is the racing-heart time of about 34 marathons.',
    'sourceLine': 'Estimated from your measured days.',
    'shareable': shareable,
    ...extra,
  };
}

void main() {
  group('WrappedCard.fromJson (§9 schema)', () {
    test('parses every face field', () {
      final card = WrappedCard.fromJson(_cardJson());
      expect(card.cardId, 'heart');
      expect(card.streamId, 'heart');
      expect(card.fieldId, 'g4');
      expect(card.kicker, 'YOUR HEART, THE HEADLINER');
      expect(card.heroValue, '1,830');
      expect(card.heroUnit, isNull);
      expect(card.heroLabel, 'heart-rate spikes this year');
      expect(card.rows, hasLength(2));
      expect(card.rows.first.label, 'Time over 100 bpm');
      expect(card.rows.first.value, '135 hours');
      expect(card.forScale, contains('marathons'));
      expect(card.sourceLine, 'Estimated from your measured days.');
      expect(card.shareable, isTrue);
      expect(card.hasShareVariant, isFalse);
    });

    test('nullable forScale / sourceLine stay null (never "")', () {
      final card = WrappedCard.fromJson(_cardJson(extra: {
        'forScale': null,
        'sourceLine': null,
      }));
      expect(card.forScale, isNull);
      expect(card.sourceLine, isNull);
    });

    test('rows are capped at 4 (the §9 contract)', () {
      final card = WrappedCard.fromJson(_cardJson(extra: {
        'rows': [
          for (var i = 0; i < 7; i++) {'label': 'r$i', 'value': '$i'},
        ],
      }));
      expect(card.rows, hasLength(4));
    });

    test('share variant fields parse and substitute on share', () {
      final card = WrappedCard.fromJson(_cardJson(
        cardId: 'regimen',
        fieldId: 'g9',
        extra: {
          'shareBody': '262 doses logged this year.',
          'shareRows': [
            {'label': 'Doses logged', 'value': '262'},
          ],
        },
      ));
      expect(card.hasShareVariant, isTrue);
      final share = card.shareVariant;
      // The share form carries the payload's redacted variant;
      // the in-app form is untouched (D-3: the app never decides
      // redaction, it renders the variant it is handed).
      expect(share.body, '262 doses logged this year.');
      expect(share.rows.single.label, 'Doses logged');
      expect(card.body, contains('crossed 100 bpm'));
      expect(share.heroValue, card.heroValue);
      expect(share.fieldId, card.fieldId);
    });

    test('a card without share fields shares as itself', () {
      final card = WrappedCard.fromJson(_cardJson());
      expect(identical(card.shareVariant, card), isTrue);
    });

    test('shareable defaults false when the field is absent', () {
      final json = _cardJson()..remove('shareable');
      expect(WrappedCard.fromJson(json).shareable, isFalse);
    });
  });

  group('J-1.2 fail-safe for redacted cards (C-A4)', () {
    Map<String, dynamic> redactedJson(
      String cardId, {
      Map<String, dynamic> extra = const {},
    }) =>
        _cardJson(cardId: cardId, fieldId: 'g9', extra: extra);

    final fullVariant = <String, dynamic>{
      'shareBody': 'Redacted share body.',
      'shareRows': [
        {'label': 'Total', 'value': '3'},
      ],
    };

    test('regimen WITH a complete variant is shareable', () {
      final card = WrappedCard.fromJson(
          redactedJson('regimen', extra: fullVariant));
      expect(card.requiresShareVariant, isTrue);
      expect(card.hasCompleteShareVariant, isTrue);
      expect(card.isShareable, isTrue);
    });

    test('regimen with NO variant fields is NOT shareable — '
        'never falls back to the in-app form', () {
      final card = WrappedCard.fromJson(redactedJson('regimen'));
      expect(card.shareable, isTrue); // the payload flag alone…
      expect(card.isShareable, isFalse); // …does not carry it
    });

    test('regimen with only shareBody (shareRows absent) is NOT '
        'shareable', () {
      final card = WrappedCard.fromJson(redactedJson('regimen',
          extra: {'shareBody': 'Redacted share body.'}));
      expect(card.hasShareVariant, isTrue);
      expect(card.hasCompleteShareVariant, isFalse);
      expect(card.isShareable, isFalse);
    });

    test('regimen with only shareRows (shareBody absent) is NOT '
        'shareable', () {
      final card = WrappedCard.fromJson(redactedJson('regimen', extra: {
        'shareRows': [
          {'label': 'Total', 'value': '3'},
        ],
      }));
      expect(card.hasCompleteShareVariant, isFalse);
      expect(card.isShareable, isFalse);
    });

    test('regimen with an EMPTY shareRows list is NOT shareable',
        () {
      final card = WrappedCard.fromJson(redactedJson('regimen', extra: {
        'shareBody': 'Redacted share body.',
        'shareRows': <dynamic>[],
      }));
      expect(card.hasCompleteShareVariant, isFalse);
      expect(card.isShareable, isFalse);
    });

    test('every mined_* card is under the same fail-safe', () {
      for (final id in [
        'mined_er',
        'mined_imaging',
        'mined_procedures',
        'mined_hospital',
        'mined_iv',
      ]) {
        final bare = WrappedCard.fromJson(redactedJson(id));
        expect(bare.requiresShareVariant, isTrue, reason: id);
        expect(bare.isShareable, isFalse, reason: id);
        final full = WrappedCard.fromJson(
            redactedJson(id, extra: fullVariant));
        expect(full.isShareable, isTrue, reason: id);
      }
    });

    test('a non-redacted card needs no variant to share', () {
      final card = WrappedCard.fromJson(_cardJson());
      expect(card.requiresShareVariant, isFalse);
      expect(card.isShareable, isTrue);
    });

    test('the payload shareable flag still gates redacted cards '
        'with a complete variant', () {
      final card = WrappedCard.fromJson(_cardJson(
        cardId: 'regimen',
        fieldId: 'g9',
        shareable: false,
        extra: fullVariant,
      ));
      expect(card.hasCompleteShareVariant, isTrue);
      expect(card.isShareable, isFalse);
    });
  });

  group('WrappedPayload.fromJson', () {
    test('parses the deck envelope', () {
      final payload = WrappedPayload.fromJson({
        'userId': 'u1',
        'year': 2026,
        'tier': 1,
        'generatedAt': 1798761600000,
        'partial': false,
        'windowStart': '2026-03-07',
        'windowEnd': '2026-12-31',
        'cards': [
          _cardJson(cardId: 'framing', fieldId: 'g1'),
          _cardJson(cardId: 'heart', fieldId: 'g4'),
          _cardJson(cardId: 'closing', fieldId: 'g12'),
        ],
      });
      expect(payload.userId, 'u1');
      expect(payload.year, 2026);
      expect(payload.tier, 1);
      expect(payload.partial, isFalse);
      expect(payload.windowStart, '2026-03-07');
      expect(payload.cards, hasLength(3));
      expect(payload.cards.map((c) => c.cardId),
          ['framing', 'heart', 'closing']);
    });
  });

  group('per-topic color fields (SPEC table, F-10)', () {
    test('all 13 fields exist with the table stops', () {
      expect(kWrappedFields.keys.toSet(), {
        'g1', 'g2', 'g3', 'g4', 'g5', 'g6',
        'g7', 'g8', 'g9', 'g10', 'g11', 'g12', 'g13',
      });
      // g13 is the water field, added by the water intake package
      // (MERGE-CHECKLIST g13 palette).
      expect(kWrappedFields['g13']!.stops,
          [const Color(0xFF082F49), const Color(0xFF0369A1), const Color(0xFF22D3EE)]);
      expect(kWrappedFields['g4']!.stops,
          [const Color(0xFF500724), const Color(0xFFBE123C), const Color(0xFFFB7185)]);
      expect(kWrappedFields['g5']!.stops,
          [const Color(0xFF172554), const Color(0xFF1D4ED8), const Color(0xFF38BDF8)]);
      expect(kWrappedFields['g1']!.stops,
          [const Color(0xFF1E0A3C), const Color(0xFF5B21B6), const Color(0xFF9333EA)]);
    });

    test('different topics never share a field gradient', () {
      final seen = <String>{};
      for (final field in kWrappedFields.values) {
        final sig = field.stops.map((c) => c.toARGB32()).join(',');
        expect(seen.add(sig), isTrue,
            reason: '${field.id} duplicates another field');
      }
    });

    test('g8 is the one dark-text field (prototype .g8)', () {
      expect(kWrappedFields['g8']!.darkText, isTrue);
      for (final entry in kWrappedFields.entries) {
        if (entry.key != 'g8') expect(entry.value.darkText, isFalse);
      }
    });

    test('unknown fieldId falls back to the framing field', () {
      expect(wrappedFieldFor('nope').id, 'g1');
      expect(wrappedFieldFor(null).id, 'g1');
    });
  });

  test('ship marker is the ruled string', () {
    expect(kTabsWrappedMarker, 'tabsWrapped');
  });
}
