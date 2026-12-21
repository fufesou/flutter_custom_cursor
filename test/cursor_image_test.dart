import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_custom_cursor/src/cursor_image.dart';

const _channels = 4;
const _alpha = 3;
const _side = 64;
const _center = ui.Offset(32, 32);
const _color = ui.Color(0x80402010);
const _white = ui.Color(0xffffffff);

Future<ui.Image> _paint(ui.Rect rect,
    {int width = 7, int height = 19, ui.Color color = _color}) {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(rect, ui.Paint()..color = color);
  final picture = recorder.endRecording();
  return picture.toImage(width, height).whenComplete(picture.dispose);
}

void _scalingTests() {
  for (final platform in [
    TargetPlatform.macOS,
    TargetPlatform.linux,
    TargetPlatform.windows
  ]) {
    test('$platform keeps a centered one-pixel stroke sharp at 95% scale',
        _Raster(platform, 1).checkCenteredStroke);
    test('$platform preserves the last row and column when shrinking',
        _Raster(platform, 1).checkEdges);
    for (final dpr in [1.0, 1.25, 2.0]) {
      final raster = _Raster(platform, dpr);
      test('$platform DPR $dpr preserves the full image and hotspot',
          raster.checkImage);
      test('$platform DPR $dpr keeps thin cursor axes and hotspots valid',
          raster.checkThin);
      test('$platform DPR $dpr preserves sparse strokes when downscaling',
          raster.checkStrokes);
    }
  }
  for (final (side, zoom, size, hot) in [
    (34, 1.75, 60, 58),
    (30, 0.849999, 25, 24),
    (30, 0.85, 26, 25),
    (30, 0.850001, 26, 25),
  ]) {
    test('Windows keeps size and hotspot across DPRs at zoom $zoom', () async {
      final image = await createTestImage(width: side, height: side);
      addTearDown(image.dispose);
      final corner = ui.Offset(side - 1.0, side - 1.0);
      for (final dpr in [1.0, 1.25, 1.5, 1.75, 2.0]) {
        final args = await _Raster(TargetPlatform.windows, dpr)
            .encode(image, corner, zoom / dpr);
        expect((args['width'], args['height']), (size, size),
            reason: 'DPR $dpr');
        expect((args['hotX'], args['hotY']), (hot, hot), reason: 'DPR $dpr');
      }
    });
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _scalingTests();
  test('rejects invalid scales, DPRs and source hotspots', () async {
    final image = await createTestImage(width: 7, height: 19);
    addTearDown(image.dispose);
    const raster = _Raster(TargetPlatform.macOS, 1);
    for (final value in [0.0, -1.0, double.nan, double.infinity]) {
      await expectLater(
          raster.encode(image, ui.Offset.zero, value), throwsArgumentError);
      final invalidDpr = _Raster(raster.platform, value);
      await expectLater(
          invalidDpr.encode(image, ui.Offset.zero, 1), throwsArgumentError);
    }
    for (final hotSpot in [
      const ui.Offset(-1, 0),
      const ui.Offset(0, -1),
      ui.Offset(image.width.toDouble(), 0),
      ui.Offset(0, image.height.toDouble()),
      const ui.Offset(double.nan, 0),
      const ui.Offset(0, double.nan),
    ]) {
      await expectLater(raster.encode(image, hotSpot, 1), throwsArgumentError);
    }
  });
  test('owns an image handle while asynchronous encoding is in progress',
      () async {
    final image = await createTestImage(width: 7, height: 19);
    final encoding =
        const _Raster(TargetPlatform.macOS, 2).encode(image, ui.Offset.zero, 1);
    image.dispose();
    expect((await encoding)['height'], 38);
  });
}

class _Raster {
  final TargetPlatform platform;
  final double dpr;
  const _Raster(this.platform, this.dpr);

  bool get linux => platform == TargetPlatform.linux;
  bool get windows => platform == TargetPlatform.windows;
  double get ratio => linux ? dpr.ceilToDouble() : dpr;

  Future<Map<String, dynamic>> encode(
          ui.Image image, ui.Offset hotSpot, double scale) =>
      encodeCursorImage(
          name: 'edit',
          image: image,
          hotSpot: hotSpot,
          scale: scale,
          devicePixelRatio: dpr,
          platform: platform);

  Future<Uint8List> pixels(Map<String, dynamic> args) async {
    final bytes = args['buffer'] as Uint8List;
    if (windows) return bytes;
    final codec = await ui.instantiateImageCodec(bytes);
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    try {
      expect((image.width, image.height), (args['width'], args['height']));
      final data =
          await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      return Uint8List.sublistView(data!);
    } finally {
      image.dispose();
    }
  }

  Future<void> checkImage() async {
    final image = await _paint(const ui.Rect.fromLTWH(0, 0, 7, 19));
    addTearDown(image.dispose);
    final args = await encode(image, const ui.Offset(3, 17), 0.75);
    final width = linux ? 5 * ratio.toInt() : (7 * 0.75 * dpr).round();
    final height = linux ? 14 * ratio.toInt() : (19 * 0.75 * dpr).round();
    final stride = linux ? height : width;
    expect((args['width'], args['height']), (stride, height));
    expect(args['imagePixelRatio'], ratio);
    double hotspot(double value) {
      if (linux) return (value / ratio).round() * ratio;
      return windows ? value.roundToDouble() : value;
    }

    expect(args['hotX'], hotspot(3 * width / 7));
    expect(args['hotY'], hotspot(17 * height / 19));
    final bytes = await pixels(args);
    List<int> pixel(int index) =>
        bytes.sublist(index * _channels, (index + 1) * _channels);
    expect(bytes.length, stride * height * _channels);
    if (windows) {
      const bgra = [0x10, 0x20, 0x40, 0x80];
      expect(pixel(0), bgra);
      expect(pixel(stride * height - 1), bgra);
    } else {
      expect(pixel((height - 1) * stride), [0x40, 0x20, 0x10, 0x80]);
      if (linux) expect(pixel(stride - 1), [0, 0, 0, 0]);
    }
  }

  Future<void> checkThin() async {
    const minimumSize = 12;
    final shortSide = linux ? ratio.toInt() : 1;
    final longSide = (minimumSize * ratio).round();
    for (final (width, height) in [(2, _side), (_side, 2)]) {
      final image = await _paint(
          ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
          width: width,
          height: height);
      addTearDown(image.dispose);
      final corner = ui.Offset(width - 1.0, height - 1.0);
      final args = await encode(image, corner, minimumSize / _side);
      final w = width == _side ? longSide : shortSide;
      final h = height == _side ? longSide : shortSide;
      expect((args['width'], args['height']),
          linux ? (longSide, longSide) : (w, h));
      if (linux) {
        final bytes = await pixels(args);
        int alpha(int x, int y) =>
            bytes[(y * longSide + x) * _channels + _alpha];
        expect(alpha(w - 1, h - 1), greaterThan(0));
        expect(w < longSide ? alpha(w, 0) : alpha(0, h), 0);
      }
      if (platform == TargetPlatform.macOS) {
        expect(args['hotX'], corner.dx * w / width);
        expect(args['hotY'], corner.dy * h / height);
      } else {
        expect((args['hotX'], args['hotY']), (w - shortSide, h - shortSide));
      }
    }
  }

  Future<void> checkCenteredStroke() async {
    const scale = 0.95;
    const tolerance = 20;
    for (final side in [31, 33, 35]) {
      final center = (side ~/ 2).toDouble();
      final image = await _paint(
          ui.Rect.fromLTWH(center, 0, 1, side.toDouble()),
          width: side,
          height: side,
          color: _white);
      final args = await encode(image, ui.Offset(center, 0), scale)
          .whenComplete(image.dispose);
      final size = (side * scale).round();
      expect((args['width'], args['height']), (size, size));
      final bytes = await pixels(args);
      final middle = (size * size) ~/ 2;
      int alpha(int dx) => bytes[(middle + dx) * _channels + _alpha];
      expect(alpha(0), closeTo(255, tolerance), reason: 'Center of $side px');
      expect([alpha(-1), alpha(1)], everyElement(lessThan(tolerance)));
    }
  }

  Future<void> checkEdges() async {
    const scale = 0.05;
    for (final side in [255, 256, 257, 511, 512]) {
      final edge = side - 1.0;
      final size = (side * scale).round();
      for (final stroke in [
        ui.Rect.fromLTWH(edge, 0, 1, side.toDouble()),
        ui.Rect.fromLTWH(0, edge, side.toDouble(), 1),
      ]) {
        final image =
            await _paint(stroke, width: side, height: side, color: _white);
        final encoding = encode(image, ui.Offset(edge, edge), scale);
        image.dispose();
        final args = await encoding;
        expect((args['width'], args['height']), (size, size));
        final bytes = await pixels(args);
        expect(bytes.last, closeTo(255 * size / side, 2),
            reason: 'Last pixel of $stroke on a $side px cursor');
      }
    }
  }

  Future<void> checkStrokes() async {
    for (final position in [31.0, 32.0, 33.0]) {
      for (final stroke in [
        ui.Rect.fromLTWH(position, 0, 1, _side.toDouble()),
        ui.Rect.fromLTWH(0, position, _side.toDouble(), 1)
      ]) {
        final image =
            await _paint(stroke, width: _side, height: _side, color: _white);
        addTearDown(image.dispose);
        for (final scale in [0.25, 0.5, 1.0, 2.0]) {
          final args = await encode(image, _center, scale);
          final size = (_side * scale * ratio).round();
          expect((args['width'], args['height']), (size, size));
          expect((args['hotX'], args['hotY']), (size / 2, size / 2));
          final bytes = await pixels(args);
          final alpha = [
            for (var i = _alpha; i < bytes.length; i += _channels) bytes[i]
          ];
          final reason = '$stroke scale=$scale DPR=$dpr';
          final line = ((position + 0.5) * size / _side).floor();
          final samples = Iterable.generate(
              size,
              (i) =>
                  alpha[stroke.width == 1 ? i * size + line : line * size + i]);
          expect(samples, everyElement(greaterThan(0)), reason: reason);
          // At fractional scales, total alpha varies with subpixel placement.
          if (size % _side != 0 && _side % size != 0) continue;
          final coverage = alpha.reduce((a, b) => a + b);
          expect(coverage, closeTo(alpha.length * 255 / _side, size),
              reason: reason);
        }
      }
    }
  }
}
