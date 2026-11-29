import 'dart:convert';
import 'dart:io';

import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

/// A 1×1 PNG: small enough to inline, and real enough for the app's decoder
/// (an undecodable blob would take the "pass it through untouched" path in
/// `ImagePayloadPreparer` instead of the resize/encode one).
const String kTinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8'
    'z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

/// Stands in for the camera app: a `camera` capture returns a freshly written
/// PNG instead of opening real hardware.
///
/// Real captures land in the app's cache directory rather than the gallery, so
/// nothing here needs to imitate a MediaStore insert — the behaviour under
/// test is what the app does with the file, not where the plugin put it.
class FakeCameraPicker extends ImagePickerPlatform {
  /// Creates the fake; [directory] overrides where captures are written.
  FakeCameraPicker({this.directory});

  /// Destination for the written files. Defaults to a fresh temp directory.
  final Directory? directory;

  /// Every source the app asked for, in order.
  final List<ImageSource> requested = [];

  /// The last file handed back to the app.
  XFile? lastFile;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    requested.add(source);
    final dir = directory ?? Directory.systemTemp.createTempSync('jusoor_cam');
    final file = File('${dir.path}/capture_${requested.length}.png')
      ..writeAsBytesSync(base64Decode(kTinyPngBase64));
    return lastFile = XFile(
      file.path,
      name: 'capture_${requested.length}.png',
      mimeType: 'image/png',
    );
  }
}
