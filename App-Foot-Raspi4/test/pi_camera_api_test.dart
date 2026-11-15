import 'dart:convert';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:foot_app/models/foot_analysis.dart';
import 'package:foot_app/services/pi_camera_api.dart';

import 'test_data.dart';

const baseUrl = 'http://192.168.1.31:8000';

/// Builds an API client whose requests are answered by [handler]. `GET /`
/// always sets the CSRF cookie.
(PiCameraApi, MockAdapter) buildApi(
  MockResponse Function(RequestOptions options, List<int> body) handler,
) {
  final jar = CookieJar();
  final dio = Dio(BaseOptions(baseUrl: baseUrl));
  final adapter = MockAdapter((options, body) {
    if (options.path == '/') {
      return MockResponse.html(
        extra: {
          'set-cookie': ['csrftoken=token123; Path=/'],
        },
      );
    }
    return handler(options, body);
  });
  dio.httpClientAdapter = adapter;
  dio.interceptors.add(CookieManager(jar));
  return (PiCameraApi(baseUrl, customDio: dio, customCookieJar: jar), adapter);
}

void main() {
  test('getStatus parses the FootScan status', () async {
    final (api, _) = buildApi((_, _) => MockResponse.json(statusJson()));
    final status = await api.getStatus();
    expect(status.ok, isTrue);
    expect(status.supportsAnalysis, isTrue);
    expect(status.resolution, '640×480');
    expect(status.orientation.rotate, 90);
    expect(status.orientation.flipH, isTrue);
    expect(status.defaultCaptureFrames, 5);
    expect(status.maxAge, 120);
  });

  test('an old Pi server without api_version is not supported', () async {
    final (api, _) = buildApi(
      (_, _) => MockResponse.json(statusJson(apiVersion: null)),
    );
    expect((await api.getStatus()).supportsAnalysis, isFalse);
  });

  test('capturePhoto sends CSRF and frames, returns the JPEG', () async {
    String? csrf;
    Map<String, dynamic>? body;
    final (api, _) = buildApi((options, bytes) {
      expect(options.path, '/api/capture');
      csrf = options.headers['X-CSRFToken'] as String?;
      body = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      return MockResponse.bytes(
        fakeJpeg,
        extra: {
          'x-image-width': ['640'],
          'x-image-height': ['480'],
        },
      );
    });
    await api.initialize();
    final photo = await api.capturePhoto(frames: 7);
    expect(csrf, 'token123');
    expect(body, {'frames': 7});
    expect(photo.bytes, fakeJpeg);
    expect(photo.width, 640);
    expect(photo.height, 480);
  });

  test('capturePhoto fetches the CSRF cookie itself when needed', () async {
    final (api, adapter) = buildApi((_, _) => MockResponse.bytes(fakeJpeg));
    await api.capturePhoto();
    expect(adapter.requests.map((r) => r.path), ['/', '/api/capture']);
  });

  test('capture errors carry the server message (bytes response)', () async {
    final (api, _) = buildApi(
      (_, _) => MockResponse.json({
        'error': 'No image is available from the camera yet',
      }, status: 503),
    );
    await expectLater(
      api.capturePhoto(),
      throwsA(
        isA<PiCameraException>()
            .having((e) => e.statusCode, 'status', 503)
            .having((e) => e.message, 'message', contains('No image')),
      ),
    );
  });

  test('analyze posts a multipart pair and parses the report', () async {
    late RequestOptions sent;
    late String body;
    final (api, _) = buildApi((options, bytes) {
      sent = options;
      body = latin1.decode(bytes);
      return MockResponse.json(analysisJson());
    });
    final photo = FootPhoto(fakeJpeg);
    final result = await api.analyze(ledOff: photo, ledOn: photo, age: 25);

    expect(sent.path, '/api/analyze');
    expect(sent.headers['X-CSRFToken'], 'token123');
    expect(sent.contentType, startsWith('multipart/form-data'));
    expect(body, contains('name="photo_off"; filename="led-off.jpg"'));
    expect(body, contains('name="photo_on"; filename="led-on.jpg"'));
    expect(body, contains('name="age"'));
    expect(body, contains('name="flip"'));

    expect(result.archIndex, closeTo(0.2526, 1e-9));
    expect(result.verdict!.code, 'normal');
    expect(result.verdict!.comment, contains('normal height'));
    expect(result.mode, FootprintMode.color);
    expect(result.swapped, isFalse);
    expect(result.ledColor!.toARGB32(), 0xFF9E1712);
    expect(result.heel!.y, closeTo(322.9, 1e-9));
    expect(result.soleEnd!.x, closeTo(127.4, 1e-9));
    expect(result.lengthPx, closeTo(252.8, 1e-9));
    expect(result.thirdPx, closeTo(84.3, 1e-9));
    expect(result.zones.map((z) => z.name), ['Heel', 'Midfoot', 'Forefoot']);
    expect(result.footprintImage, tinyPng);
  });

  test('analyze sends only the LED-on photo when there is no LED-off photo', () async {
    late String body;
    final (api, _) = buildApi((options, bytes) {
      body = latin1.decode(bytes);
      return MockResponse.json(analysisJson());
    });
    await api.analyze(ledOn: FootPhoto(fakeJpeg), age: 25);
    expect(body, contains('name="photo_on"; filename="led-on.jpg"'));
    expect(body, isNot(contains('name="photo_off"')));
  });

  test('older Pi servers without the new fields still parse', () async {
    final json = analysisJson()
      ..remove('mode')
      ..remove('swapped')
      ..remove('led_color')
      ..remove('landmarks')
      ..remove('length_px')
      ..remove('third_px');
    (json['verdict'] as Map).remove('comment');
    final result = FootAnalysis.fromJson(json);
    expect(result.mode, FootprintMode.pair);
    expect(result.ledColor, isNull);
    expect(result.lengthPx, isNull);
    expect(result.verdict!.comment, isEmpty);
  });

  test('analyze 422 exposes the no-footprint reason', () async {
    final (api, _) = buildApi(
      (_, _) => MockResponse.json({
        'error': 'Could not detect a footprint: no LED-lit area found.',
        'reason': 'no LED-lit area found (LED on? foot still?)',
      }, status: 422),
    );
    final photo = FootPhoto(fakeJpeg);
    await expectLater(
      api.analyze(ledOff: photo, ledOn: photo, age: 25),
      throwsA(
        isA<PiCameraException>()
            .having((e) => e.noFootprint, 'noFootprint', isTrue)
            .having((e) => e.reason, 'reason', contains('LED-lit')),
      ),
    );
  });

  test('a 404 explains that the Pi server is outdated', () async {
    final (api, _) = buildApi(
      (_, _) => MockResponse.bytes(fakeJpeg, status: 404),
    );
    await expectLater(
      api.capturePhoto(),
      throwsA(
        isA<PiCameraException>().having(
          (e) => e.message,
          'message',
          contains('does not support'),
        ),
      ),
    );
  });

  test('updateSettings sends only the change', () async {
    Map<String, dynamic>? body;
    final (api, _) = buildApi((options, bytes) {
      body = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      return MockResponse.json(statusJson());
    });
    final status = await api.updateSettings({'rotate': 180});
    expect(body, {'rotate': 180});
    expect(status.ok, isTrue);
  });

  test('decodeDataUri and parseHexColor', () {
    expect(decodeDataUri('data:image/png;base64,$tinyPngBase64'), tinyPng);
    expect(() => decodeDataUri('not a uri'), throwsFormatException);
    expect(parseHexColor('#0078ff').toARGB32(), 0xFF0078FF);
  });
}
