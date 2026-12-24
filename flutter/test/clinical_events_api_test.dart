import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/clinical_events_api.dart';
import 'package:tabs_lab/src/data/health_record_models.dart';
import 'package:tabs_lab/src/data/health_records_repository.dart';
import 'package:tabs_lab/src/data/patterns_cache_session.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

http.Response response(Object body, [int status = 200]) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);
Map<String, dynamic> row(
  String id, {
  int revision = 1,
  bool identity = false,
  String? clientId,
}) => {
  'id': id,
  'client_event_id': clientId ?? 'fixture-client-$id',
  'category': 'office_visit',
  'imaging_modality': null,
  'event_date': '2025-01-02',
  'tz_id': null,
  'start_at': null,
  'end_at': null,
  'duration_minutes': null,
  'effective_duration_minutes': null,
  'has_provider_identity': identity,
  'has_facility_identity': false,
  'source': 'manual',
  'revision': revision,
};
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({
      'auth_token': 'fixture-token',
      'user_email': 'fixture@test.invalid',
      'email_verified': 'true',
    });
    PatternsCacheSession.debugInProcessLocks = true;
    PatternsCacheSession.debugResetInProcessLocks();
  });
  tearDown(() {
    PatternsCacheSession.debugResetInProcessLocks();
    PatternsCacheSession.debugInProcessLocks = false;
  });

  test(
    'unsupported or unverified route never exposes tool capability',
    () async {
      var calls = 0;
      final backend = TabsBackend(
        client: MockClient((request) async {
          calls++;
          return response({}, 404);
        }),
      );
      expect(await ClinicalEventsApi.connect(backend: backend), isNull);
      expect(calls, 1);
      FlutterSecureStorage.setMockInitialValues({
        'auth_token': 'fixture-token',
        'user_email': 'fixture@test.invalid',
        'email_verified': 'false',
      });
      expect(await ClinicalEventsApi.connect(backend: backend), isNull);
      expect(calls, 1);
      backend.close();
    },
  );

  test(
    'pages all records, refuses stale revision, no private identity edit',
    () async {
      final requests = <http.Request>[];
      final backend = TabsBackend(
        client: MockClient((request) async {
          requests.add(request);
          if (request.url.path.endsWith('/mcp-grant')) {
            return response({'enabled': false, 'grant_version': 0});
          }
          if (request.method == 'GET') {
            final offset = request.url.queryParameters['offset'];
            final items = offset == '0'
                ? List.generate(200, (i) => row('r$i', identity: i == 0))
                : [row('last')];
            return response({'events': items, 'count': items.length});
          }
          if (request.method == 'PATCH') {
            return response({
              'error': 'CLINICAL_EVENT_REVISION_CONFLICT',
              'current_revision': 2,
            }, 409);
          }
          if (request.method == 'DELETE') {
            return response({
              'deleted': true,
              'revision': 2,
              'already_deleted': false,
            });
          }
          return response({}, 400);
        }),
      );
      final api = (await ClinicalEventsApi.connect(backend: backend))!;
      final rows = (await api.read()).records;
      expect(rows.length, 201);
      expect(rows.first.canEdit, isFalse);
      await expectLater(
        api.update(rows.first, rows.first.event),
        throwsA(isA<ClinicalEventException>()),
      );
      expect(requests.where((r) => r.method == 'PATCH'), isEmpty);
      await api.read();
      await expectLater(
        api.update(rows.last, rows.last.event),
        throwsA(
          isA<ClinicalEventException>().having(
            (e) => e.conflict,
            'conflict',
            true,
          ),
        ),
      );
      expect(jsonDecode(requests.last.body)['revision'], 1);
      await api.read();
      await api.delete(rows.first);
      expect(requests.last.method, 'DELETE');
      expect(jsonDecode(requests.last.body)['revision'], 1);
      api.dispose();
      backend.close();
    },
  );

  test(
    'same UUID and payload after unknown create; grant opt-in and revoke',
    () async {
      final bodies = <String>[];
      int version = 0;
      bool enabled = false;
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path.endsWith('/mcp-grant')) {
            if (request.method == 'PUT') {
              enabled = jsonDecode(request.body)['enabled'] as bool;
              version++;
            }
            return response({'enabled': enabled, 'grant_version': version});
          }
          if (request.method == 'GET') {
            return response({'events': [], 'count': 0});
          }
          bodies.add(request.body);
          if (bodies.length == 1) {
            throw http.ClientException('synthetic transport failure');
          }
          final payload = jsonDecode(request.body);
          return response({
            'event': row('new', clientId: payload['client_event_id'] as String),
            'replayed': true,
          });
        }),
      );
      final api = (await ClinicalEventsApi.connect(backend: backend))!;
      await api.read();
      final draft = HealthRecordDraft.completed(
        kind: HealthRecordKind.officeVisit,
        localDate: '2025-01-02',
        confirmedCompleted: true,
      );
      await expectLater(
        api.create(draft),
        throwsA(isA<ClinicalEventException>()),
      );
      await api.create(draft);
      expect(bodies.length, 2);
      expect(bodies.first, bodies.last);
      expect((await api.setGrant(true)).enabled, isTrue);
      expect((await api.setGrant(false)).enabled, isFalse);
      expect(version, 2);
      api.invalidate();
      await expectLater(api.read(), throwsA(isA<ClinicalEventException>()));
      api.dispose();
      backend.close();
    },
  );
  test(
    'affirmative live preserve capability protects opaque identities',
    () async {
      var supports = true;
      final mutations = <Map<String, dynamic>>[];
      final backend = TabsBackend(
        client: MockClient((request) async {
          if (request.url.path.endsWith('/mcp-grant')) {
            return response({
              'enabled': false,
              'grant_version': 0,
              'identity_preservation_supported': supports,
            });
          }
          if (request.method == 'GET') {
            return response({
              'events': [
                row('private', identity: true),
                {...row('both', identity: true), 'has_facility_identity': true},
              ],
              'count': 2,
            });
          }
          mutations.add(jsonDecode(request.body) as Map<String, dynamic>);
          return response({
            'event': {
              ...row(
                request.url.pathSegments.last,
                identity: true,
                revision: 2,
              ),
              'has_facility_identity': request.url.pathSegments.last == 'both',
            },
          });
        }),
      );
      final api = (await ClinicalEventsApi.connect(backend: backend))!;
      final records = (await api.read()).records;
      expect(api.supportsIdentityPreservation, isTrue);
      expect(
        records.first.canEditWith(api.supportsIdentityPreservation),
        isTrue,
      );
      await api.update(records.first, records.first.event);
      expect(mutations.single['preserve_provider_identity'], true);
      expect(mutations.single.containsKey('provider'), isFalse);
      expect(mutations.single.containsKey('facility'), isFalse);
      expect(
        mutations.single.containsKey('preserve_facility_identity'),
        isFalse,
      );
      await api.read();
      await api.update(records.last, records.last.event);
      expect(mutations.last['preserve_provider_identity'], true);
      expect(mutations.last['preserve_facility_identity'], true);
      await api.read();
      supports = false;
      await expectLater(
        api.update(records.first, records.first.event),
        throwsA(
          isA<ClinicalEventException>().having(
            (e) => e.code,
            'code',
            'identity_unsupported',
          ),
        ),
      );
      expect(mutations.length, 2);
      expect(api.supportsIdentityPreservation, isFalse);
      api.dispose();
      backend.close();
    },
  );
}
