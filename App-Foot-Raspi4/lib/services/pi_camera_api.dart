import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

import '../models/camera_status.dart';
import '../models/foot_analysis.dart';

class PiCameraException implements Exception {
  final String message;
  final int? statusCode;
  final bool isTimeout;
  final bool isNetworkError;

  /// Short machine-readable reason sent with HTTP 422 (no footprint found).
  final String? reason;

  const PiCameraException({
    required this.message,
    this.statusCode,
    this.isTimeout = false,
    this.isNetworkError = false,
    this.reason,
  });

  bool get noFootprint => statusCode == 422;

  @override
  String toString() => message;
}

/// Client for the Pi FootScan HTTP API (see API.md in the Pi project).
class PiCameraApi {
  static const minApiVersion = 2;

  final String baseUrl;
  final Uri baseUri;
  final Dio dio;
  final CookieJar cookieJar;

  PiCameraApi(this.baseUrl, {Dio? customDio, CookieJar? customCookieJar})
    : baseUri = Uri.parse(baseUrl),
      cookieJar = customCookieJar ?? CookieJar(),
      dio =
          customDio ??
          Dio(
            BaseOptions(
              baseUrl: baseUrl,
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 20),
              sendTimeout: const Duration(seconds: 20),
            ),
          ) {
    if (customDio == null) {
      dio.interceptors.add(CookieManager(cookieJar));
    }
  }

  String get streamUrl => '$baseUrl/stream.mjpg';

  /// `GET /` stores Django's `csrftoken` cookie, required for every POST.
  Future<void> initialize() async {
    try {
      await dio.get<String>(
        '/',
        options: Options(
          responseType: ResponseType.plain,
          validateStatus: (status) => status != null && status < 500,
        ),
      );
    } on DioException catch (e) {
      throw _mapDioError(e, 'Could not reach the Raspberry Pi at $baseUrl');
    }
  }

  Future<String> getCsrfToken() async {
    final cookies = await cookieJar.loadForRequest(baseUri);
    for (final cookie in cookies) {
      if (cookie.name == 'csrftoken' && cookie.value.isNotEmpty) {
        return cookie.value;
      }
    }
    throw const PiCameraException(
      message: 'CSRF token not found. Connect to the Pi again.',
      statusCode: 403,
    );
  }

  Future<String> _csrf() async {
    try {
      return await getCsrfToken();
    } on PiCameraException {
      await initialize();
      return getCsrfToken();
    }
  }

  /// `GET /api/status`.
  Future<CameraStatus> getStatus() async {
    try {
      final response = await dio.get<Map<String, dynamic>>('/api/status');
      return CameraStatus.fromJson(response.data!);
    } on DioException catch (e) {
      throw _mapDioError(e, 'Could not read the camera status');
    }
  }

  /// `POST /api/capture`: one still photo, the median of [frames] new frames.
  Future<FootPhoto> capturePhoto({int? frames}) async {
    final token = await _csrf();
    try {
      final response = await dio.post<List<int>>(
        '/api/capture',
        data: jsonEncode({'frames': ?frames}),
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.bytes,
          headers: {'X-CSRFToken': token},
        ),
      );
      final bytes = Uint8List.fromList(response.data ?? const []);
      if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
        throw const PiCameraException(
          message: 'The Pi did not return a JPEG photo.',
        );
      }
      return FootPhoto(
        bytes,
        width: int.tryParse(response.headers.value('x-image-width') ?? ''),
        height: int.tryParse(response.headers.value('x-image-height') ?? ''),
      );
    } on DioException catch (e) {
      throw _mapDioError(e, 'Capture failed');
    }
  }

  /// `POST /api/analyze` with the LED-on photo and, optionally, the LED-off
  /// photo. The Pi cuts out the LED-coloured area of the LED-on photo; the
  /// LED-off photo is only a backup (LED on − LED off), e.g. for a white LED.
  Future<FootAnalysis> analyze({
    required FootPhoto ledOn,
    FootPhoto? ledOff,
    required int age,
    bool flip = false,
  }) async {
    final token = await _csrf();
    final form = FormData.fromMap({
      if (ledOff != null)
        'photo_off': MultipartFile.fromBytes(
          ledOff.bytes,
          filename: 'led-off.jpg',
          contentType: DioMediaType('image', 'jpeg'),
        ),
      'photo_on': MultipartFile.fromBytes(
        ledOn.bytes,
        filename: 'led-on.jpg',
        contentType: DioMediaType('image', 'jpeg'),
      ),
      'age': '$age',
      'flip': flip ? '1' : '0',
    });
    try {
      final response = await dio.post<Map<String, dynamic>>(
        '/api/analyze',
        data: form,
        options: Options(
          headers: {'X-CSRFToken': token},
          receiveTimeout: const Duration(seconds: 60),
        ),
      );
      return FootAnalysis.fromJson(response.data!);
    } on DioException catch (e) {
      throw _mapDioError(e, 'Analysis failed');
    }
  }

  /// `POST /api/settings`; send only the fields that change.
  Future<CameraStatus> updateSettings(Map<String, Object> changes) async {
    final token = await _csrf();
    try {
      final response = await dio.post<Map<String, dynamic>>(
        '/api/settings',
        data: jsonEncode(changes),
        options: Options(
          contentType: Headers.jsonContentType,
          headers: {'X-CSRFToken': token},
        ),
      );
      return CameraStatus.fromJson(response.data!);
    } on DioException catch (e) {
      throw _mapDioError(e, 'Could not change the camera settings');
    }
  }

  PiCameraException _mapDioError(DioException e, String context) {
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return PiCameraException(
          message: '$context: the Raspberry Pi did not answer in time.',
          isTimeout: true,
        );
      case DioExceptionType.connectionError:
        return PiCameraException(
          message:
              '$context: cannot reach $baseUrl. Check that the phone is on the '
              'same Wi-Fi as the Pi and the server is running.',
          isNetworkError: true,
        );
      default:
        break;
    }

    final code = e.response?.statusCode;
    final body = _errorBody(e.response?.data);
    final serverError = body?['error']?.toString();
    if (serverError != null && serverError.isNotEmpty) {
      return PiCameraException(
        message: serverError,
        statusCode: code,
        reason: body?['reason']?.toString(),
      );
    }
    final message = switch (code) {
      400 => 'The Pi rejected the request (invalid photo or value).',
      403 => 'Security check failed (CSRF). Connect to the Pi again.',
      404 => 'This Pi server does not support Pi FootScan. Update the Pi.',
      422 => 'No footprint was found in the photo.',
      500 => 'The Raspberry Pi had an internal error.',
      503 => 'The camera has no image yet. Check the camera and try again.',
      _ => '$context (HTTP ${code ?? '?'}).',
    };
    return PiCameraException(message: message, statusCode: code);
  }

  static Map<String, dynamic>? _errorBody(Object? data) {
    try {
      if (data is Map) return Map<String, dynamic>.from(data);
      if (data is List<int>) data = utf8.decode(data);
      if (data is String && data.isNotEmpty) {
        final decoded = jsonDecode(data);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      // Not a JSON error body.
    }
    return null;
  }
}
