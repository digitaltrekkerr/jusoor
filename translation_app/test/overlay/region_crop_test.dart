import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:translation_app/overlay/region_crop.dart';

void main() {
  group('fitContain', () {
    test('centers a portrait capture in a shorter view', () {
      final fit = fitContain(const Size(1080, 2400), const Size(400, 800));
      expect(fit.scale, closeTo(1 / 3, 1e-9));
      expect(fit.offset, const Offset(20, 0));
    });

    test('centers a landscape capture vertically', () {
      final fit = fitContain(const Size(2000, 1000), const Size(400, 800));
      expect(fit.scale, closeTo(0.2, 1e-9));
      expect(fit.offset, const Offset(0, 300));
    });
  });

  test('view and image coordinates round-trip', () {
    const scale = 2.5;
    const offset = Offset(13, -7);
    const point = Offset(120, 340);
    final image = viewToImage(point, scale: scale, offset: offset);
    expect(
      imageToView(image, scale: scale, offset: offset),
      offsetMoreOrLessEquals(point),
    );
  });

  test('zoomAround keeps the image point under the fingers anchored', () {
    const startFocal = Offset(150, 200);
    final start = fitContain(const Size(200, 400), const Size(300, 600));
    final zoom = zoomAround(
      startFocal: startFocal,
      currentFocal: startFocal,
      startScale: start.scale,
      startOffset: start.offset,
      gestureScale: 2,
      fitScale: start.scale,
    );
    expect(zoom.scale, closeTo(start.scale * 2, 1e-9));
    expect(
      imageToView(
        viewToImage(startFocal, scale: start.scale, offset: start.offset),
        scale: zoom.scale,
        offset: zoom.offset,
      ),
      offsetMoreOrLessEquals(startFocal),
    );
  });

  test('zoomAround clamps a pinch-out to the fitted scale', () {
    final start = fitContain(const Size(200, 400), const Size(300, 600));
    final zoom = zoomAround(
      startFocal: const Offset(150, 300),
      currentFocal: const Offset(150, 300),
      startScale: start.scale,
      startOffset: start.offset,
      gestureScale: 0.2,
      fitScale: start.scale,
    );
    expect(zoom.scale, closeTo(start.scale, 1e-9));
    expect(zoom.offset, offsetMoreOrLessEquals(start.offset));
  });

  test('clampScale never zooms below the fit or past 8x of it', () {
    expect(clampScale(0.1, 0.5), 0.5);
    expect(clampScale(100, 0.5), 4.0);
    expect(clampScale(1.25, 0.5), 1.25);
  });

  test('normalizeSelection clamps to the image', () {
    final rect = normalizeSelection(
      const Rect.fromLTRB(-40, 900, 60, 5000),
      const Size(1080, 2400),
    );
    expect(rect.left, 0);
    expect(rect.top, 900);
    expect(rect.bottom, 2400);
  });

  test('normalizeSelection grows a hugging selection to the minimum side', () {
    final tiny = normalizeSelection(
      const Rect.fromLTWH(1070, 2390, 2, 2),
      const Size(1080, 2400),
      minSide: kRegionMinSidePx,
    );
    expect(tiny.width, greaterThanOrEqualTo(kRegionMinSidePx));
    expect(tiny.height, greaterThanOrEqualTo(kRegionMinSidePx));
    expect(tiny.right, lessThanOrEqualTo(1080));
    expect(tiny.bottom, lessThanOrEqualTo(2400));
  });

  group('hitCorner', () {
    const viewRect = Rect.fromLTRB(100, 200, 300, 400);

    test('grabs the corner under the finger', () {
      expect(hitCorner(viewRect, const Offset(104, 197)), RegionCorner.topLeft);
      expect(
        hitCorner(viewRect, const Offset(296, 402)),
        RegionCorner.bottomRight,
      );
    });

    test('returns null away from every corner', () {
      expect(hitCorner(viewRect, const Offset(200, 300)), isNull);
    });
  });

  group('resizeFromCorner', () {
    const image = Size(1080, 2400);
    const rect = Rect.fromLTRB(100, 200, 400, 600);

    test('dragging the top-left past the right edge stops at the minimum', () {
      final resized = resizeFromCorner(
        rect,
        RegionCorner.topLeft,
        const Offset(900, 900),
        image,
      );
      expect(resized.right, 400);
      expect(resized.bottom, 600);
      expect(resized.width, closeTo(kRegionMinSidePx, 1e-9));
      expect(resized.height, closeTo(kRegionMinSidePx, 1e-9));
    });

    test('dragging beyond the image clamps to its bounds', () {
      final resized = resizeFromCorner(
        rect,
        RegionCorner.bottomRight,
        const Offset(5000, 5000),
        image,
      );
      expect(resized.right, 1080);
      expect(resized.bottom, 2400);
    });

    test('dragging a corner inward shrinks the selection', () {
      final resized = resizeFromCorner(
        rect,
        RegionCorner.bottomRight,
        const Offset(-100, -200),
        image,
      );
      expect(resized, const Rect.fromLTRB(100, 200, 300, 400));
    });
  });

  test('moveInside keeps the whole box on the image', () {
    const image = Size(1080, 2400);
    const rect = Rect.fromLTRB(100, 200, 400, 600);
    expect(
      moveInside(rect, const Offset(-500, -500), image),
      const Rect.fromLTRB(0, 0, 300, 400),
    );
    expect(
      moveInside(rect, const Offset(5000, 5000), image),
      const Rect.fromLTRB(780, 2000, 1080, 2400),
    );
  });

  testWidgets('cropToPng cuts exactly the requested pixels', (tester) async {
    await tester.runAsync(() async {
      // 40x20 image: left half red, right half blue.
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.drawRect(
        const Rect.fromLTWH(0, 0, 20, 20),
        Paint()..color = const Color(0xFFFF0000),
      );
      canvas.drawRect(
        const Rect.fromLTWH(20, 0, 20, 20),
        Paint()..color = const Color(0xFF0000FF),
      );
      final source = await recorder.endRecording().toImage(40, 20);

      final png = await cropToPng(source, const Rect.fromLTRB(20, 0, 40, 20));
      source.dispose();

      expect(png, isA<Uint8List>());
      final decoded = await decodeImageFromList(png);
      expect(decoded.width, 20);
      expect(decoded.height, 20);
      final data = await decoded.toByteData();
      // First pixel of the crop must be the blue half.
      final pixel = data!.getUint32(0);
      expect(pixel & 0xFF, greaterThan(200)); // blue channel
      expect((pixel >> 16) & 0xFF, lessThan(60)); // red channel
      decoded.dispose();
    });
  });
}
