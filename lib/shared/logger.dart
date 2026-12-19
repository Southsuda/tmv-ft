/// Tiny logging helper. Everything the P0 acceptance test relies on is logged
/// through here, so `flutter run` / logcat shows the whole play path:
/// URL built → page loaded → script injected → bridge message → DB write.
///
/// Some phones return **no logcat at all** (Realme RMX3888: `adb logcat -d` is
/// empty for every process), which makes a debug build on them blind. A build
/// with `--dart-define=LOG_TO_FILE=true` mirrors every line to
/// `app_flutter/tmovies.log`, readable with
/// `adb shell run-as com.tmovies.flutter cat app_flutter/tmovies.log`.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

const _tag = '[TMovies]';

File? _logFile;

/// Mirror [log] into [path] (append). Call once from `main()`.
void enableFileLogging(String path) {
  try {
    _logFile = File(path);
    _logFile!.writeAsStringSync(
      '${DateTime.now().toIso8601String()} --- app start ---\n',
      mode: FileMode.append,
    );
  } catch (_) {
    _logFile = null;
  }
}

void log(String message) {
  debugPrint('$_tag $message');
  final file = _logFile;
  if (file == null) return;
  try {
    file.writeAsStringSync(
      '${DateTime.now().toIso8601String()} $message\n',
      mode: FileMode.append,
    );
  } catch (_) {
    // Never let logging break playback.
  }
}
