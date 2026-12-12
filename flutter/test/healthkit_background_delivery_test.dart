import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';

const _channel =
    MethodChannel('com.notel.notel.playground.flutter/health_connect');
const _codec = StandardMethodCodec();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
    _channel.setMethodCallHandler(null);
  });

  Future<void> sendWake(Object? payload) async {
    final reply = await messenger.handlePlatformMessage(
      _channel.name,
      _codec.encodeMethodCall(MethodCall('onBackgroundHealthUpdate', payload)),
      null,
    );
    expect(reply, isNotNull);
    expect(_codec.decodeEnvelope(reply!), isNull);
  }

  group('HealthKit background delivery', () {
    void testWrapper(
      String method,
      Future<Map<String, dynamic>?> Function(HealthConnectService) invoke,
      Map<String, dynamic> payload,
    ) {
      test('$method invokes the channel and decodes the reply', () async {
        final calls = <String>[];
        messenger.setMockMethodCallHandler(_channel, (call) async {
          calls.add(call.method);
          expect(call.arguments, isNull);
          return payload;
        });
        final service = HealthConnectService(
          channel: _channel,
          isIOSOverride: true,
        );

        expect(await invoke(service), payload);
        expect(calls, [method]);
      });
    }

    testWrapper(
      'startBackgroundDelivery',
      (service) => service.startBackgroundDelivery(),
      const {
        'enabled': true,
        'types': {'workout': true, 'sleepAnalysis': false},
      },
    );
    testWrapper(
      'stopBackgroundDelivery',
      (service) => service.stopBackgroundDelivery(),
      const {'enabled': false},
    );
    testWrapper(
      'getBackgroundDeliveryStatus',
      (service) => service.getBackgroundDeliveryStatus(),
      const {'enabled': true},
    );
    testWrapper(
      'getEarliestAuthorizedSampleDate',
      (service) => service.getEarliestAuthorizedSampleDate(),
      const {
        'supported': true,
        'earliestByType': {'workout': 1767225600000},
      },
    );

    test('wrappers return null without calling the channel on Android',
        () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(_channel, (call) async {
        calls.add(call.method);
        return null;
      });
      final service = HealthConnectService(
        channel: _channel,
        isIOSOverride: false,
      );

      expect(await service.startBackgroundDelivery(), isNull);
      expect(await service.stopBackgroundDelivery(), isNull);
      expect(await service.getBackgroundDeliveryStatus(), isNull);
      expect(await service.getEarliestAuthorizedSampleDate(), isNull);
      expect(calls, isEmpty);
    });

    test('a native wake reaches the callback with its payload intact',
        () async {
      final service = HealthConnectService(
        channel: _channel,
        isIOSOverride: true,
      );
      final received = <Map<String, dynamic>>[];
      service.onBackgroundHealthUpdate = received.add;
      const payload = {
        'type': 'workout',
        'newSampleCount': 2,
        'latestEndMs': 1767225600000,
      };
      const emptyDelta = {
        'type': 'sleepAnalysis',
        'newSampleCount': 0,
        'latestEndMs': null,
      };

      await sendWake(payload);
      await sendWake(emptyDelta);

      expect(received, [payload, emptyDelta]);
    });

    test('malformed native wakes return successfully without a callback',
        () async {
      final service = HealthConnectService(
        channel: _channel,
        isIOSOverride: true,
      );
      final received = <Map<String, dynamic>>[];
      service.onBackgroundHealthUpdate = received.add;

      await sendWake('workout');
      await sendWake(const {'type': 'workout', 'newSampleCount': 0});
      await sendWake(const {
        'type': 'workout',
        'newSampleCount': -1,
        'latestEndMs': null,
      });

      expect(received, isEmpty);
    });
  });
}
