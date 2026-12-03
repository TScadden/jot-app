import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:tabs_lab/src/data/crash_reporting.dart';

/// Crashlytics rider (AM-2; Juno AM-4 ruling CR-1…CR-14) —
/// fan-out + scan evidence:
///
/// - A-12: the fan-out hands Crashlytics the SAME error/stack the
///   Sentry path receives, on both the enabled and the inert
///   (no-DSN) paths, while the C6 chaining order (report, then the
///   prior handler) is preserved and the existing
///   crash_reporting_test.dart suite passes unchanged.
/// - CR-5: captureError does NOT fan out (Sentry-only).
/// - CR-6: a throwing Crashlytics sink never breaks the chain.
/// - CR-13 source scans: zero FirebaseCrashlytics references
///   outside crash_reporting.dart; zero setCustomKey /
///   setCustomKeys / setUserIdentifier in lib/; zero Crashlytics
///   log( calls in lib/; zero recordError call sites outside the
///   fan-out.

const String _testDsn =
    'https://0123456789abcdef0123456789abcdef@o0.ingest.sentry.io/1234567';

class _CapturingTransport implements Transport {
  final List<SentryEnvelope> envelopes = [];

  @override
  Future<SentryId?> send(SentryEnvelope envelope) async {
    envelopes.add(envelope);
    return envelope.header.eventId;
  }
}

class _SinkCall {
  final Object error;
  final StackTrace stackTrace;
  final bool fatal;
  const _SinkCall(this.error, this.stackTrace, this.fatal);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final sinkCalls = <_SinkCall>[];

  setUp(() {
    sinkCalls.clear();
    CrashReporting.debugCrashlyticsSink = (error, stackTrace, {required fatal}) {
      sinkCalls.add(_SinkCall(error, stackTrace, fatal));
    };
  });

  tearDown(() async {
    CrashReporting.debugCrashlyticsSink = null;
    await Sentry.close();
  });

  group('fan-out (AM-2 / A-12)', () {
    test(
        'enabled path: Crashlytics receives the same error/stack as '
        'Sentry; the prior FlutterError handler still chains after '
        'the report', () async {
      final priorFlutterError = FlutterError.onError;
      final priorPlatformError = PlatformDispatcher.instance.onError;
      final order = <String>[];
      FlutterError.onError = (details) => order.add('prior');
      addTearDown(() {
        FlutterError.onError = priorFlutterError;
        PlatformDispatcher.instance.onError = priorPlatformError;
      });
      CrashReporting.debugCrashlyticsSink =
          (error, stackTrace, {required fatal}) {
        sinkCalls.add(_SinkCall(error, stackTrace, fatal));
        order.add('crashlytics');
      };

      final transport = _CapturingTransport();
      final boom = StateError('fan-out enabled-path error');
      final stack = StackTrace.current;
      await CrashReporting.run(
        () async {
          FlutterError.onError!(
            FlutterErrorDetails(exception: boom, stack: stack),
          );
          await Future<void>.delayed(const Duration(milliseconds: 300));
        },
        dsnOverride: _testDsn,
        environmentOverride: 'lab',
        transportOverride: transport,
      );

      // Sentry received the error (an envelope left via the
      // capturing transport) — the hand-off is unaltered.
      expect(transport.envelopes, isNotEmpty);
      // Crashlytics received the SAME error object + stack, fatal.
      expect(sinkCalls, hasLength(1));
      expect(identical(sinkCalls.single.error, boom), isTrue);
      expect(identical(sinkCalls.single.stackTrace, stack), isTrue);
      expect(sinkCalls.single.fatal, isTrue);
      // C6 order preserved: report (fan-out) first, prior handler
      // chained after — exactly once.
      expect(order, ['crashlytics', 'prior']);
    });

    test(
        'inert path (no DSN): Crashlytics still reports, Sentry '
        'stays inert, the zone handler still forwards', () async {
      var appRan = false;
      await CrashReporting.run(
        () async {
          appRan = true;
          FlutterError.onError!(
            FlutterErrorDetails(
              exception: StateError('fan-out inert-path error'),
              stack: StackTrace.current,
            ),
          );
        },
        dsnOverride: '',
      );
      expect(appRan, isTrue);
      expect(Sentry.isEnabled, isFalse);
      expect(sinkCalls, hasLength(1));
      expect(sinkCalls.single.fatal, isTrue);

      // Zone path: an error thrown inside the inert run reaches
      // the fan-out AND is forwarded to the parent zone (C6 — no
      // swallowing). Not awaited to completion: a forwarded zone
      // future never completes (see crash_reporting_test.dart).
      sinkCalls.clear();
      Object? propagated;
      unawaited(runZonedGuarded(
        () async {
          await CrashReporting.run(
            () async => throw StateError('fan-out inert zone error'),
            dsnOverride: '',
          );
        },
        (e, st) => propagated = e,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(propagated, isA<StateError>());
      expect(sinkCalls, hasLength(1));
      expect((sinkCalls.single.error as StateError).message,
          'fan-out inert zone error');
    });

    test('captureError does NOT fan out (CR-5: Sentry-only)',
        () async {
      await CrashReporting.run(() async {}, dsnOverride: '');
      CrashReporting.captureError(
        StateError('handled error'),
        staticMessage: 'fan-out probe',
      );
      expect(sinkCalls, isEmpty);
    });

    test(
        'CR-6: a throwing Crashlytics sink never breaks the chain',
        () async {
      final priorFlutterError = FlutterError.onError;
      var chained = 0;
      FlutterError.onError = (details) => chained++;
      addTearDown(() => FlutterError.onError = priorFlutterError);
      CrashReporting.debugCrashlyticsSink =
          (error, stackTrace, {required fatal}) =>
              throw StateError('crashlytics unavailable');

      await CrashReporting.run(
        () async {
          // Must not throw, and the prior handler must still run.
          FlutterError.onError!(
            FlutterErrorDetails(
              exception: StateError('sink failure probe'),
              stack: StackTrace.current,
            ),
          );
        },
        dsnOverride: '',
      );
      expect(chained, 1);
    });

    test(
        'CR-6 (C-A1): the recordError future carries an error '
        'handler, so an asynchronously failing Crashlytics report '
        'is swallowed inside the sink', () {
      // The debug seam above is synchronous, so the async path can
      // only be proven at the source: the sink's try/catch catches
      // synchronous throws, but the unawaited recordError future
      // must also attach an error handler — otherwise a future
      // completing with an error escapes as an unhandled async
      // zone error and breaks CR-6.
      final content =
          File('lib/src/data/crash_reporting.dart').readAsStringSync();
      final recordErrorAt = content.indexOf('.recordError(');
      expect(recordErrorAt, isNonNegative);
      // The handler must be attached to the recordError call chain
      // itself (the next statement terminator after the call).
      final chainEnd = content.indexOf(';', recordErrorAt);
      expect(
        content.substring(recordErrorAt, chainEnd).contains('.catchError('),
        isTrue,
        reason: 'the recordError future in _reportToCrashlytics '
            'must carry a catchError handler (Vera C-A1)',
      );
    });
  });

  group('CR-13 source scans', () {
    List<File> libDartFiles() => Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();

    test('CR-1: zero FirebaseCrashlytics references outside '
        'crash_reporting.dart', () {
      for (final file in libDartFiles()) {
        if (file.path.endsWith('crash_reporting.dart')) continue;
        expect(file.readAsStringSync().contains('FirebaseCrashlytics'),
            isFalse,
            reason: '${file.path} references FirebaseCrashlytics');
      }
    });

    test('CR-2/CR-4: zero setCustomKey / setCustomKeys / '
        'setUserIdentifier anywhere in lib/', () {
      for (final file in libDartFiles()) {
        final content = file.readAsStringSync();
        for (final token in [
          'setCustomKey',
          'setCustomKeys',
          'setUserIdentifier',
        ]) {
          expect(content.contains(token), isFalse,
              reason: '${file.path} contains banned token: $token');
        }
      }
    });

    test('CR-3: zero Crashlytics log( calls anywhere in lib/', () {
      final pattern = RegExp(r'Crashlytics[^\n]*\.log\(');
      for (final file in libDartFiles()) {
        expect(pattern.hasMatch(file.readAsStringSync()), isFalse,
            reason: '${file.path} calls Crashlytics log()');
      }
    });

    test('CR-13: zero recordError call sites outside the fan-out',
        () {
      for (final file in libDartFiles()) {
        final content = file.readAsStringSync();
        if (!file.path.endsWith('crash_reporting.dart')) {
          expect(content.contains('recordError'), isFalse,
              reason: '${file.path} calls recordError');
        } else {
          // Exactly ONE call site in the wiring file: the fan-out
          // sink's recordError(error, stack, fatal:) — CR-7: no
          // reason, no information parameters anywhere.
          expect('.recordError('.allMatches(content).length, 1,
              reason: 'crash_reporting.dart must hold exactly one '
                  'recordError call site (the fan-out)');
          expect(content.contains('reason:'), isFalse,
              reason: 'recordError reason parameter is prohibited '
                  '(CR-7) — note: this scans the whole wiring file');
        }
      }
    });
  });
}
