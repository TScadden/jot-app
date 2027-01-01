import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/features/settings/optional_analytics_link.dart';
import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/analytics_consent.dart';
import 'package:tabs_lab/src/data/first_party_analytics_config.dart';
import 'package:tabs_lab/src/data/first_party_analytics_transport.dart';
import 'package:tabs_lab/src/data/settings_store.dart';

class _RealHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(Analytics.resetForTesting);

  test('both environments strictly segregated and source held off', () {
    expect(FirstPartyAnalyticsConfig.enabled, isFalse);
    expect(FirstPartyAnalyticsTransport.fromBuild(), isNull);
    Uri? resolve(String environment,{String staging='analytics-stage.example.test',
      String prod='analytics-prod.example.test',String? sOrigin}) =>
        FirstPartyAnalyticsConfig.checkOrigins(environment:environment,
          stagingHost:staging, stagingOrigin:sOrigin ?? 'https://$staging',
          productionHost:prod, productionOrigin:'https://$prod',
          stagingApiHost:'api-stage.example.test');
    expect(resolve('staging')?.host,'analytics-stage.example.test');
    expect(resolve('production')?.host,'analytics-prod.example.test');
    expect(resolve('staging',staging:'api.jottracker.com'),isNull);
    expect(resolve('staging',staging:'api-stage.example.test'),isNull);
    expect(resolve('staging',staging:'analytics-prod.example.test'),isNull);
    expect(resolve('staging',sOrigin:'https://analytics-stage.example.test/path'),isNull);
    expect(resolve('staging',sOrigin:'https://analytics-stage.example.test:8443'),isNull);
    expect(resolve('lab'),isNull);
  });

  testWidgets('optional onboarding choice is separate and decline stays usable', (tester) async {
    final mem=<String,String>{};
    final settings=SettingsStore.withStorage(read:(k)async=>mem[k],
      write:(k,v)async{mem[k]=v;},delete:(k)async{mem.remove(k);});
    final controller=AnalyticsConsentController(settings:settings,
      sessionGeneration:()async=>null);
    await controller.bootstrap();
    var continued=false;
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:Column(children:[
      OptionalAnalyticsLink(preAccount:true,controller:controller),
      TextButton(onPressed:()=>continued=true,child:const Text('Continue setup')),
    ]))));
    await tester.tap(find.text('Usage analytics (optional)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep off / turn off'));
    await tester.pumpAndSettle();
    expect(await controller.anonymousEnabled(),isFalse);
    await tester.tap(find.text('Continue setup'));
    expect(continued,isTrue);
    await tester.tap(find.text('Usage analytics (optional)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow optional analytics'));
    await tester.pumpAndSettle();
    expect(await controller.anonymousEnabled(),isTrue);
  });

  test('actual source transport: explicit anonymous grant, minimized wire, reversible controls and no stale replay',
      () async {
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4,0);
      final requests = <({String path, Map<String,List<String>> headers,
          Map<String,dynamic> body})>[];
      final capture = List.filled(43,'c').join();
      final revoke = List.filled(43,'r').join();
      final pass = List.filled(43,'p').join();
      var passUsed = false;
      var revokeUnavailable = false;
      var didRevoke = false;
      final eventObserved = Completer<void>();
      server.listen((req) async {
        final headers = <String,List<String>>{};
        req.headers.forEach((k,v)=>headers[k]=List.of(v));
        final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map<String,dynamic>;
        requests.add((path:req.uri.path,headers:headers,body:body));
        req.response.headers.contentType=ContentType.json;
        if (req.uri.path.endsWith('/enroll')) {
          if (passUsed || req.headers.value('x-analytics-enrollment') != pass) {
            req.response.statusCode=403; req.response.write('{}');
          } else {
            passUsed=true;
            req.response.statusCode=201;
            req.response.write(jsonEncode({'captureToken':capture,'revokeToken':revoke}));
          }
        } else if (req.uri.path.endsWith('/events')) {
          req.response.statusCode=didRevoke ? 403 : 202;
          req.response.write('{"aggregated":1}');
          if (!eventObserved.isCompleted) eventObserved.complete();
        } else if (revokeUnavailable) {
          req.response.statusCode=503; req.response.write('{}');
        } else {
          didRevoke=true;
          req.response.write('{"captureStopped":true}');
        }
        await req.response.close();
      });
      final mem = <String,String>{};
      final settings = SettingsStore.withStorage(
        read:(k)async=>mem[k],write:(k,v)async{mem[k]=v;},
        delete:(k)async{mem.remove(k);});
      String? disk;
      FirstPartyAnalyticsTransport transport() =>
        FirstPartyAnalyticsTransport.forLoopbackTest(
          origin:Uri.parse('http://127.0.0.1:${server.port}'),
          read:()async=>disk,write:(v)async{disk=v;},
          delete:()async{disk=null;});
      final client=transport();
      int? generation;
      final controller=AnalyticsConsentController(settings:settings,
        sessionGeneration:()async=>generation,transport:client);
      try {
        mem[SettingsStore.usageAnalyticsConsentKey]='v1:0:granted';
        await controller.bootstrap();
        expect(await controller.anonymousEnabled(),isFalse);
        Analytics.capture(AnalyticsEvent.onboardingStepCompleted,properties:{'step':'consent'});
        await Future<void>.delayed(Duration.zero);
        expect(requests,isEmpty);
        expect(await controller.setAnonymousChoice(true),isFalse);
        expect(requests,isEmpty);
        expect(await controller.setAnonymousChoice(true,enrollmentPass:pass),isTrue);
        Analytics.capture(AnalyticsEvent.onboardingStepCompleted,properties:{
          'step':'consent','notes':'CANARY_HEALTH','account_id':'CANARY_ACCOUNT',
          'app_version':'1.2.3','premium':true});
        await eventObserved.future.timeout(const Duration(seconds:5));
        expect(requests[1].body,{'events':[{'event':'onboarding_step_completed',
          'properties':{'step':'consent'}}]});
        expect(requests[0].headers['x-analytics-enrollment'],[pass]);
        expect(requests[1].headers['x-analytics-capture'],[capture]);
        expect(disk,isNot(contains(pass)));
        expect(jsonDecode(disk!)['scope'],'anonymous');
        // A new account invalidates anonymous scope before capture.
        generation=7;
        revokeUnavailable=true;
        final mismatch=transport();
        expect(await mismatch.restore(consent:true,scope:'local:7'),isFalse);
        expect(mismatch.hasActiveGrant,isFalse);
        expect(jsonDecode(disk!)['capture'],isNull);
        expect(jsonDecode(disk!)['scope'],isNull);
        Analytics.capture(AnalyticsEvent.coachOpened);
        await controller.setAnonymousChoice(false);
        expect(Analytics.gateOpenForTesting,isFalse);
        await client.revoke(); // wait for serialized pending revoke attempts.
        expect(disk,isNotNull);
        expect(jsonDecode(disk!)['capture'],isNull);
        expect(jsonDecode(disk!)['revoke'],revoke);
        final restarted=transport();
        expect(await restarted.restore(consent:false),isFalse);
        expect(restarted.hasActiveGrant,isFalse);
        revokeUnavailable=false;
        expect(await restarted.restore(consent:false),isFalse);
        expect(didRevoke,isTrue);
        expect(disk,isNull);
        expect(await controller.setChoice(true,enrollmentPass:pass),isFalse);
        Analytics.capture(AnalyticsEvent.appOpened);
        await Future<void>.delayed(const Duration(milliseconds:20));
        expect(requests.where((r)=>r.path.endsWith('/events')).length,1);
        const allowed={'host','connection','content-type','content-length','accept',
          'x-analytics-enrollment','x-analytics-capture','x-analytics-revoke'};
        for(final r in requests){
          expect(r.headers.keys.every(allowed.contains),isTrue);
          expect(jsonEncode(r.body),isNot(contains('CANARY')));
          expect(r.path.contains('?'),isFalse);
        }
      } finally {
        await server.close(force:true);
      }
    },_RealHttpOverrides());
  });
}
