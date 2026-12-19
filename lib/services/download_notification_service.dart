/// Bridge to the Android `DownloadForegroundService`.
///
/// The service owns the wake/wifi locks and the progress notification; the
/// actual byte transfer stays in Dart. Shared by the torrent and direct
/// (VidVault) download managers so both look identical to the user.
library;

import 'dart:io';

import 'package:flutter/services.dart';

class DownloadNotificationService {
  static const _channel = MethodChannel('tmovies/download_service');

  static Future<void> start({required String title}) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('requestNotificationPermission');
      await _channel.invokeMethod('startService', {'title': title});
    } catch (_) {}
  }

  static Future<void> update({
    required String title,
    required int progress,
    required String speed,
    required String downloaded,
    required String total,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('updateProgress', {
        'title': title,
        'progress': progress,
        'speed': speed,
        'downloaded': downloaded,
        'total': total,
      });
    } catch (_) {}
  }

  static Future<void> stop({bool completed = false, String? title}) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('stopService', {
        'completed': completed,
        if (title != null) 'title': title,
      });
    } catch (_) {}
  }
}
