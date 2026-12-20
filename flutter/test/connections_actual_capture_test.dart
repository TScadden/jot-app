import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tabs_lab/src/data/health_connect_service.dart';
import 'package:tabs_lab/src/features/connections/connections_screen.dart';
import 'package:tabs_lab/src/theme/notel_colors.dart';
import 'package:tabs_lab/src/theme/notel_theme.dart';
import 'data_connections_tap_test.dart' show FakeHCService;
void main() {
 testWidgets('capture actual Connected Apps and wearable chooser', (tester) async {
   final out=Platform.environment['CONNECTION_CAPTURE_OUT'];
   if(out==null) return;
   final dir=Directory(out)..createSync(recursive:true);
   NotelColors.setBrightness(Brightness.dark);
   tester.view.physicalSize=const Size(824,1780);
   tester.view.devicePixelRatio=2;
   addTearDown(tester.view.reset);
   await tester.runAsync(() async {
     await (FontLoader('Roboto')..addFont(rootBundle.load('assets/fonts/Roboto-Regular.ttf'))..addFont(rootBundle.load('assets/fonts/Roboto-Bold.ttf'))).load();
     final path=Platform.environment['MATERIAL_ICONS_OTF'];
     if(path!=null) {
       final b=await File(path).readAsBytes();
       await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.view(b.buffer)))).load();
     }
   });
   final key=GlobalKey();
   await tester.pumpWidget(RepaintBoundary(key:key,child:MaterialApp(debugShowCheckedModeBanner:false,theme:notelDarkTheme().copyWith(textTheme:notelDarkTheme().textTheme.apply(fontFamily:'Roboto')),home:ConnectionsScreen(healthConnectService:FakeHCService(persisted:true,statusResult:HealthConnectStatus.connected)))));
   await tester.runAsync(() async {
     for(final asset in ['assets/images/ic_health_connect.png','assets/health_providers/health_connect.png','assets/health_providers/apple_health.png','assets/health_providers/oura.png','assets/health_providers/google_health.png','assets/health_providers/garmin_connect.png','assets/health_providers/samsung_health.png']) {
       await precacheImage(AssetImage(asset), tester.element(find.byType(ConnectionsScreen)));
     }
   });
   await tester.pumpAndSettle();
   Future<void> shot(String name) async {
     await tester.pumpAndSettle();
     final b=key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
     await tester.runAsync(() async {
       final img=await b.toImage(pixelRatio:2);
       final data=await img.toByteData(format:ui.ImageByteFormat.png);
       img.dispose();
       await File('${dir.path}/$name.png').writeAsBytes(data!.buffer.asUint8List(data.offsetInBytes,data.lengthInBytes));
     });
   }
   await shot('01-data-connections');
   await tester.ensureVisible(find.text('Set up a wearable'));
   await tester.tap(find.text('Set up a wearable'));
   await shot('02-all-tracker-connections');
   expect(find.text('Oura Ring'),findsOneWidget);
   expect(find.text('Garmin'),findsOneWidget);
   expect(find.text('Galaxy Watch'),findsOneWidget);
   expect(tester.takeException(),isNull);
 });
}