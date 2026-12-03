import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'region_crop.dart';

/// Full-screen layer that turns a captured screenshot into a cropped region.
///
/// Owns the whole gesture surface: one finger draws the lasso (or drags a
/// corner / the box once it exists), two fingers zoom the screenshot so small
/// text can be picked precisely. On confirm it crops the selection out of the
/// decoded capture and hands back PNG bytes — nothing else leaves this widget.
class RegionPicker extends StatefulWidget {
  const RegionPicker({
    super.key,
    required this.imageBytes,
    required this.onCancel,
    required this.onConfirm,
  });

  /// The captured screen, as returned by the overlay capture channel.
  final Uint8List imageBytes;

  final VoidCallback onCancel;

  /// Receives the cropped selection as PNG bytes.
  final ValueChanged<Uint8List> onConfirm;

  @override
  State<RegionPicker> createState() => _RegionPickerState();
}

enum _Mode { idle, draw, zoom, corner, move }

class _RegionPickerState extends State<RegionPicker> {
  ui.Image? _image;
  Object? _decodeError;

  /// Zoom/pan applied to the screenshot, in view space.
  double _scale = 1;
  Offset _offset = Offset.zero;
  Size? _viewSize;
  bool _fitted = false;

  /// Selection in **image** pixels; `null` until the lasso closes.
  Rect? _rect;

  /// Current lasso stroke, in image pixels.
  List<Offset> _stroke = const [];

  _Mode _mode = _Mode.idle;
  RegionCorner? _corner;
  Rect? _gestureRect;
  Offset _gestureFocal = Offset.zero;
  double _gestureScale = 1;
  Offset _gestureOffset = Offset.zero;

  bool _busy = false;
  String? _hint;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }

  Future<void> _decode() async {
    try {
      final codec = await ui.instantiateImageCodec(widget.imageBytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() => _image = frame.image);
    } catch (e) {
      if (mounted) {
        setState(() => _decodeError = e);
      }
    }
  }

  Size get _imageSize =>
      Size(_image!.width.toDouble(), _image!.height.toDouble());

  double get _fitScale => fitContain(_imageSize, _viewSize!).scale;

  Offset _toImage(Offset viewPoint) =>
      viewToImage(viewPoint, scale: _scale, offset: _offset);

  Rect? get _viewRect {
    final rect = _rect;
    if (rect == null) return null;
    return imageRectToView(rect, scale: _scale, offset: _offset);
  }

  void _onScaleStart(ScaleStartDetails details) {
    _gestureFocal = details.localFocalPoint;
    _gestureScale = _scale;
    _gestureOffset = _offset;
    _gestureRect = _rect;
    _corner = null;

    if (details.pointerCount >= 2) {
      _mode = _Mode.zoom;
      return;
    }

    final viewRect = _viewRect;
    if (viewRect != null) {
      final corner = hitCorner(viewRect, details.localFocalPoint);
      if (corner != null) {
        _corner = corner;
        _mode = _Mode.corner;
        return;
      }
      if (viewRect.contains(details.localFocalPoint)) {
        _mode = _Mode.move;
        return;
      }
    }

    _mode = _Mode.draw;
    setState(() {
      _hint = null;
      _stroke = [_toImage(details.localFocalPoint)];
    });
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    final image = _image;
    if (image == null) return;

    switch (_mode) {
      case _Mode.zoom:
        final nextScale = clampScale(_gestureScale * details.scale, _fitScale);
        // Keep the image point that was under the fingers anchored to them.
        final anchor = (_gestureFocal - _gestureOffset) / _gestureScale;
        setState(() {
          _scale = nextScale;
          _offset = details.localFocalPoint - anchor * nextScale;
        });

      case _Mode.draw:
        final point = _toImage(details.localFocalPoint);
        final last = _stroke.isEmpty ? null : _stroke.last;
        if (last != null && (point - last).distance < 1.5 / _scale) return;
        setState(() => _stroke = [..._stroke, point]);

      case _Mode.corner:
        final corner = _corner;
        final base = _gestureRect;
        if (corner == null || base == null) return;
        final delta = _toImage(details.localFocalPoint) - _toImage(_gestureFocal);
        setState(() {
          _rect = resizeFromCorner(base, corner, delta, _imageSize);
        });

      case _Mode.move:
        final base = _gestureRect;
        if (base == null) return;
        final delta = _toImage(details.localFocalPoint) - _toImage(_gestureFocal);
        setState(() => _rect = moveInside(base, delta, _imageSize));

      case _Mode.idle:
        break;
    }
  }

  void _onScaleEnd(ScaleEndDetails details) {
    if (_mode == _Mode.draw) {
      final bounds = _strokeBounds();
      if (bounds == null) {
        setState(() {
          _stroke = const [];
          _hint = 'Draw around the area you want to translate';
        });
      } else {
        setState(() {
          _rect = normalizeSelection(bounds, _imageSize);
          _stroke = const [];
          _hint = null;
        });
      }
    }
    _mode = _Mode.idle;
    _corner = null;
    _gestureRect = null;
  }

  Rect? _strokeBounds() {
    if (_stroke.length < 3) return null;
    var left = double.infinity;
    var top = double.infinity;
    var right = -double.infinity;
    var bottom = -double.infinity;
    for (final point in _stroke) {
      left = math.min(left, point.dx);
      top = math.min(top, point.dy);
      right = math.max(right, point.dx);
      bottom = math.max(bottom, point.dy);
    }
    final bounds = Rect.fromLTRB(left, top, right, bottom);
    if (bounds.width < kRegionMinSidePx || bounds.height < kRegionMinSidePx) {
      return null;
    }
    return bounds;
  }

  Future<void> _confirm() async {
    final image = _image;
    final rect = _rect;
    if (image == null || rect == null || _busy) return;
    setState(() => _busy = true);
    try {
      final png = await cropToPng(image, rect);
      if (mounted) widget.onConfirm(png);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _hint = 'Could not crop the selection: $e';
        });
      }
    }
  }

  void _resetZoom() {
    final view = _viewSize;
    if (view == null) return;
    final fit = fitContain(_imageSize, view);
    setState(() {
      _scale = fit.scale;
      _offset = fit.offset;
    });
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    if (_decodeError != null) {
      return _scaffold(
        const Center(
          child: Text(
            'Could not read the screenshot',
            style: TextStyle(color: Colors.white),
          ),
        ),
      );
    }
    if (image == null) {
      return _scaffold(
        const Center(child: CircularProgressIndicator(color: Colors.white)),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final view = Size(constraints.maxWidth, constraints.maxHeight);
        // ponytail: fit is computed inline instead of in didChangeDependencies
        // — the layer is laid out once per capture (a resize just re-fits).
        if (!_fitted || _viewSize != view) {
          final fit = fitContain(_imageSize, view);
          _viewSize = view;
          _fitted = true;
          _scale = fit.scale;
          _offset = fit.offset;
        }

        return _scaffold(
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: _onScaleStart,
            onScaleUpdate: _onScaleUpdate,
            onScaleEnd: _onScaleEnd,
            child: CustomPaint(
              painter: _RegionPainter(
                image: image,
                scale: _scale,
                offset: _offset,
                rect: _rect,
                stroke: _stroke,
              ),
              child: const SizedBox.expand(),
            ),
          ),
        );
      },
    );
  }

  Widget _scaffold(Widget child) {
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        children: [
          Positioned.fill(child: child),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: _topBar(),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _bottomBar(),
          ),
        ],
      ),
    );
  }

  Widget _topBar() {
    final hint = _hint ?? 'Draw around the area · pinch to zoom';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      color: Colors.black.withValues(alpha: 0.55),
      child: Row(
        children: [
          const Icon(Icons.crop_free, color: Colors.white, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              hint,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
          IconButton(
            onPressed: _resetZoom,
            icon: const Icon(Icons.fit_screen, color: Colors.white, size: 20),
            tooltip: 'Fit to screen',
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    final hasSelection = _rect != null;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      color: Colors.black.withValues(alpha: 0.55),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy ? null : widget.onCancel,
                icon: const Icon(Icons.close, size: 16),
                label: const Text('Cancel', style: TextStyle(fontSize: 12)),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(
                    color: Colors.white.withValues(alpha: 0.4),
                  ),
                  padding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: FilledButton.icon(
                onPressed: hasSelection && !_busy ? _confirm : null,
                icon: _busy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.translate, size: 16),
                label: Text(
                  hasSelection ? 'Translate selection' : 'Select an area first',
                  style: const TextStyle(fontSize: 12),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RegionPainter extends CustomPainter {
  _RegionPainter({
    required this.image,
    required this.scale,
    required this.offset,
    required this.rect,
    required this.stroke,
  });

  final ui.Image image;
  final double scale;
  final Offset offset;
  final Rect? rect;
  final List<Offset> stroke;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..filterQuality = FilterQuality.medium;

    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.scale(scale);
    canvas.drawImage(image, Offset.zero, paint);
    canvas.restore();

    // Dim everything, then punch the selection back to full brightness by
    // re-drawing the same pixels through a rounded clip.
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = Colors.black.withValues(alpha: 0.55),
    );

    final selection = rect;
    if (selection != null) {
      final viewRect = imageRectToView(
        selection,
        scale: scale,
        offset: offset,
      );
      canvas.save();
      canvas.clipRRect(
        RRect.fromRectAndRadius(viewRect, const Radius.circular(12)),
      );
      canvas.save();
      canvas.translate(offset.dx, offset.dy);
      canvas.scale(scale);
      canvas.drawImage(image, Offset.zero, paint);
      canvas.restore();
      canvas.restore();

      canvas.drawRRect(
        RRect.fromRectAndRadius(viewRect, const Radius.circular(12)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = Colors.white,
      );

      for (final corner in RegionCorner.values) {
        final point = cornerPoint(viewRect, corner);
        canvas.drawCircle(
          point,
          11,
          Paint()..color = Colors.black.withValues(alpha: 0.5),
        );
        canvas.drawCircle(point, 9, Paint()..color = Colors.white);
      }
    }

    if (stroke.length > 1) {
      final path = Path();
      for (var i = 0; i < stroke.length; i++) {
        final viewPoint = imageToView(stroke[i], scale: scale, offset: offset);
        if (i == 0) {
          path.moveTo(viewPoint.dx, viewPoint.dy);
        } else {
          path.lineTo(viewPoint.dx, viewPoint.dy);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round
          ..color = Colors.white,
      );
    }
  }

  @override
  bool shouldRepaint(_RegionPainter old) =>
      old.image != image ||
      old.scale != scale ||
      old.offset != offset ||
      old.rect != rect ||
      old.stroke != stroke;
}
