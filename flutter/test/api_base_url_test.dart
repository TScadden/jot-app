import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/auth_api.dart';
import 'package:tabs_lab/src/data/tabs_backend.dart';

/// Track split (Dec 16, 2026): internal-track builds pass
/// `--dart-define=TABS_API_BASE_URL=https://staging.jottracker.com` and talk
/// to the staging server; every other build passes nothing and must land on
/// production. These pins run WITHOUT the define, so they prove the default
/// is production for both clients and that the two clients can never drift
/// onto different hosts by accident.
void main() {
  test('both clients default to the production API host', () {
    expect(AuthApiClient.defaultBaseUrl, 'https://api.jottracker.com');
    expect(TabsBackend.defaultBaseUrl, 'https://api.jottracker.com');
  });

  test('both clients resolve the same base URL', () {
    expect(AuthApiClient.defaultBaseUrl, TabsBackend.defaultBaseUrl);
  });
}
