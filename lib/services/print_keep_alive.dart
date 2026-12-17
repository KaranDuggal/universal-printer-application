import 'dart:io';

import 'package:flutter/services.dart';

/// Keeps the Android device awake and the app process alive while printing.
///
/// Backed by a foreground service with an ongoing notification plus CPU and
/// Wi-Fi wake locks, so turning the screen off, minimizing the app or
/// switching to another app does not interrupt rendering or uploading.
/// No-op on desktop platforms.
class PrintKeepAlive {
  static const MethodChannel _channel =
      MethodChannel('com.duggal.myprinter/pdf');

  static Future<void> start({
    required String title,
    required String text,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('startKeepAlive', {
        'title': title,
        'text': text,
      });
    } catch (_) {
      // Best effort: printing still works, just without the background
      // protection if the platform channel is unavailable.
    }
  }

  static Future<void> stop() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stopKeepAlive');
    } catch (_) {
      // Ignore: the service also stops when the app task is closed.
    }
  }
}
