import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// Smallest selection side, in image pixels.
///
/// Anything narrower is a stray tap, not a lasso.
const double kRegionMinSidePx = 24;

/// Corner order used by [hitCorner] and [resizeFromCorner]: TL, TR, BR, BL.
enum RegionCorner { topLeft, topRight, bottomRight, bottomLeft }

/// Scale and offset that fit an image of [image] inside a view of [view]
/// (`BoxFit.contain`), centered.
({double scale, Offset offset}) fitContain(Size image, Size view) {
  final scale = math.min(view.width / image.width, view.height / image.height);
  return (
    scale: scale,
    offset: Offset(
      (view.width - image.width * scale) / 2,
      (view.height - image.height * scale) / 2,
    ),
  );
}

/// Clamps a zoom factor so the image never shrinks below its fitted size and
/// never exceeds [maxFactor] times that.
double clampScale(double scale, double fitScale, {double maxFactor = 8}) =>
    scale.clamp(fitScale, fitScale * maxFactor);

/// Zoom/pan transform for a pinch: the image point under the fingers at
/// gesture start stays under them as they move.
({double scale, Offset offset}) zoomAround({
  required Offset startFocal,
  required Offset currentFocal,
  required double startScale,
  required Offset startOffset,
  required double gestureScale,
  required double fitScale,
}) {
  final scale = clampScale(startScale * gestureScale, fitScale);
  final anchor = (startFocal - startOffset) / startScale;
  return (scale: scale, offset: currentFocal - anchor * scale);
}

/// View (screen) point → image pixel point.
Offset viewToImage(Offset p, {required double scale, required Offset offset}) =>
    (p - offset) / scale;

/// Image pixel point → view (screen) point.
Offset imageToView(Offset p, {required double scale, required Offset offset}) =>
    p * scale + offset;

/// Converts a rect from image space to view space.
Rect imageRectToView(
  Rect rect, {
  required double scale,
  required Offset offset,
}) => Rect.fromPoints(
  imageToView(rect.topLeft, scale: scale, offset: offset),
  imageToView(rect.bottomRight, scale: scale, offset: offset),
);

/// Clamps [rect] inside [image] and, when [minSide] is given, grows it to at
/// least that many pixels on both axes while staying in bounds.
///
/// The default grows nothing: cropping must cut exactly what the user drew.
Rect normalizeSelection(Rect rect, Size image, {double minSide = 0}) {
  double clamp(double v, double limit) => v.clamp(0.0, limit);

  var left = clamp(rect.left, image.width);
  var top = clamp(rect.top, image.height);
  var right = clamp(rect.right, image.width);
  var bottom = clamp(rect.bottom, image.height);

  if (right - left < minSide) {
    right = math.min(image.width, left + minSide);
    // A selection hugging the right edge grows leftward instead of staying
    // too narrow.
    left = math.max(0, right - minSide);
  }
  if (bottom - top < minSide) {
    bottom = math.min(image.height, top + minSide);
    top = math.max(0, bottom - minSide);
  }

  return Rect.fromLTRB(left, top, right, bottom);
}

/// Whether [point] (view space) is close enough to grab a corner of
/// [viewRect]. Returns the nearest corner within [radius].
RegionCorner? hitCorner(Rect viewRect, Offset point, {double radius = 32}) {
  const corners = [
    RegionCorner.topLeft,
    RegionCorner.topRight,
    RegionCorner.bottomRight,
    RegionCorner.bottomLeft,
  ];
  RegionCorner? best;
  var bestDistance = radius;
  for (final corner in corners) {
    final distance = (cornerPoint(viewRect, corner) - point).distance;
    if (distance <= bestDistance) {
      best = corner;
      bestDistance = distance;
    }
  }
  return best;
}

/// Screen position of [corner] of [viewRect].
Offset cornerPoint(Rect viewRect, RegionCorner corner) => switch (corner) {
  RegionCorner.topLeft => viewRect.topLeft,
  RegionCorner.topRight => viewRect.topRight,
  RegionCorner.bottomRight => viewRect.bottomRight,
  RegionCorner.bottomLeft => viewRect.bottomLeft,
};

/// Moves one corner of [rect] by [delta] (image space), clamped to [image].
///
/// Dragging past the opposite edge stops at [minSide] instead of inverting, so
/// a fast finger never produces a negative-width rect.
Rect resizeFromCorner(
  Rect rect,
  RegionCorner corner,
  Offset delta,
  Size image, {
  double minSide = kRegionMinSidePx,
}) {
  var left = rect.left;
  var top = rect.top;
  var right = rect.right;
  var bottom = rect.bottom;

  switch (corner) {
    case RegionCorner.topLeft:
      left = (left + delta.dx).clamp(0.0, right - minSide);
      top = (top + delta.dy).clamp(0.0, bottom - minSide);
    case RegionCorner.topRight:
      right = (right + delta.dx).clamp(left + minSide, image.width);
      top = (top + delta.dy).clamp(0.0, bottom - minSide);
    case RegionCorner.bottomRight:
      right = (right + delta.dx).clamp(left + minSide, image.width);
      bottom = (bottom + delta.dy).clamp(top + minSide, image.height);
    case RegionCorner.bottomLeft:
      left = (left + delta.dx).clamp(0.0, right - minSide);
      bottom = (bottom + delta.dy).clamp(top + minSide, image.height);
  }

  return Rect.fromLTRB(left, top, right, bottom);
}

/// Translates [rect] by [delta] (image space) while keeping it fully inside
/// [image].
Rect moveInside(Rect rect, Offset delta, Size image) {
  final dx = delta.dx.clamp(-rect.left, image.width - rect.right);
  final dy = delta.dy.clamp(-rect.top, image.height - rect.bottom);
  return rect.shift(Offset(dx, dy));
}

/// Crops [rect] (image pixels) out of [image] and encodes it as PNG.
///
/// PNG, not JPEG: the crop is what gets sent to the provider, and
/// [ImagePayloadPreparer] re-encodes for size anyway — a lossless round trip
/// keeps the text crisp.
Future<Uint8List> cropToPng(ui.Image image, Rect rect) async {
  final imageSize = Size(image.width.toDouble(), image.height.toDouble());
  final selection = normalizeSelection(rect, imageSize);
  final width = selection.width.round().clamp(1, image.width);
  final height = selection.height.round().clamp(1, image.height);

  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    image,
    selection,
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.high,
  );
  final picture = recorder.endRecording();
  final cropped = await picture.toImage(width, height);
  picture.dispose();

  try {
    final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) {
      throw StateError('Failed to encode the selected region as PNG');
    }
    return data.buffer.asUint8List();
  } finally {
    cropped.dispose();
  }
}
