import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/staging_health_permission_review.dart';

void main() {
  const ownerA = (
    userId: '00000000-0000-4000-8000-000000000001',
    generation: 4,
  );
  const ownerB = (
    userId: '00000000-0000-4000-8000-000000000002',
    generation: 5,
  );

  late StagingHealthReviewOwner? owner;
  late bool foreground;
  late bool stage;
  late int captures;

  setUp(() {
    owner = ownerA;
    foreground = true;
    stage = true;
    captures = 0;
  });

  StagingHealthPermissionReview gate() =>
      StagingHealthPermissionReview.forTest(
        isStaging: stage,
        isForeground: () => foreground,
        captureOwner: () async {
          captures++;
          return owner;
        },
      );

  test('local credential consistency rejects stale owner and wrong issuer',
      () {
    const issuer = 'https://tabs-staging.example.test';
    final now = DateTime.utc(2027, 1, 1);
    final future = now.millisecondsSinceEpoch ~/ 1000 + 60;
    String token(String id, String origin, int expiry) =>
        'header.${base64Url.encode(utf8.encode(jsonEncode({
          'userId': id, 'iss': origin, 'exp': expiry,
        })))}.signature';
    bool matches(String value) => StagingHealthPermissionReview.credentialMatches(
      token: value,
      userId: ownerA.userId,
      issuer: issuer,
      now: now,
    );

    expect(matches(token(ownerA.userId, issuer, future)), isTrue);
    expect(matches(token(ownerB.userId, issuer, future)), isFalse);
    expect(matches(token(ownerA.userId, 'https://api.jottracker.com', future)),
        isFalse);
    expect(matches(token(ownerA.userId, issuer, future - 60)), isFalse);
    expect(matches('not-a-token'), isFalse);
    expect(matches('header.%%%.signature'), isFalse);
  });

  test('production cannot begin a staging review or capture credentials',
      () async {
    stage = false;
    final review = gate();
    expect(await review.beginReview(), isNull);
    expect(await review.state(), StagingHealthReviewState.unavailable);
    expect(captures, 0);
  });

  test('absent, malformed, legacy or background owners fail closed', () async {
    final review = gate();
    owner = null;
    expect(await review.beginReview(), isNull);
    owner = (userId: 'not-a-uuid', generation: 4);
    expect(await review.beginReview(), isNull);
    owner = (userId: ownerA.userId, generation: 0);
    expect(await review.beginReview(), isNull);
    owner = ownerA;
    foreground = false;
    expect(await review.beginReview(), isNull);
    expect(await review.state(), StagingHealthReviewState.unavailable);
  });

  test('a review needs explicit confirmation and cannot transfer to another gate',
      () async {
    final first = gate();
    final second = gate();
    final receipt = (await first.beginReview())!;
    expect(await first.state(), StagingHealthReviewState.awaitingConfirmation);
    expect(await second.confirmReview(receipt), isFalse);
    expect(await first.confirmReview(receipt), isTrue);
    expect(await first.state(), StagingHealthReviewState.reviewed);
    expect(await first.confirmReview(receipt), isFalse);
  });

  test('new disclosure invalidates the previous review', () async {
    final review = gate();
    final old = (await review.beginReview())!;
    final current = (await review.beginReview())!;
    expect(await review.confirmReview(old), isFalse);
    expect(await review.confirmReview(current), isTrue);
  });

  test('account swap between display and confirmation denies confirmation',
      () async {
    final review = gate();
    final receipt = (await review.beginReview())!;
    owner = ownerB;
    expect(await review.confirmReview(receipt), isFalse);
    expect(await review.state(), StagingHealthReviewState.unavailable);
  });

  test('logout or same-account reauthentication invalidates review', () async {
    for (final replacement in <StagingHealthReviewOwner?>[
      null,
      (userId: ownerA.userId, generation: ownerA.generation + 1),
      ownerB,
    ]) {
      owner = ownerA;
      final review = gate();
      final receipt = (await review.beginReview())!;
      expect(await review.confirmReview(receipt), isTrue);
      owner = replacement;
      expect(await review.state(), StagingHealthReviewState.unavailable);
      owner = ownerA;
      expect(await review.state(), StagingHealthReviewState.unavailable);
    }
  });

  test('backgrounding invalidates review, even if owner returns', () async {
    final review = gate();
    final receipt = (await review.beginReview())!;
    expect(await review.confirmReview(receipt), isTrue);
    foreground = false;
    expect(await review.state(), StagingHealthReviewState.unavailable);
    foreground = true;
    expect(await review.state(), StagingHealthReviewState.unavailable);
  });

  test('revoke during async begin cannot recreate a pending review', () async {
    final capture = Completer<StagingHealthReviewOwner?>();
    final review = StagingHealthPermissionReview.forTest(
      isStaging: true,
      isForeground: () => true,
      captureOwner: () => capture.future,
    );
    final pending = review.beginReview();
    review.revoke();
    capture.complete(ownerA);
    expect(await pending, isNull);
    expect(await review.state(), StagingHealthReviewState.unavailable);
  });

  test('revoke during confirmation prevents approval', () async {
    final capture = Completer<StagingHealthReviewOwner?>();
    var calls = 0;
    final review = StagingHealthPermissionReview.forTest(
      isStaging: true,
      isForeground: () => true,
      captureOwner: () async {
        if (++calls == 1) return ownerA;
        return capture.future;
      },
    );
    final receipt = (await review.beginReview())!;
    final pending = review.confirmReview(receipt);
    review.revoke();
    capture.complete(ownerA);
    expect(await pending, isFalse);
    expect(await review.state(), StagingHealthReviewState.unavailable);
  });

  test('credential failure is denial, never a stale approval', () async {
    var failing = false;
    final review = StagingHealthPermissionReview.forTest(
      isStaging: true,
      isForeground: () => true,
      captureOwner: () async {
        if (failing) throw StateError('synthetic storage failure');
        return ownerA;
      },
    );
    final receipt = (await review.beginReview())!;
    expect(await review.confirmReview(receipt), isTrue);
    failing = true;
    expect(await review.state(), StagingHealthReviewState.unavailable);
    failing = false;
    expect(await review.state(), StagingHealthReviewState.unavailable);
  });
}
