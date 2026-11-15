import 'package:shared_preferences/shared_preferences.dart';

class AppPreferences {
  static const String _keyBaseUrl = 'pi_base_url';
  static const String _keyAge = 'last_age';
  static const String _keyCaptureFrames = 'capture_frames';
  static const String defaultUrl = 'http://192.168.1.31:8000';
  static const int defaultAge = 25;

  static Future<String> getBaseUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_keyBaseUrl);
    if (saved != null && saved.trim().isNotEmpty) {
      return normalizeUrl(saved);
    }
    return defaultUrl;
  }

  static Future<void> setBaseUrl(String url) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_keyBaseUrl, normalizeUrl(url));
  }

  /// Last age entered on the scan screen.
  static Future<int> getAge() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_keyAge) ?? defaultAge;
  }

  static Future<void> setAge(int age) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyAge, age);
  }

  /// Frames combined into each photo; null = the Pi's default.
  static Future<int?> getCaptureFrames() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_keyCaptureFrames);
  }

  static Future<void> setCaptureFrames(int? frames) async {
    final prefs = await SharedPreferences.getInstance();
    if (frames == null) {
      await prefs.remove(_keyCaptureFrames);
    } else {
      await prefs.setInt(_keyCaptureFrames, frames);
    }
  }

  /// Normalizes the user-entered base URL: trims it, adds `http://` when the
  /// scheme is missing and removes trailing slashes. Invalid input returns
  /// [defaultUrl].
  static String normalizeUrl(String input) {
    var trimmed = input.trim();
    if (trimmed.isEmpty) return defaultUrl;

    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      trimmed = 'http://$trimmed';
    }
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) return defaultUrl;
    return trimmed;
  }

  static bool isValidUrl(String input) {
    if (input.trim().isEmpty) return false;
    var candidate = input.trim();
    if (!candidate.startsWith('http://') && !candidate.startsWith('https://')) {
      candidate = 'http://$candidate';
    }
    final uri = Uri.tryParse(candidate);
    return uri != null && uri.hasScheme && uri.host.isNotEmpty;
  }
}
