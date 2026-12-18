import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

TargetPlatform get _desktopPlatform => switch (Platform.operatingSystem) {
      'macos' => TargetPlatform.macOS,
      'linux' => TargetPlatform.linux,
      'windows' => TargetPlatform.windows,
      _ => throw UnsupportedError('Image cursors require a desktop OS.'),
    };

Future<Map<String, dynamic>> encodeCursorImage({
  required String name,
  required ui.Image image,
  required ui.Offset hotSpot,
  required double scale,
  required double devicePixelRatio,
  TargetPlatform? platform,
}) async {
  final os = platform ?? _desktopPlatform;
  bool validScale(double value) => value.isFinite && value > 0;
  if (!validScale(scale) || !validScale(devicePixelRatio)) {
    throw ArgumentError(
        'Cursor scale and devicePixelRatio must be positive and finite.');
  }
  final source =
      ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
  if (!source.contains(hotSpot)) {
    throw ArgumentError.value(
        hotSpot, 'hotSpot', 'Must be inside the source image.');
  }

  // GTK rounds sizes and hotspots in logical pixels before applying its scale.
  final linux = os == TargetPlatform.linux;
  final ratio = linux ? devicePixelRatio.ceilToDouble() : devicePixelRatio;
  const minSize = 1;
  int pixels(int value) => linux
      ? math.max(minSize, (value * scale).round()) * ratio.toInt()
      : math.max(minSize, (value * scale * ratio).round());

  double hotspot(double value, int size) {
    if (os == TargetPlatform.macOS) return value;
    final step = linux ? ratio : 1.0;
    return math.min((value / step).round() * step, size - step);
  }

  final width = pixels(image.width);
  final height = pixels(image.height);
  final target = ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble());
  final raster = await _rasterize(image, source, target, square: linux);
  try {
    return {
      'name': name,
      'buffer': await _encode(raster, os),
      'width': raster.width,
      'height': raster.height,
      'hotX': hotspot(hotSpot.dx * width / source.width, width),
      'hotY': hotspot(hotSpot.dy * height / source.height, height),
      'imagePixelRatio': ratio,
    };
  } finally {
    raster.dispose();
  }
}

// Record the image before the first await so the caller can dispose it immediately.
Future<ui.Image> _rasterize(ui.Image image, ui.Rect source, ui.Rect target,
    {required bool square}) {
  final recorder = ui.PictureRecorder();
  // Bilinear minification can miss thin strokes between sample locations.
  final downscale =
      target.width < source.width || target.height < source.height;
  final paint = ui.Paint()
    ..filterQuality =
        downscale ? ui.FilterQuality.medium : ui.FilterQuality.low;
  ui.Canvas(recorder).drawImageRect(image, source, target, paint);
  final picture = recorder.endRecording();
  // Pad the GTK buffer after scaling so the art and hotspot stay in place.
  final side = square ? math.max(target.width, target.height).toInt() : null;
  return picture
      .toImage(side ?? target.width.toInt(), side ?? target.height.toInt())
      .whenComplete(picture.dispose);
}

Future<Uint8List> _encode(ui.Image image, TargetPlatform platform) async {
  final windows = platform == TargetPlatform.windows;
  final data = await image.toByteData(
      format: windows
          ? ui.ImageByteFormat.rawStraightRgba
          : ui.ImageByteFormat.png);
  if (data == null) {
    throw StateError('Could not encode the cursor image.');
  }
  final buffer = Uint8List.sublistView(data);
  if (windows) {
    const channels = 4;
    const blue = 2;
    for (var offset = 0; offset < buffer.length; offset += channels) {
      final red = buffer[offset];
      buffer[offset] = buffer[offset + blue];
      buffer[offset + blue] = red;
    }
  }
  return buffer;
}
