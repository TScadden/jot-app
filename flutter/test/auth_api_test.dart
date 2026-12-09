import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/auth_api.dart';

void main() {
  group('AuthApiClient.login', () {
    test('posts to the native login endpoint with the native payload',
        () async {
      late http.Request captured;
      final client = AuthApiClient(
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({
              'token': 'tok123',
              'refreshToken': 'ref456',
              'userId': 'u1',
              'email': 'a@b.com',
            }),
            200,
          );
        }),
      );

      final result = await client.login(
        email: 'a@b.com',
        password: 's3cret',
      );

      expect(captured.url.toString(),
          'https://api.jottracker.com/api/auth/login');
      expect(captured.method, 'POST');
      expect(captured.headers['Content-Type'], 'application/json');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['email'], 'a@b.com');
      expect(body['password'], 's3cret');
      expect(body['ageConfirmed'], false);

      expect(result, isA<LoginSuccess>());
      final success = result as LoginSuccess;
      expect(success.token, 'tok123');
      expect(success.refreshToken, 'ref456');
      expect(success.userId, 'u1');
      expect(success.email, 'a@b.com');
    });

    test('401 maps to the unified credential failure with Juno\'s ruled '
        'wording (anti-enumeration, decision 2026-11-16)', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
              jsonEncode({'error': 'Email or password is incorrect.'}),
              401,
            )),
      );

      final result = await client.login(email: 'a@b.com', password: 'wrong');

      expect(result, isA<LoginFailure>());
      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.wrongCredentials);
      expect(failure.message, 'Email or password is incorrect.');
    });

    test('legacy 404 (pre-fix server unknown-email) maps to the SAME '
        'unified credential failure — no account-existence distinction',
        () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
              jsonEncode({
                'error':
                    'No account found with that email. Please sign up to create one.'
              }),
              404,
            )),
      );

      final result = await client.login(email: 'nope@b.com', password: 'x');

      expect(result, isA<LoginFailure>());
      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.wrongCredentials);
      expect(failure.message, 'Email or password is incorrect.');
    });

    test('401 and 404 produce identical kind and message', () async {
      Future<LoginFailure> loginWith(int status) async {
        final client = AuthApiClient(
          client: MockClient(
              (_) async => http.Response('{"error":"anything"}', status)),
        );
        return await client.login(email: 'a@b.com', password: 'x')
            as LoginFailure;
      }

      final from401 = await loginWith(401);
      final from404 = await loginWith(404);
      expect(from401.kind, from404.kind);
      expect(from401.message, from404.message);
    });

    test('200 without a token is a server failure', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response('{}', 200)),
      );

      final result = await client.login(email: 'a@b.com', password: 'x');

      expect(result, isA<LoginFailure>());
      expect((result as LoginFailure).kind, LoginFailureKind.server);
    });

    test('other errors surface the server message when present', () async {
      final client = AuthApiClient(
        client: MockClient(
            (_) async => http.Response('{"error":"Too many attempts"}', 429)),
      );

      final result = await client.login(email: 'a@b.com', password: 'x');

      expect(result, isA<LoginFailure>());
      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.server);
      expect(failure.message, 'Too many attempts');
    });

    test('transport failure maps to the network message', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => throw const SocketException('nope')),
      );

      final result = await client.login(email: 'a@b.com', password: 'x');

      expect(result, isA<LoginFailure>());
      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.network);
      expect(failure.message, contains("Couldn't reach the server"));
    });

    test('failure messages never contain the password', () async {
      const password = 'super-secret-pw-123';
      final client = AuthApiClient(
        client: MockClient((_) async => throw const SocketException('nope')),
      );

      final result =
          await client.login(email: 'a@b.com', password: password);

      final failure = result as LoginFailure;
      expect(failure.message.contains(password), isFalse);
      expect(failure.toString().contains(password), isFalse);
    });
  });

  group('VC 100134 emailVerified parsing', () {
    AuthApiClient clientReturning(Map<String, dynamic> body) =>
        AuthApiClient(
          client: MockClient((_) async => http.Response(
                jsonEncode({
                  'token': 'tok',
                  'refreshToken': 'ref',
                  'email': 'a@b.com',
                  ...body,
                }),
                200,
              )),
        );

    test('login: explicit false → unverified; true → verified; '
        'absent → verified (grandfathering)', () async {
      final unverified = await clientReturning({'emailVerified': false})
          .login(email: 'a@b.com', password: 'x') as LoginSuccess;
      expect(unverified.emailVerified, isFalse);
      final verified = await clientReturning({'emailVerified': true})
          .login(email: 'a@b.com', password: 'x') as LoginSuccess;
      expect(verified.emailVerified, isTrue);
      final absent = await clientReturning({})
              .login(email: 'a@b.com', password: 'x') as LoginSuccess;
      expect(absent.emailVerified, isTrue);
      final nullFlag = await clientReturning({'emailVerified': null})
              .login(email: 'a@b.com', password: 'x') as LoginSuccess;
      expect(nullFlag.emailVerified, isTrue);
    });

    test('register: explicit false → unverified; absent → verified',
        () async {
      final unverified =
          await clientReturning({'emailVerified': false}).register(
        email: 'a@b.com',
        password: 'x',
        ageConfirmed: true,
      ) as LoginSuccess;
      expect(unverified.emailVerified, isFalse);
      final absent = await clientReturning({}).register(
        email: 'a@b.com',
        password: 'x',
        ageConfirmed: true,
      ) as LoginSuccess;
      expect(absent.emailVerified, isTrue);
    });

    test('register: 201 Created (the real server status) is a success, '
        'not Registration failed', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
              jsonEncode({
                'token': 'tok',
                'refreshToken': 'ref',
                'userId': 'u1',
                'email': 'a@b.com',
                'emailVerified': false,
              }),
              201,
            )),
      );
      final result = await client.register(
        email: 'a@b.com',
        password: 'pw',
        ageConfirmed: true,
      );
      expect(result, isA<LoginSuccess>());
      final success = result as LoginSuccess;
      expect(success.token, 'tok');
      expect(success.refreshToken, 'ref');
      expect(success.userId, 'u1');
      expect(success.email, 'a@b.com');
      expect(success.emailVerified, isFalse);
    });

    test('register: 201 without a token is still a server failure',
        () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response('{}', 201)),
      );
      final result = await client.register(
        email: 'a@b.com',
        password: 'pw',
        ageConfirmed: true,
      );
      expect(result, isA<LoginFailure>());
      expect((result as LoginFailure).kind, LoginFailureKind.server);
      expect(result.message, 'Registration failed');
    });

    test('register: a non-200/201 2xx (202) is still a failure — '
        'no blanket 2xx widening', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
              jsonEncode({'token': 'tok'}),
              202,
            )),
      );
      final result = await client.register(
        email: 'a@b.com',
        password: 'pw',
        ageConfirmed: true,
      );
      expect(result, isA<LoginFailure>());
      expect((result as LoginFailure).kind, LoginFailureKind.server);
    });

    test('google: force-verified even when the payload says false',
        () async {
      final result =
          await clientReturning({'emailVerified': false}).googleLogin(
        idToken: 'fake-id-token',
        isRegisterMode: false,
        ageConfirmed: false,
      ) as LoginSuccess;
      expect(result.emailVerified, isTrue);
    });
  });

  group('AuthApiClient.googleLogin', () {
    test('posts to the Google endpoint with the native payload and '
        'parses the AuthResponse like password login', () async {
      late http.Request captured;
      final client = AuthApiClient(
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({
              'token': 'tok123',
              'refreshToken': 'ref456',
              'userId': 'u1',
              'email': 'google@example.com',
            }),
            200,
          );
        }),
      );

      final result = await client.googleLogin(
        idToken: 'fake-id-token',
        isRegisterMode: true,
        ageConfirmed: true,
      );

      expect(captured.url.toString(),
          'https://api.jottracker.com/api/auth/google');
      expect(captured.method, 'POST');
      expect(captured.headers['Content-Type'], 'application/json');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['idToken'], 'fake-id-token');
      expect(body['isRegisterMode'], true);
      expect(body['ageConfirmed'], true);
      expect(body.containsKey('password'), isFalse);

      expect(result, isA<LoginSuccess>());
      final success = result as LoginSuccess;
      expect(success.token, 'tok123');
      expect(success.refreshToken, 'ref456');
      expect(success.userId, 'u1');
      expect(success.email, 'google@example.com');
    });

    test('404 surfaces the server error verbatim as a server failure',
        () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
              jsonEncode({
                'error':
                    'No account was found with that Google account. Please sign up first.'
              }),
              404,
            )),
      );

      final result = await client.googleLogin(
        idToken: 'fake-id-token',
        isRegisterMode: false,
        ageConfirmed: false,
      );

      expect(result, isA<LoginFailure>());
      final failure = result as LoginFailure;
      // NOT the password flow's fixed 404 string/kind.
      expect(failure.kind, LoginFailureKind.server);
      expect(failure.message,
          'No account was found with that Google account. Please sign up first.');
    });

    test('401 also surfaces the server error verbatim (no fixed '
        'wrong-credentials mapping)', () async {
      final client = AuthApiClient(
        client: MockClient((_) async =>
            http.Response('{"error":"Google token expired"}', 401)),
      );

      final result = await client.googleLogin(
        idToken: 'fake-id-token',
        isRegisterMode: false,
        ageConfirmed: false,
      );

      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.server);
      expect(failure.message, 'Google token expired');
    });

    test('non-200 without a server error uses the generic message',
        () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response('oops', 500)),
      );

      final result = await client.googleLogin(
        idToken: 'fake-id-token',
        isRegisterMode: false,
        ageConfirmed: false,
      );

      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.server);
      expect(failure.message, 'Something went wrong. Please try again.');
    });

    test('200 without a token is a server failure', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response('{}', 200)),
      );

      final result = await client.googleLogin(
        idToken: 'fake-id-token',
        isRegisterMode: false,
        ageConfirmed: false,
      );

      expect(result, isA<LoginFailure>());
      expect((result as LoginFailure).kind, LoginFailureKind.server);
    });

    test('transport failure maps to the network kind', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => throw const SocketException('nope')),
      );

      final result = await client.googleLogin(
        idToken: 'fake-id-token',
        isRegisterMode: false,
        ageConfirmed: false,
      );

      expect(result, isA<LoginFailure>());
      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.network);
      expect(failure.message, contains("Couldn't reach the server"));
    });
  });

  group('AuthApiClient.appleLogin', () {
    test('register: posts to the Apple endpoint with ageConfirmed '
        'and the JOINED fullName, and parses the AuthResponse',
        () async {
      late http.Request captured;
      final client = AuthApiClient(
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({
              'token': 'tok123',
              'refreshToken': 'ref456',
              'userId': 'u1',
              'email': 'jane@privaterelay.appleid.com',
            }),
            200,
          );
        }),
      );

      final result = await client.appleLogin(
        idToken: 'fake-identity-token',
        isRegisterMode: true,
        ageConfirmed: true,
        givenName: 'Jane',
        familyName: 'Appleseed',
      );

      expect(captured.url.toString(),
          'https://api.jottracker.com/api/auth/apple');
      expect(captured.method, 'POST');
      expect(captured.headers['Content-Type'], 'application/json');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['idToken'], 'fake-identity-token');
      expect(body['isRegisterMode'], true);
      expect(body['ageConfirmed'], true);
      // One joined string, not an object and not separate fields.
      expect(body['fullName'], 'Jane Appleseed');
      expect(body.containsKey('givenName'), isFalse);
      expect(body.containsKey('familyName'), isFalse);
      expect(body.containsKey('password'), isFalse);

      expect(result, isA<LoginSuccess>());
      final success = result as LoginSuccess;
      expect(success.token, 'tok123');
      expect(success.refreshToken, 'ref456');
      expect(success.userId, 'u1');
      expect(success.email, 'jane@privaterelay.appleid.com');
      // Apple is verified by definition, like Google.
      expect(success.emailVerified, isTrue);
    });

    test('login: omits fullName and sends ageConfirmed:false even '
        'when name parts and a stray age flag are passed', () async {
      late http.Request captured;
      final client = AuthApiClient(
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({
              'token': 'tok123',
              'refreshToken': 'ref456',
              'email': 'jane@privaterelay.appleid.com',
            }),
            200,
          );
        }),
      );

      final result = await client.appleLogin(
        idToken: 'fake-identity-token',
        isRegisterMode: false,
        ageConfirmed: true,
        givenName: 'Jane',
        familyName: 'Appleseed',
      );

      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['isRegisterMode'], false);
      expect(body['ageConfirmed'], false);
      expect(body.containsKey('fullName'), isFalse);
      expect(result, isA<LoginSuccess>());
    });

    test('register without a name omits fullName', () async {
      late http.Request captured;
      final client = AuthApiClient(
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({'token': 'tok', 'refreshToken': 'ref'}),
            200,
          );
        }),
      );

      await client.appleLogin(
        idToken: 'fake-identity-token',
        isRegisterMode: true,
        ageConfirmed: true,
      );

      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body.containsKey('fullName'), isFalse);
    });

    test('404 surfaces the server error verbatim as a server failure',
        () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
              jsonEncode({
                'error':
                    'No account was found with that Apple account. Please sign up first.'
              }),
              404,
            )),
      );

      final result = await client.appleLogin(
        idToken: 'fake-identity-token',
        isRegisterMode: false,
        ageConfirmed: false,
      );

      expect(result, isA<LoginFailure>());
      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.server);
      expect(failure.message,
          'No account was found with that Apple account. Please sign up first.');
    });

    test('401 also surfaces the server error verbatim', () async {
      final client = AuthApiClient(
        client: MockClient((_) async =>
            http.Response('{"error":"Apple authentication failed"}', 401)),
      );

      final result = await client.appleLogin(
        idToken: 'fake-identity-token',
        isRegisterMode: false,
        ageConfirmed: false,
      );

      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.server);
      expect(failure.message, 'Apple authentication failed');
    });

    test('200 without a token is a server failure', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response('{}', 200)),
      );

      final result = await client.appleLogin(
        idToken: 'fake-identity-token',
        isRegisterMode: false,
        ageConfirmed: false,
      );

      expect(result, isA<LoginFailure>());
      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.server);
      expect(failure.message, 'Something went wrong. Please try again.');
    });

    test('transport failure maps to the network kind', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => throw const SocketException('nope')),
      );

      final result = await client.appleLogin(
        idToken: 'fake-identity-token',
        isRegisterMode: false,
        ageConfirmed: false,
      );

      expect(result, isA<LoginFailure>());
      final failure = result as LoginFailure;
      expect(failure.kind, LoginFailureKind.network);
      expect(failure.message, contains("Couldn't reach the server"));
    });
  });

  group('AuthApiClient.forgotPassword (audit GAP-2)', () {
    test('posts to the forgot-password endpoint with only the email '
        '(native ForgotPasswordRequest parity)', () async {
      late http.Request captured;
      final client = AuthApiClient(
        client: MockClient((request) async {
          captured = request;
          return http.Response(
            jsonEncode({
              'success': true,
              'message': 'If that email exists, a reset link has been sent.',
            }),
            200,
          );
        }),
      );

      final result = await client.forgotPassword(email: 'a@b.com');

      expect(captured.url.toString(),
          'https://api.jottracker.com/api/auth/forgot-password');
      expect(captured.method, 'POST');
      expect(captured.headers['Content-Type'], 'application/json');
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body, {'email': 'a@b.com'});
      expect(result, isA<ForgotPasswordSuccess>());
    });

    test('200 is success regardless of body — the anti-enumeration '
        'response carries no account signal to parse', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
              jsonEncode({
                'success': true,
                'message':
                    'If that email exists, a reset link has been sent.',
              }),
              200,
            )),
      );

      final result = await client.forgotPassword(email: 'ghost@b.com');

      expect(result, isA<ForgotPasswordSuccess>());
    });

    test('non-200 surfaces the server error verbatim as a server '
        'failure (e.g. the rate limiter)', () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response(
              jsonEncode({'error': 'Too many requests. Try again later.'}),
              429,
            )),
      );

      final result = await client.forgotPassword(email: 'a@b.com');

      expect(result, isA<ForgotPasswordFailure>());
      final failure = result as ForgotPasswordFailure;
      expect(failure.kind, LoginFailureKind.server);
      expect(failure.message, 'Too many requests. Try again later.');
    });

    test('non-200 without a server error uses the generic message',
        () async {
      final client = AuthApiClient(
        client: MockClient((_) async => http.Response('oops', 500)),
      );

      final result = await client.forgotPassword(email: 'a@b.com');

      final failure = result as ForgotPasswordFailure;
      expect(failure.kind, LoginFailureKind.server);
      expect(failure.message, 'Something went wrong. Please try again.');
    });

    test('transport failure maps to the network kind and message',
        () async {
      final client = AuthApiClient(
        client: MockClient((_) async => throw const SocketException('nope')),
      );

      final result = await client.forgotPassword(email: 'a@b.com');

      expect(result, isA<ForgotPasswordFailure>());
      final failure = result as ForgotPasswordFailure;
      expect(failure.kind, LoginFailureKind.network);
      expect(failure.message, contains("Couldn't reach the server"));
    });
  });
}
