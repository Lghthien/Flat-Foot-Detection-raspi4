import 'package:flutter_test/flutter_test.dart';
import 'package:foot_app/services/app_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('AppPreferences.normalizeUrl', () {
    test('adds http:// when the scheme is missing', () {
      expect(
        AppPreferences.normalizeUrl('192.168.1.31:8000'),
        'http://192.168.1.31:8000',
      );
    });

    test('strips trailing slashes and whitespace', () {
      expect(
        AppPreferences.normalizeUrl('  http://192.168.1.31:8000/// '),
        'http://192.168.1.31:8000',
      );
    });

    test('keeps https URLs', () {
      expect(
        AppPreferences.normalizeUrl('https://pi.local:8000/'),
        'https://pi.local:8000',
      );
    });

    test('empty input returns the default URL', () {
      expect(AppPreferences.normalizeUrl('   '), AppPreferences.defaultUrl);
    });
  });

  test('isValidUrl', () {
    expect(AppPreferences.isValidUrl('http://192.168.1.1:8000'), isTrue);
    expect(AppPreferences.isValidUrl('192.168.1.1:8000'), isTrue);
    expect(AppPreferences.isValidUrl('raspberrypi.local:8000'), isTrue);
    expect(AppPreferences.isValidUrl(''), isFalse);
    expect(AppPreferences.isValidUrl('http://'), isFalse);
  });

  test('stores age and capture frames', () async {
    SharedPreferences.setMockInitialValues({});
    expect(await AppPreferences.getAge(), AppPreferences.defaultAge);
    await AppPreferences.setAge(12);
    expect(await AppPreferences.getAge(), 12);

    expect(await AppPreferences.getCaptureFrames(), isNull);
    await AppPreferences.setCaptureFrames(9);
    expect(await AppPreferences.getCaptureFrames(), 9);
    await AppPreferences.setCaptureFrames(null);
    expect(await AppPreferences.getCaptureFrames(), isNull);
  });
}
