import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// A valid 1×1 PNG, so `Image.memory` can decode it in widget tests.
const tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';

Uint8List get tinyPng => base64Decode(tinyPngBase64);

/// A valid 2×2 grey JPEG, as returned by `POST /api/capture`.
const tinyJpegBase64 =
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAIBAQEBAQIBAQECAgICAgQDAgICAgUEBAMEBgUGBgYFBgYGBwkIBgcJBwYGCAsICQoKCgoKBggLDAsKDAkKCgr/2wBDAQICAgICAgUDAwUKBwYHCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgoKCgr/wAARCAACAAIDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwAooooA/9k=';

final fakeJpeg = base64Decode(tinyJpegBase64);

Map<String, dynamic> statusJson({bool ok = true, int? apiVersion = 2}) => {
  'ok': ok,
  'error': ok ? '' : 'Could not open /dev/video0 or read a frame',
  'width': 640,
  'height': 480,
  'fourcc': 'MJPG',
  'fps': 15.0,
  'clients': 0,
  'settings': {'rotate': 90, 'flip_h': true, 'flip_v': false},
  if (apiVersion != null) 'service': 'footscan',
  'api_version': ?apiVersion,
  'capture': {'default_frames': 5, 'min_frames': 1, 'max_frames': 15},
  'analysis': {'max_image_bytes': 12582912, 'min_age': 0, 'max_age': 120},
};

Map<String, dynamic> analysisJson({
  String? verdictCode = 'normal',
  bool flip = false,
  bool touchesEdge = false,
  String mode = 'color',
  bool swapped = false,
}) => {
  'ok': true,
  'age': 25,
  'flip': flip,
  'mode': mode,
  'swapped': swapped,
  'led_color': mode == 'color' ? '#9e1712' : null,
  'arch_index': 0.2526,
  'landmarks': {
    'K': {'x': 131.2, 'y': 322.9},
    'J': {'x': 127.4, 'y': 70.1},
  },
  'length_px': 252.8,
  'third_px': 84.3,
  'verdict': verdictCode == null
      ? null
      : {
          'code': verdictCode,
          'label': switch (verdictCode) {
            'high' => 'High arch',
            'flat' => 'Flat foot',
            _ => 'Normal arch',
          },
          'normal_low': 0.21,
          'normal_high': 0.26,
          'comment':
              'AI = 0.253, normal range 0.210 - 0.260. The midfoot (B) contact '
              'is in the normal range, so the arch has a normal height.',
        },
  'zones': [
    {
      'key': 'heel',
      'name': 'Heel',
      'area': 5737,
      'percent': 31.3,
      'color': '#0078ff',
    },
    {
      'key': 'midfoot',
      'name': 'Midfoot',
      'area': 4630,
      'percent': 25.3,
      'color': '#ffdc00',
    },
    {
      'key': 'forefoot',
      'name': 'Forefoot',
      'area': 7962,
      'percent': 43.4,
      'color': '#50c800',
    },
  ],
  'footprint_pixels': 20272,
  'toes_excluded': true,
  'touches_edge': touchesEdge,
  'backlit': false,
  'image_size': {'width': 270, 'height': 361},
  'images': {
    'footprint': 'data:image/png;base64,$tinyPngBase64',
    'overlay': 'data:image/png;base64,$tinyPngBase64',
  },
};

/// Dio adapter answering requests from a handler, for API tests.
class MockAdapter implements HttpClientAdapter {
  final MockResponse Function(RequestOptions options, Uint8List body) handler;
  final requests = <RequestOptions>[];

  MockAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final chunks = <int>[];
    if (requestStream != null) {
      await for (final chunk in requestStream) {
        chunks.addAll(chunk);
      }
    }
    final response = handler(options, Uint8List.fromList(chunks));
    return ResponseBody.fromBytes(
      response.bytes,
      response.status,
      headers: response.headers,
    );
  }

  @override
  void close({bool force = false}) {}
}

class MockResponse {
  final int status;
  final Uint8List bytes;
  final Map<String, List<String>> headers;

  MockResponse.json(
    Object data, {
    this.status = 200,
    Map<String, List<String>>? extra,
  }) : bytes = Uint8List.fromList(utf8.encode(jsonEncode(data))),
       headers = {
         Headers.contentTypeHeader: [Headers.jsonContentType],
         ...?extra,
       };

  MockResponse.bytes(
    this.bytes, {
    this.status = 200,
    Map<String, List<String>>? extra,
  }) : headers = {
         Headers.contentTypeHeader: ['image/jpeg'],
         ...?extra,
       };

  MockResponse.html({Map<String, List<String>>? extra})
    : status = 200,
      bytes = Uint8List.fromList(utf8.encode('<html></html>')),
      headers = {
        Headers.contentTypeHeader: ['text/html'],
        ...?extra,
      };
}
