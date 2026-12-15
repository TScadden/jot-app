import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:tabs_lab/src/data/med_scan.dart';
import 'package:tabs_lab/src/data/med_scan_store.dart';
import 'package:tabs_lab/src/features/tools/med_scan_screen.dart';

const _pharmacyCode = '8057812469307516';
const _packageCode = '312345678905';
const _pharmacyMessage =
    'This barcode does not contain a drug code we can look up. Barcode lookup works with the barcode on the original drug package. For a pharmacy label, try a label photo.';
const _lookupUnavailable =
    'We could not complete the barcode lookup. Try again or add the medication manually.';
const _barcodeNoMatch =
    'We could not identify this medication from the barcode. You can add it manually.';
const _labelNoMatch =
    'We could not identify this medication. Add it manually — any text we could read is already filled in.';

void main() {
  testWidgets('pharmacy code skips HTTP and offers a direct label photo route', (
    tester,
  ) async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response('{}', 404);
    });
    await _openScanner(tester, MedScanScreen(
      store: _seenStore(),
      lookupService: DrugLookupService(client: client),
    ));

    _detect(tester, _pharmacyCode);
    await tester.pumpAndSettle();

    expect(requests, isEmpty);
    expect(find.text(_pharmacyMessage), findsOneWidget);
    expect(find.text('Add manually'), findsOneWidget);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Use label photo'));
    await tester.pumpAndSettle();
    expect(find.text('Take a photo of the label'), findsOneWidget);
    expect(find.byType(MobileScanner), findsNothing);
    expect(requests, isEmpty);
  });

  testWidgets('a rate-limited lookup can retry the same barcode without rescanning', (
    tester,
  ) async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response('{}', requests.length == 1 ? 429 : 404);
    });
    await _openScanner(tester, MedScanScreen(
      store: _seenStore(),
      lookupService: DrugLookupService(client: client),
    ));

    _detect(tester, _packageCode);
    await tester.pumpAndSettle();

    expect(requests, hasLength(1));
    expect(find.text(_lookupUnavailable), findsOneWidget);
    await tester.tap(find.widgetWithText(ElevatedButton, 'Retry'));
    await tester.pumpAndSettle();

    expect(requests.length, greaterThan(1));
    expect(requests[1], requests[0]);
    expect(find.text(_barcodeNoMatch), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });

  for (final (label, error) in [
    ('socket error', const SocketException('offline')),
    ('request timeout', TimeoutException('request timed out')),
  ]) {
    testWidgets('$label shows retry when neither service identifies the code', (
      tester,
    ) async {
      final client = MockClient((request) async {
        if (request.url.host == 'api.fda.gov') throw error;
        return http.Response('{}', 404);
      });
      await _openScanner(tester, MedScanScreen(
        store: _seenStore(),
        lookupService: DrugLookupService(client: client),
      ));

      _detect(tester, _packageCode);
      await tester.pumpAndSettle();

      expect(find.text(_lookupUnavailable), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text(_barcodeNoMatch), findsNothing);
    });
  }

  testWidgets('overall lookup cap shows retry and stops walking candidates', (
    tester,
  ) async {
    final requestGate = Completer<http.Response>();
    var requests = 0;
    final client = MockClient((_) {
      requests++;
      return requestGate.future;
    });
    await _openScanner(tester, MedScanScreen(
      store: _seenStore(),
      lookupService: DrugLookupService(
        client: client,
        overallTimeout: const Duration(seconds: 1),
      ),
    ));

    _detect(tester, _packageCode);
    await tester.pump();
    expect(requests, 1);
    await tester.pump(const Duration(seconds: 2));
    requestGate.complete(http.Response('{}', 404));
    await tester.pumpAndSettle();

    expect(find.text(_lookupUnavailable), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(requests, 1);
  });

  testWidgets('a true barcode no-match shows barcode copy and the scanned code', (
    tester,
  ) async {
    final client = MockClient((_) async => http.Response('{}', 404));
    await _openScanner(tester, MedScanScreen(
      store: _seenStore(),
      lookupService: DrugLookupService(client: client),
    ));

    _detect(tester, _packageCode);
    await tester.pumpAndSettle();

    expect(find.text(_barcodeNoMatch), findsOneWidget);
    expect(find.text(_labelNoMatch), findsNothing);
    expect(find.text('We read the code $_packageCode.'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('the pharmacy code stays in the scan screen and is never stored', (
    tester,
  ) async {
    final storage = <String, String>{};
    final writes = <MapEntry<String, String>>[];
    final store = MedScanStore.withStorage(
      read: (key) async => storage[key],
      write: (key, value) async {
        writes.add(MapEntry(key, value));
        storage[key] = value;
      },
    );
    final client = MockClient((_) async => http.Response('{}', 404));
    MedScanFlowResult? result;
    await _openScanner(tester, MedScanScreen(
      store: store,
      lookupService: DrugLookupService(client: client),
    ), onResult: (value) => result = value);

    await tester.tap(find.widgetWithText(ElevatedButton, 'Continue'));
    await tester.pumpAndSettle();
    _detect(tester, _pharmacyCode);
    await tester.pumpAndSettle();

    expect(find.text('We read the code $_pharmacyCode.'), findsOneWidget);
    await tester.tap(find.text('Add manually'));
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.prefillName, isNull);
    expect(result!.prefillDose, isNull);

    await tester.tap(find.text('Open scanner'));
    await tester.pumpAndSettle();
    expect(find.textContaining(_pharmacyCode), findsNothing);
    expect(writes.map((entry) => (entry.key, entry.value)), [
      (MedScanStore.rationaleSeenKey, 'true'),
    ]);
  });

  for (final ndc in [
    '12345-6789-01',
    '1234-5678-90',
    '12345-6789-0',
    '12345-678-90',
  ]) {
    testWidgets('printed NDC $ndc is looked up before using the OCR name', (
      tester,
    ) async {
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        if (request.url.queryParameters['search'] == 'package_ndc:"$ndc"') {
          return http.Response('{"results":[{"generic_name":"Lookup name"}]}', 200);
        }
        return http.Response('{}', 404);
      });
      MedScanFlowResult? result;
      await _openScanner(tester, _photoScanner(
        client,
        ['Patient Example', 'NDC: $ndc', 'OCR NAME 5 MG'],
      ), onResult: (value) => result = value);

      await _takeLabelPhoto(tester);

      expect(requests, isNotEmpty);
      expect(requests.first.queryParameters['search'], 'package_ndc:"$ndc"');
      expect(result?.proposal?.name, 'Lookup name');
      expect(result?.proposal?.source, MedScanSource.labelPhoto);
    });
  }

  for (final status in [404, 429]) {
    testWidgets('a printed NDC lookup returning $status falls back to OCR text', (
      tester,
    ) async {
      final requests = <Uri>[];
      final client = MockClient((request) async {
        requests.add(request.url);
        return http.Response('{}', status);
      });
      MedScanFlowResult? result;
      await _openScanner(tester, _photoScanner(
        client,
        ['NDC 12345-678-90', 'OCR NAME 5 MG'],
      ), onResult: (value) => result = value);

      await _takeLabelPhoto(tester);

      expect(requests, isNotEmpty);
      expect(result?.proposal?.name, 'Ocr Name');
      expect(result?.proposal?.dose, '5 mg');
      expect(result?.proposal?.source, MedScanSource.labelPhoto);
    });
  }

  testWidgets('unlabeled and malformed NDC lines stay on the local OCR path', (
    tester,
  ) async {
    final requests = <Uri>[];
    final client = MockClient((request) async {
      requests.add(request.url);
      return http.Response('{}', 404);
    });
    MedScanFlowResult? result;
    await _openScanner(tester, _photoScanner(
      client,
      ['Rx # 12345-678-90', 'NDC 12345-6789-012', 'OCR NAME 5 MG'],
    ), onResult: (value) => result = value);

    await _takeLabelPhoto(tester);

    expect(requests, isEmpty);
    expect(result?.proposal?.name, 'Ocr Name');
  });
}

MedScanStore _seenStore() => MedScanStore.withStorage(
  read: (_) async => 'true',
  write: (_, _) async {},
);

MedScanScreen _photoScanner(http.Client client, List<String> labelLines) =>
    MedScanScreen(
      store: _seenStore(),
      lookupService: DrugLookupService(client: client),
      imagePicker: _LabelImagePicker(),
      labelLinesReader: (_) async => labelLines,
    );

Future<void> _openScanner(
  WidgetTester tester,
  MedScanScreen scanner, {
  ValueChanged<MedScanFlowResult?>? onResult,
}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            final result = await Navigator.of(context).push<MedScanFlowResult>(
              MaterialPageRoute(builder: (_) => scanner),
            );
            onResult?.call(result);
          },
          child: const Text('Open scanner'),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('Open scanner'));
  await tester.pumpAndSettle();
}

void _detect(WidgetTester tester, String raw) {
  tester.widget<MobileScanner>(find.byType(MobileScanner)).onDetect!(
    BarcodeCapture(barcodes: [Barcode(rawValue: raw)]),
  );
}

Future<void> _takeLabelPhoto(WidgetTester tester) async {
  await tester.tap(find.text('Label photo'));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const ValueKey('med_scan_take_photo')));
  await tester.pumpAndSettle();
}

class _LabelImagePicker extends ImagePicker {
  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) async => XFile('synthetic_label.jpg');
}
