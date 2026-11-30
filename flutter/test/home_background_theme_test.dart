import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tabs_lab/src/data/weather_api.dart';
import 'package:tabs_lab/src/features/home/home_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';

/// Regression guard for the Light-mode Home background fix
/// (Vera review §5/§7, Mutation B).
///
/// Home's Scaffold and AppBar paint `NotelColors.palette.background`
/// — the active theme palette — NOT `NotelColors.background`. The
/// latter resolves through the dev-only AppBackgroundController
/// override, and every override preset is a dark color, so a
/// persisted dark override kept the Home page black in Light mode
/// while the cards (which read palette surfaces) went light.
///
/// These tests assert on the actual Scaffold/AppBar widget
/// properties in the pumped tree: reverting either paint site to
/// `NotelColors.background` must fail the Light case below.
MockClient _mockWeatherClient() {
  return MockClient((request) async {
    final host = request.url.host;
    if (host == 'ipinfo.io') {
      return http.Response(
        '{"city":"Orem","loc":"40.2969,-111.6946","country":"US"}',
        200,
      );
    }
    if (host == 'api.open-meteo.com') {
      return http.Response(
        '{"current":{"temperature_2m":61.0,"weather_code":2,"is_day":1}}',
        200,
      );
    }
    return http.Response('not found', 404);
  });
}

Future<void> _pumpHome(WidgetTester tester, Brightness brightness) async {
  NotelColors.setBrightness(brightness);
  await tester.pumpWidget(
    MaterialApp(
      theme: brightness == Brightness.light
          ? notelLightTheme()
          : notelDarkTheme(),
      home: HomeScreen(
        weatherApi: WeatherApiClient(client: _mockWeatherClient()),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  tearDown(() {
    NotelColors.clearBackgroundOverride();
    NotelColors.setBrightness(Brightness.dark);
  });

  testWidgets(
    'Light theme + dark background override: Home Scaffold and AppBar '
    'paint the light palette background',
    (tester) async {
      // Founder-device state: a dark dev background override is
      // persisted and in effect while the app is in Light mode.
      NotelColors.backgroundOverride = NotelColors.defaultBackground;
      await _pumpHome(tester, Brightness.light);

      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      expect(scaffold.backgroundColor, const Color(0xFFF4F4F8));
      final appBar = tester.widget<AppBar>(find.byType(AppBar));
      expect(appBar.backgroundColor, const Color(0xFFF4F4F8));

      // Let the staggered-entrance delay timers fire (no pending
      // timers at teardown).
      await tester.pump(const Duration(milliseconds: 700));
    },
  );

  testWidgets('Dark theme + no override: Home Scaffold and AppBar paint the '
      'dark palette background', (tester) async {
    NotelColors.clearBackgroundOverride();
    await _pumpHome(tester, Brightness.dark);

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(scaffold.backgroundColor, const Color(0xFF0A0A0B));
    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.backgroundColor, const Color(0xFF0A0A0B));

    await tester.pump(const Duration(milliseconds: 700));
  });
}
