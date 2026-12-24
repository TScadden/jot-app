import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(HealthConnectService.channelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = HealthConnectService(channel: channel);

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('confirmed records and absence remain distinguishable', () async {
    final seen = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      seen.add(call);
      return {'oura', 'withings'}.contains(call.arguments['source'])
          ? 'detected' : 'noData';
    });
    expect(await service.readRecentTrackerEvidence('oura'),
        RecentTrackerEvidence.detected);
    expect(await service.readRecentTrackerEvidence('garmin'),
        RecentTrackerEvidence.noData);
    expect(await service.readRecentTrackerEvidence('withings'),
        RecentTrackerEvidence.detected);
    expect(seen.last.arguments, {'source': 'withings'});
    expect(seen.map((call) => call.method),
        everyElement('readRecentTrackerEvidence'));
    expect(seen.first.arguments, {'source': 'oura'});
  });

  test('failed or unavailable queries never imply a verified source', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'UNAVAILABLE');
    });
    expect(await service.readRecentTrackerEvidence('googleHealth'),
        RecentTrackerEvidence.unverified);
    messenger.setMockMethodCallHandler(channel, (call) async {
      fail('Invalid source key must not enter native code.');
    });
    expect(await service.readRecentTrackerEvidence('unknown'),
        RecentTrackerEvidence.unverified);
  });
}
