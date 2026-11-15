import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/painting.dart';

/// One captured photo (LED on, or the optional LED off), as JPEG bytes.
class FootPhoto {
  final Uint8List bytes;
  final int? width;
  final int? height;
  final DateTime capturedAt;

  FootPhoto(this.bytes, {this.width, this.height, DateTime? capturedAt})
    : capturedAt = capturedAt ?? DateTime.now();
}

class ArchVerdict {
  /// `high`, `normal` or `flat`.
  final String code;
  final String label;
  final double normalLow;
  final double normalHigh;

  /// One-sentence assessment of the sole (empty on older Pi servers).
  final String comment;

  const ArchVerdict({
    required this.code,
    required this.label,
    required this.normalLow,
    required this.normalHigh,
    this.comment = '',
  });

  factory ArchVerdict.fromJson(Map<String, dynamic> json) => ArchVerdict(
    code: json['code'] as String,
    label: json['label'] as String,
    normalLow: (json['normal_low'] as num).toDouble(),
    normalHigh: (json['normal_high'] as num).toDouble(),
    comment: json['comment'] as String? ?? '',
  );
}

class FootZone {
  final String key;
  final String name;
  final int area;
  final double percent;
  final Color color;

  const FootZone({
    required this.key,
    required this.name,
    required this.area,
    required this.percent,
    required this.color,
  });

  factory FootZone.fromJson(Map<String, dynamic> json) => FootZone(
    key: json['key'] as String,
    name: json['name'] as String,
    area: (json['area'] as num).toInt(),
    percent: (json['percent'] as num).toDouble(),
    color: parseHexColor(json['color'] as String? ?? '#999999'),
  );
}

/// A point in pixels of the analysed photo.
class FootPoint {
  final double x;
  final double y;

  const FootPoint(this.x, this.y);

  static FootPoint? fromJson(Object? json) {
    if (json is! Map) return null;
    final x = json['x'];
    final y = json['y'];
    if (x is! num || y is! num) return null;
    return FootPoint(x.toDouble(), y.toDouble());
  }
}

/// How the Pi found the footprint.
enum FootprintMode {
  /// LED-coloured area of the LED-on photo (any LED colour).
  color,

  /// Pixels that got brighter when the LED was switched on (LED on − LED off).
  pair,
}

/// Response of `POST /api/analyze`.
class FootAnalysis {
  final int age;
  final bool flip;
  final FootprintMode mode;

  /// The Pi found the two photos in the wrong slots and swapped them.
  final bool swapped;

  /// Mean colour of the LED-lit area (colour mode only).
  final Color? ledColor;
  final double archIndex;

  /// K: back of the heel. J: front of the sole, at the toe gap.
  final FootPoint? heel;
  final FootPoint? soleEnd;

  /// Foot length L = |KJ| in pixels, and L / 3 (length of each zone A, B, C).
  final double? lengthPx;
  final double? thirdPx;

  /// Null when there is no reference range for the age (under 4 years).
  final ArchVerdict? verdict;
  final List<FootZone> zones;
  final bool toesExcluded;
  final bool touchesEdge;
  final Uint8List footprintImage;
  final Uint8List overlayImage;

  const FootAnalysis({
    required this.age,
    required this.flip,
    this.mode = FootprintMode.pair,
    this.swapped = false,
    this.ledColor,
    required this.archIndex,
    this.heel,
    this.soleEnd,
    this.lengthPx,
    this.thirdPx,
    required this.verdict,
    required this.zones,
    required this.toesExcluded,
    required this.touchesEdge,
    required this.footprintImage,
    required this.overlayImage,
  });

  factory FootAnalysis.fromJson(Map<String, dynamic> json) {
    final images = Map<String, dynamic>.from(json['images'] as Map);
    final landmarks = json['landmarks'] is Map
        ? Map<String, dynamic>.from(json['landmarks'] as Map)
        : const <String, dynamic>{};
    final ledColor = json['led_color'];
    return FootAnalysis(
      age: (json['age'] as num).toInt(),
      flip: json['flip'] == true,
      mode: json['mode'] == 'color' ? FootprintMode.color : FootprintMode.pair,
      swapped: json['swapped'] == true,
      ledColor: ledColor is String ? parseHexColor(ledColor) : null,
      archIndex: (json['arch_index'] as num).toDouble(),
      heel: FootPoint.fromJson(landmarks['K']),
      soleEnd: FootPoint.fromJson(landmarks['J']),
      lengthPx: (json['length_px'] as num?)?.toDouble(),
      thirdPx: (json['third_px'] as num?)?.toDouble(),
      verdict: json['verdict'] is Map
          ? ArchVerdict.fromJson(Map<String, dynamic>.from(json['verdict']))
          : null,
      zones: (json['zones'] as List)
          .map((z) => FootZone.fromJson(Map<String, dynamic>.from(z as Map)))
          .toList(),
      toesExcluded: json['toes_excluded'] == true,
      touchesEdge: json['touches_edge'] == true,
      footprintImage: decodeDataUri(images['footprint'] as String),
      overlayImage: decodeDataUri(images['overlay'] as String),
    );
  }
}

/// Decodes `data:image/jpeg;base64,...` into bytes.
Uint8List decodeDataUri(String uri) {
  final comma = uri.indexOf(',');
  if (!uri.startsWith('data:') || comma < 0) {
    throw const FormatException('Expected a base64 data URI');
  }
  return base64Decode(uri.substring(comma + 1));
}

Color parseHexColor(String hex) {
  final value = hex.replaceFirst('#', '');
  if (value.length != 6) return const Color(0xFF999999);
  return Color(0xFF000000 | int.parse(value, radix: 16));
}
