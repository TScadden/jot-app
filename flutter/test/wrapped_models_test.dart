import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/wrapped/wrapped_models.dart';

/// Tabs Wrapped payload models (DESIGN §9): parsing of the exact
/// server schema — including share-variant fields and the
/// shareable flag — plus the shared carousel palette.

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
      final card = WrappedCard.fromJson(
        _cardJson(extra: {'forScale': null, 'sourceLine': null}),
      );
      expect(card.forScale, isNull);
      expect(card.sourceLine, isNull);
    });

    test('rows are capped at 4 (the §9 contract)', () {
      final card = WrappedCard.fromJson(
        _cardJson(
          extra: {
            'rows': [
              for (var i = 0; i < 7; i++) {'label': 'r$i', 'value': '$i'},
            ],
          },
        ),
      );
      expect(card.rows, hasLength(4));
    });

    test('share variant fields parse and substitute on share', () {
      final card = WrappedCard.fromJson(
        _cardJson(
          cardId: 'regimen',
          fieldId: 'g9',
          extra: {
            'shareBody': '262 doses logged this year.',
            'shareRows': [
              {'label': 'Doses logged', 'value': '262'},
            ],
          },
        ),
      );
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
    }) => _cardJson(cardId: cardId, fieldId: 'g9', extra: extra);

    final fullVariant = <String, dynamic>{
      'shareBody': 'Redacted share body.',
      'shareRows': [
        {'label': 'Total', 'value': '3'},
      ],
    };

    test('regimen WITH a complete variant is shareable', () {
      final card = WrappedCard.fromJson(
        redactedJson('regimen', extra: fullVariant),
      );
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
      final card = WrappedCard.fromJson(
        redactedJson('regimen', extra: {'shareBody': 'Redacted share body.'}),
      );
      expect(card.hasShareVariant, isTrue);
      expect(card.hasCompleteShareVariant, isFalse);
      expect(card.isShareable, isFalse);
    });

    test('regimen with only shareRows (shareBody absent) is NOT '
        'shareable', () {
      final card = WrappedCard.fromJson(
        redactedJson(
          'regimen',
          extra: {
            'shareRows': [
              {'label': 'Total', 'value': '3'},
            ],
          },
        ),
      );
      expect(card.hasCompleteShareVariant, isFalse);
      expect(card.isShareable, isFalse);
    });

    test('regimen with an EMPTY shareRows list is NOT shareable', () {
      final card = WrappedCard.fromJson(
        redactedJson(
          'regimen',
          extra: {
            'shareBody': 'Redacted share body.',
            'shareRows': <dynamic>[],
          },
        ),
      );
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
        final full = WrappedCard.fromJson(redactedJson(id, extra: fullVariant));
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
      final card = WrappedCard.fromJson(
        _cardJson(
          cardId: 'regimen',
          fieldId: 'g9',
          shareable: false,
          extra: fullVariant,
        ),
      );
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
      expect(payload.cards.map((c) => c.cardId), [
        'framing',
        'heart',
        'closing',
      ]);
    });
  });

  group('uniform Wrapped swirl fields', () {
    test('all original field ids and the labs field resolve', () {
      expect(kWrappedFields.keys.toSet(), {
        'g1',
        'g2',
        'g3',
        'g4',
        'g5',
        'g6',
        'g7',
        'g8',
        'g9',
        'g10',
        'g11',
        'g12',
        'g13',
        'g14',
        'g15',
        'g16',
        'g17',
        'g18',
      });
      for (final id in kWrappedFields.keys) {
        expect(wrappedFieldFor(id).id, id);
      }
    });

    test('every field shares the carousel swirl on deep navy', () {
      final swirl = wrappedFieldFor('g1').swirl;
      expect(swirl.baseColor, const Color(0xFF080E1A));
      expect(swirl.coverAsset, 'assets/wrapped/swirl_cover.webp');
      expect(swirl.topicAsset, 'assets/wrapped/swirl_topic.webp');
      for (final field in kWrappedFields.values) {
        expect(field.swirl, same(swirl), reason: field.id);
      }
    });

    test('every field uses cream text', () {
      for (final field in kWrappedFields.values) {
        expect(field.textColor, const Color(0xFFF5F0E6), reason: field.id);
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
  test(
    'clinical deck uses explicit server coverage and preserves exact hero',
    () {
      final cards = [
        _cardJson(
          cardId: 'labs_enhanced',
          fieldId: 'g15',
          extra: {'heroValue': '27', 'heroLabel': 'lab results recorded'},
        ),
        _cardJson(
          cardId: 'healthcare_visits',
          fieldId: 'g16',
          extra: {'heroValue': '3'},
        ),
        _cardJson(cardId: 'imaging', fieldId: 'g17', extra: {'heroValue': '2'}),
        _cardJson(
          cardId: 'appointment_rhythm',
          fieldId: 'g18',
          extra: {'heroValue': '8'},
        ),
      ];
      final coverage = {
        'clinical_events': {
          'status': 'confirmed',
          'events_on_record': 5,
          'first_event_date': '2025-01-02',
          'last_event_date': '2025-01-12',
        },
        'labs_insights': {
          'status': 'confirmed',
          'reports_on_record': 2,
          'first_lab_date': '2025-01-02',
          'last_lab_date': '2025-02-01',
        },
        'logged_events_in_window': 5,
        'visit_events_in_window': 3,
      };
      final deck = WrappedPayload.fromJson({
        'cards': cards,
        'clinicalCoverage': coverage,
      });
      expect(deck.cards.map((v) => v.field.id), ['g15', 'g16', 'g17', 'g18']);
      expect(deck.cards.first.heroValue, '27');
      expect(deck.cards.first.heroLabel, 'lab results recorded');
      expect(deck.clinicalCoverage?.firstLabDate, '2025-01-02');
      expect(WrappedPayload.fromJson({'cards': cards}).cards, isEmpty);

      final unavailable = {
        ...coverage,
        'clinical_events': {'status': 'unavailable'},
        'labs_insights': {'status': 'unavailable'},
      };
      expect(
        WrappedPayload.fromJson({
          'cards': cards,
          'clinicalCoverage': unavailable,
        }).cards,
        isEmpty,
      );
      final zero = {
        ...coverage,
        'logged_events_in_window': 0,
        'visit_events_in_window': 0,
      };
      final zeroDeck = WrappedPayload.fromJson({
        'cards': cards,
        'clinicalCoverage': zero,
      });
      expect(zeroDeck.cards.map((v) => v.cardId), ['labs_enhanced']);
      expect(
        WrappedPayload.fromJson({
          'cards': [
            _cardJson(
              cardId: 'labs_enhanced',
              fieldId: 'g15',
              extra: {'heroValue': '0'},
            ),
          ],
          'clinicalCoverage': coverage,
        }).cards,
        isEmpty,
      );
    },
  );
  test('clinical cards never fall back to private face for sharing', () {
    for (final (index, cardId) in [
      'labs_enhanced',
      'healthcare_visits',
      'imaging',
      'appointment_rhythm',
    ].indexed) {
      final fieldId = 'g${15 + index}';
      final raw = _cardJson(
        cardId: cardId,
        fieldId: fieldId,
        extra: {
          'body': 'Synthetic private face',
          'rows': [
            {'label': 'Private test detail', 'value': 'fixture only'},
          ],
        },
      );
      final missing = WrappedCard.fromJson(raw);
      expect(missing.isShareable, isFalse);
      expect(missing.shareVariant.body, isEmpty);
      expect(missing.shareVariant.rows, isEmpty);
      expect(
        WrappedCard.fromJson({...raw, 'shareBody': 'Count only'}).isShareable,
        isFalse,
      );
      expect(
        WrappedCard.fromJson({
          ...raw,
          'shareRows': [
            {'label': 'Events', 'value': '3'},
          ],
        }).isShareable,
        isFalse,
      );
      final share = WrappedCard.fromJson({
        ...raw,
        'shareBody': 'Count only',
        'shareRows': [
          {'label': 'Events', 'value': '3'},
        ],
      });
      expect(share.isShareable, isTrue);
      expect(share.shareVariant.body, 'Count only');
      expect(share.shareVariant.rows.single.label, 'Events');
      expect(share.shareVariant.rows.single.value, '3');
      expect(
        share.shareVariant.rows.any((r) => r.label.contains('Private')),
        isFalse,
      );
    }
  });
  test('clinical card identifiers and glyph fields must match before show or share', () {
    final coverage = {
      'clinical_events': {'status': 'confirmed', 'events_on_record': 3},
      'labs_insights': {'status': 'confirmed', 'reports_on_record': 2},
      'logged_events_in_window': 3,
      'visit_events_in_window': 1,
    };
    final wrongField = _cardJson(
      cardId: 'labs_enhanced',
      fieldId: 'g2',
      extra: {
        'shareBody': 'Count only',
        'shareRows': [
          {'label': 'Events', 'value': '3'},
        ],
      },
    );
    final unknownId = _cardJson(
      cardId: 'unknown_clinical',
      fieldId: 'g16',
      extra: {
        'shareBody': 'Count only',
        'shareRows': [
          {'label': 'Events', 'value': '3'},
        ],
      },
    );
    for (final raw in [wrongField, unknownId]) {
      final card = WrappedCard.fromJson(raw);
      expect(card.isShareable, isFalse);
      expect(card.shareVariant.body, isEmpty);
      expect(card.shareVariant.rows, isEmpty);
    }
    expect(
      WrappedPayload.fromJson({
        'cards': [wrongField, unknownId],
        'clinicalCoverage': coverage,
      }).cards,
      isEmpty,
    );
  });
}
