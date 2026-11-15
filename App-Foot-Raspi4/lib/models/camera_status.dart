/// Response of `GET /api/status` (and `POST /api/settings`).
class CameraStatus {
  final bool ok;
  final String error;
  final int width;
  final int height;
  final double fps;
  final CameraOrientation orientation;

  /// `api_version` reported by the Pi; 0 for an older (pre-FootScan) server.
  final int apiVersion;
  final int defaultCaptureFrames;
  final int minAge;
  final int maxAge;

  const CameraStatus({
    required this.ok,
    this.error = '',
    this.width = 0,
    this.height = 0,
    this.fps = 0,
    this.orientation = const CameraOrientation(),
    this.apiVersion = 0,
    this.defaultCaptureFrames = 5,
    this.minAge = 0,
    this.maxAge = 120,
  });

  /// The Pi runs the FootScan API this app was written for.
  bool get supportsAnalysis => apiVersion >= 2;

  factory CameraStatus.fromJson(Map<String, dynamic> json) {
    final capture = json['capture'] is Map ? json['capture'] as Map : const {};
    final analysis = json['analysis'] is Map
        ? json['analysis'] as Map
        : const {};
    return CameraStatus(
      ok: json['ok'] == true,
      error: json['error']?.toString() ?? '',
      width: _int(json['width']),
      height: _int(json['height']),
      fps: (json['fps'] as num?)?.toDouble() ?? 0,
      orientation: CameraOrientation.fromJson(
        json['settings'] is Map
            ? Map<String, dynamic>.from(json['settings'] as Map)
            : const {},
      ),
      apiVersion: _int(json['api_version']),
      defaultCaptureFrames: _int(capture['default_frames'], 5),
      minAge: _int(analysis['min_age'], 0),
      maxAge: _int(analysis['max_age'], 120),
    );
  }

  /// `POST /api/settings` returns the status without the API metadata, so the
  /// metadata of the previous status is kept.
  CameraStatus mergeCameraState(CameraStatus update) => CameraStatus(
    ok: update.ok,
    error: update.error,
    width: update.width,
    height: update.height,
    fps: update.fps,
    orientation: update.orientation,
    apiVersion: apiVersion,
    defaultCaptureFrames: defaultCaptureFrames,
    minAge: minAge,
    maxAge: maxAge,
  );

  String get resolution => '$width×$height';
}

/// Rotation / mirror settings applied by the Pi to every frame.
class CameraOrientation {
  final int rotate;
  final bool flipH;
  final bool flipV;

  const CameraOrientation({
    this.rotate = 0,
    this.flipH = false,
    this.flipV = false,
  });

  factory CameraOrientation.fromJson(Map<String, dynamic> json) =>
      CameraOrientation(
        rotate: _int(json['rotate']),
        flipH: json['flip_h'] == true,
        flipV: json['flip_v'] == true,
      );

  int get nextRotation => (rotate + 90) % 360;

  String describe() {
    final parts = ['rotated $rotate°'];
    if (flipH) parts.add('mirrored');
    if (flipV) parts.add('flipped');
    return parts.join(', ');
  }
}

int _int(Object? value, [int fallback = 0]) =>
    value is num ? value.toInt() : fallback;
