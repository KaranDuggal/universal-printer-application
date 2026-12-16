import 'dart:io';

/// Picks the file a desktop environment asked us to open.
///
/// File managers pass a plain path (`%f` in the .desktop file); some pass a
/// `file://` URI instead. Switches and anything that is not an existing file
/// are ignored, so the app still starts normally from the launcher.
File? launchFileFromArguments(List<String> arguments) {
  for (final argument in arguments) {
    if (argument.isEmpty || argument.startsWith('-')) continue;

    var path = argument;
    if (argument.startsWith('file://')) {
      try {
        path = Uri.parse(argument).toFilePath();
      } catch (_) {
        continue;
      }
    }

    try {
      final file = File(path);
      if (file.existsSync() && !FileSystemEntity.isDirectorySync(path)) {
        return file;
      }
    } catch (_) {
      // Not a usable path; keep looking.
    }
  }
  return null;
}
