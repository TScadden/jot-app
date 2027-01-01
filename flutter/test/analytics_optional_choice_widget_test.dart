import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/analytics.dart';
import 'package:tabs_lab/src/data/analytics_consent.dart';
import 'package:tabs_lab/src/data/settings_store.dart';
import 'package:tabs_lab/src/features/settings/optional_analytics_link.dart';

void main() {
  tearDown(Analytics.resetForTesting);
  testWidgets('optional onboarding choice is separate and decline stays usable', (tester) async {
    Analytics.resetForTesting(); // establish transitions in this widget test zone
    final mem=<String,String>{};
    final settings=SettingsStore.withStorage(read:(k)async=>mem[k],
      write:(k,v)async{mem[k]=v;},delete:(k)async{mem.remove(k);});
    final controller=AnalyticsConsentController(settings:settings,
      sessionGeneration:()async=>null);
    var continued=false;
    await tester.pumpWidget(MaterialApp(home:Scaffold(body:Column(children:[
      OptionalAnalyticsLink(preAccount:true,controller:controller),
      TextButton(onPressed:()=>continued=true,child:const Text('Continue setup')),
    ]))));
    await tester.tap(find.text('Usage analytics (optional)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep off / turn off'));
    await tester.pumpAndSettle();
    expect(mem[SettingsStore.anonymousAnalyticsConsentKey],endsWith(':declined'));
    await tester.tap(find.text('Continue setup'));
    expect(continued,isTrue);
    await tester.tap(find.text('Usage analytics (optional)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow optional analytics'));
    await tester.pumpAndSettle();
    expect(mem[SettingsStore.anonymousAnalyticsConsentKey],endsWith(':granted'));
  });

}
