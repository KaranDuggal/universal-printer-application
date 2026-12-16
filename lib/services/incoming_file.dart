import 'dart:io';

import 'package:flutter/services.dart';

/// Files handed to the app through Android's "Open with" and "Share" sheets.
///
/// The native side copies the received `content://` URI into the app cache
/// and sends us the resulting path over the same channel the PDF renderer
/// uses.
class IncomingFile {
  static const MethodChannel _channel =
      MethodChannel('com.duggal.myprinter/pdf');

  /// The file that launched the app, if any. Consumed once.
  static Future<File?> initial() async {
    if (!Platform.isAndroid) return null;
    final path = await _channel.invokeMethod<String>('getInitialFile');
    return _fileFromPath(path);
  }

  /// Called whenever the app is already running and receives a new file.
  static void listen(void Function(File file) onFile) {
    if (!Platform.isAndroid) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'incomingFile') {
        final file = _fileFromPath(call.arguments as String?);
        if (file != null) onFile(file);
      }
      return null;
    });
  }

  static File? _fileFromPath(String? path) {
    if (path == null || path.isEmpty) return null;
    return File(path);
  }
}
