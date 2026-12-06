import 'package:file_picker/file_picker.dart';

import '../models/picked_file.dart';

/// Service responsible for invoking the platform file picker and returning
/// a [PickedFile] with the selected file's metadata and bytes.
class FilePickerService {
  /// File extensions that the picker accepts.
  static const List<String> supportedExtensions = [
    'html',
    'htm',
    'md',
    'markdown',
    'txt',
  ];

  /// Opens the platform file picker filtered to [supportedExtensions].
  ///
  /// Returns a [PickedFile] containing the file's name, extension, and bytes
  /// when the user selects a file, or `null` if the user cancels the picker.
  Future<PickedFile?> pickFile() async {
    // file_picker 13 returns the picked file directly instead of a result
    // wrapper, and reads the bytes lazily: the service asks for them, so a
    // cancelled pick never pays for a copy it will not use.
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: supportedExtensions,
    );
    if (file == null) return null;

    return PickedFile(
      name: file.name,
      extension: file.extension ?? '',
      bytes: await file.readAsBytes(),
    );
  }
}
