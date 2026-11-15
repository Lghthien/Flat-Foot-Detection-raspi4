import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foot_app/models/camera_status.dart';
import 'package:foot_app/models/foot_analysis.dart';
import 'package:foot_app/screens/connect_screen.dart';
import 'package:foot_app/screens/result_screen.dart';
import 'package:foot_app/screens/scan_screen.dart';
import 'package:foot_app/services/pi_camera_api.dart';
import 'package:foot_app/theme/app_theme.dart';
import 'package:foot_app/widgets/status_pill.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_data.dart';

Widget wrap(Widget child) => MaterialApp(theme: AppTheme.light, home: child);

/// A tall phone-sized screen so the whole scrollable page is built.
void usePhoneScreen(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 6000);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('ConnectScreen shows the saved address', (tester) async {
    SharedPreferences.setMockInitialValues({
      'pi_base_url': 'http://192.168.1.50:8000',
    });
    await tester.pumpWidget(wrap(ConnectScreen(onConnected: (_, _) {})));
    await tester.pumpAndSettle();

    expect(find.text('Pi FootScan'), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
    expect(find.text('http://192.168.1.50:8000'), findsOneWidget);
  });

  testWidgets('ConnectScreen refuses an outdated Pi server', (tester) async {
    final dio = Dio(BaseOptions(baseUrl: 'http://pi:8000'));
    dio.httpClientAdapter = MockAdapter(
      (options, _) => options.path == '/'
          ? MockResponse.html()
          : MockResponse.json(statusJson(apiVersion: null)),
    );
    var connected = false;
    await tester.pumpWidget(
      wrap(
        ConnectScreen(
          onConnected: (_, _) => connected = true,
          apiFactory: (url) => PiCameraApi(url, customDio: dio),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'pi:8000');
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();

    expect(connected, isFalse);
    expect(find.textContaining('older camera server'), findsOneWidget);
  });

  testWidgets('ScanScreen enables analysis once the LED-on photo exists', (
    tester,
  ) async {
    final dio = Dio(BaseOptions(baseUrl: 'http://pi:8000'));
    dio.httpClientAdapter = MockAdapter(
      (options, _) => options.path == '/'
          ? MockResponse.html(
              extra: {
                'set-cookie': ['csrftoken=t; Path=/'],
              },
            )
          : MockResponse.bytes(fakeJpeg),
    );
    usePhoneScreen(tester);
    final jar = CookieJar();
    dio.interceptors.add(CookieManager(jar));
    final api = PiCameraApi(
      'http://pi:8000',
      customDio: dio,
      customCookieJar: jar,
    );
    await tester.pumpWidget(
      wrap(
        ScanScreen(
          api: api,
          initialStatus: CameraStatus.fromJson(statusJson()),
          onChangePi: () {},
          pollStatus: false,
          startLive: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    FilledButton analyzeButton() => tester.widget<FilledButton>(
      find.ancestor(
        of: find.text('Analyse footprint'),
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      ),
    );

    expect(find.text('Camera ready'), findsOneWidget);
    expect(analyzeButton().onPressed, isNull);

    // The mocked Dio request completes on real async I/O.
    Future<void> tapAndWait(String label) async {
      await tester.tap(find.text(label));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
    }

    await tapAndWait('Capture LED on');
    expect(find.text('Recapture LED on'), findsOneWidget);
    expect(analyzeButton().onPressed, isNotNull);

    // LED off is an optional backup.
    await tapAndWait('Capture LED off');
    expect(find.text('Recapture LED off'), findsOneWidget);
    expect(analyzeButton().onPressed, isNotNull);
  });

  testWidgets('ResultScreen shows the Arch Index, verdict and zones', (
    tester,
  ) async {
    usePhoneScreen(tester);
    final api = PiCameraApi('http://pi:8000', customDio: Dio());
    final photo = FootPhoto(tinyPng);
    await tester.pumpWidget(
      wrap(
        ResultScreen(
          api: api,
          ledOff: photo,
          ledOn: photo,
          initialResult: FootAnalysis.fromJson(
            analysisJson(verdictCode: 'flat', touchesEdge: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('arch-index')), findsOneWidget);
    expect(find.text('0.253'), findsOneWidget);
    expect(find.text('Flat foot'), findsOneWidget);
    expect(find.text('B · Midfoot'), findsOneWidget);
    expect(find.text('25.3%'), findsOneWidget);
    expect(find.byKey(const Key('comment')), findsOneWidget);
    expect(find.textContaining('L = K → J = 253 px'), findsOneWidget);
    expect(find.byKey(const Key('led-color')), findsOneWidget);
    expect(find.byKey(const Key('swapped')), findsNothing);
    expect(find.textContaining('touches the edge'), findsOneWidget);
    expect(find.text('Swap heel / toes'), findsOneWidget);
  });

  testWidgets('ResultScreen without an age reference', (tester) async {
    final photo = FootPhoto(tinyPng);
    await tester.pumpWidget(
      wrap(
        ResultScreen(
          api: PiCameraApi('http://pi:8000', customDio: Dio()),
          ledOn: photo,
          initialResult: FootAnalysis.fromJson(
            analysisJson(verdictCode: null, mode: 'pair', swapped: true),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('No reference for this age'), findsOneWidget);
    expect(find.text('LED OFF'), findsNothing); // no LED-off photo
    expect(find.byKey(const Key('led-color')), findsNothing);
    expect(find.textContaining('LED on − LED off'), findsOneWidget);
  });

  testWidgets('StatusPill', (tester) async {
    await tester.pumpWidget(
      wrap(
        const Column(
          children: [
            StatusPill(isConnected: true),
            StatusPill(isConnected: false, label: 'Pi offline'),
          ],
        ),
      ),
    );
    expect(find.text('Camera ready'), findsOneWidget);
    expect(find.text('Pi offline'), findsOneWidget);
  });
}
