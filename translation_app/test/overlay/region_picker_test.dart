import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:translation_app/overlay/region_picker.dart';

/// Encodes a solid-colour PNG of [width]×[height] without touching the disk.
Future<Uint8List> _solidPng(int width, int height) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFF264653),
  );
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

void main() {
  testWidgets('a lasso becomes a selection that can be cropped', (
    tester,
  ) async {
    late Uint8List capture;
    await tester.runAsync(() async {
      capture = await _solidPng(200, 100);
    });

    Uint8List? confirmed;
    var cancelled = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: 300,
            height: 300,
            child: RegionPicker(
              imageBytes: capture,
              onCancel: () => cancelled = true,
              onConfirm: (png) => confirmed = png,
            ),
          ),
        ),
      ),
    );

    // Let the codec hand back the frame (real async work, hence runAsync),
    // then rebuild with the image.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();

    expect(find.byType(CustomPaint), findsWidgets);
    expect(find.text('Select an area first'), findsOneWidget);

    // One-finger lasso across the middle of the fitted capture.
    final gesture = await tester.startGesture(const Offset(60, 100));
    for (var step = 1; step <= 6; step++) {
      await gesture.moveTo(Offset(60 + 30.0 * step, 100 + 20.0 * step));
    }
    await gesture.up();
    await tester.pump();

    expect(find.text('Translate selection'), findsOneWidget);

    await tester.tap(find.text('Translate selection'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();

    expect(cancelled, isFalse);
    expect(confirmed, isNotNull);
    expect(confirmed!.length, greaterThan(50));

    final decoded = await tester.runAsync(
      () => decodeImageFromList(confirmed!),
    );
    // The lasso covered 180×120 view px at the 1.5× fit scale → ~120×80 image
    // px; the image is only 100 px tall, so height clamps to it.
    expect(decoded!.width, inInclusiveRange(115, 125));
    expect(decoded.height, inInclusiveRange(75, 85));
    decoded.dispose();
  });

  testWidgets('cancel reports back without cropping', (tester) async {
    late Uint8List capture;
    await tester.runAsync(() async {
      capture = await _solidPng(50, 50);
    });

    var cancelled = false;
    await tester.pumpWidget(
      MaterialApp(
        home: SizedBox(
          width: 200,
          height: 200,
          child: RegionPicker(
            imageBytes: capture,
            onCancel: () => cancelled = true,
            onConfirm: (_) => fail('confirm should not fire'),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();

    await tester.tap(find.text('Cancel'));
    expect(cancelled, isTrue);
  });
}
