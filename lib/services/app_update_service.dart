import 'dart:io';
import 'package:dio/dio.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../shared/logger.dart';
import '../shared/tv_widgets.dart';

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.downloadUrl,
    required this.hasUpdate,
  });

  final String currentVersion;
  final String latestVersion;
  final String downloadUrl;
  final bool hasUpdate;
}

class AppUpdateService {
  AppUpdateService({FirebaseDatabase? db, Dio? dio})
      : _db = db,
        _dio = dio ?? Dio();

  final FirebaseDatabase? _db;
  final Dio _dio;

  /// The version the package manager reports (pubspec `version:`), filled in by
  /// [loadInstalledVersion] at startup. The constant is the fallback for tests
  /// and for the first frames before the channel answers.
  static String currentVersion = '1.2.1';
  static const MethodChannel _nativeChannel =
      MethodChannel('com.tmovies.flutter/native');

  FirebaseDatabase? get _database {
    if (_db != null) return _db;
    try {
      return FirebaseDatabase.instance;
    } catch (_) {
      return null;
    }
  }

  /// Reads the installed versionName. Settings and the update prompt must
  /// report the same number the store shows, and a hard-coded constant drifted
  /// every release.
  static Future<void> loadInstalledVersion() async {
    try {
      final v = await _nativeChannel.invokeMethod<String>('appVersion');
      if (v != null && v.trim().isNotEmpty) currentVersion = v.trim();
    } catch (e) {
      log('update: could not read the installed version ($e)');
    }
  }

  /// Compares two semantic version strings (e.g. "1.0" vs "1.1").
  static bool isNewer(String remote, String current) {
    final rParts = remote.trim().split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final cParts = current.trim().split('.').map((e) => int.tryParse(e) ?? 0).toList();
    final maxLen = rParts.length > cParts.length ? rParts.length : cParts.length;

    for (var i = 0; i < maxLen; i++) {
      final r = i < rParts.length ? rParts[i] : 0;
      final c = i < cParts.length ? cParts[i] : 0;
      if (r > c) return true;
      if (r < c) return false;
    }
    return false;
  }

  /// Checks Firebase RTDB for `latest_ng` and `dl_link` (Android) / `ipa_link` (iOS).
  Future<AppUpdateInfo?> checkUpdate() async {
    try {
      String? remoteVersion;
      String? downloadUrl;
      final linkKey = Platform.isIOS ? 'ipa_link' : 'dl_link';

      final db = _database;
      if (db != null) {
        final verSnap = await db.ref('latest_ng').get();
        final dlSnap = await db.ref(linkKey).get();
        if (verSnap.exists) remoteVersion = verSnap.value?.toString();
        if (dlSnap.exists) downloadUrl = dlSnap.value?.toString();
      }

      // Fallback to direct REST if Firebase SDK is not initialized
      if (remoteVersion == null || downloadUrl == null) {
        final res = await _dio.get<Map<String, dynamic>>(
          'https://tutv-15fa9-default-rtdb.asia-southeast1.firebasedatabase.app/.json?shallow=true',
        );
        if (res.statusCode == 200) {
          final verRes = await _dio.get<String>(
            'https://tutv-15fa9-default-rtdb.asia-southeast1.firebasedatabase.app/latest_ng.json',
          );
          final dlRes = await _dio.get<String>(
            'https://tutv-15fa9-default-rtdb.asia-southeast1.firebasedatabase.app/$linkKey.json',
          );
          remoteVersion = verRes.data?.replaceAll('"', '').trim();
          downloadUrl = dlRes.data?.replaceAll('"', '').trim();
        }
      }

      if (remoteVersion == null || downloadUrl == null || downloadUrl.isEmpty) {
        return null;
      }

      // Ignore placeholder or non-HTTP values (e.g. "placeholder" / "null").
      if (!downloadUrl.startsWith('http://') &&
          !downloadUrl.startsWith('https://')) {
        log('update: ignoring non-URL $linkKey value: $downloadUrl');
        return null;
      }

      // Ensure Dropbox link downloads directly (?dl=1)
      if (downloadUrl.contains('dropbox.com') && !downloadUrl.contains('dl=1')) {
        downloadUrl = downloadUrl.replaceAll(RegExp(r'[?&]dl=[01]'), '');
        downloadUrl += downloadUrl.contains('?') ? '&dl=1' : '?dl=1';
      }

      final hasUpdate = isNewer(remoteVersion, currentVersion);
      log('update check: current=$currentVersion, remote=$remoteVersion, hasUpdate=$hasUpdate');

      return AppUpdateInfo(
        currentVersion: currentVersion,
        latestVersion: remoteVersion,
        downloadUrl: downloadUrl,
        hasUpdate: hasUpdate,
      );
    } catch (e) {
      log('update check failed: $e');
      return null;
    }
  }

  /// Downloads the APK (Android: launches installer) or IPA (iOS: saves to
  /// Documents/, exposed in the Files app under On My iPhone → TMovies).
  /// Returns the saved file path on iOS, or `null` on Android.
  Future<String?> downloadAndInstall({
    required String downloadUrl,
    required void Function(int received, int total) onProgress,
    String? version,
  }) async {
    if (Platform.isIOS) {
      final dir = await getApplicationDocumentsDirectory();
      final safeVer = (version ?? '').replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '');
      final fileName =
          safeVer.isEmpty ? 'TMovies-update.ipa' : 'TMovies-$safeVer.ipa';
      final ipaPath = '${dir.path}/$fileName';
      final file = File(ipaPath);
      if (await file.exists()) {
        await file.delete();
      }

      log('update: downloading IPA to $ipaPath');
      await _dio.download(
        downloadUrl,
        ipaPath,
        onReceiveProgress: onProgress,
      );

      log('update: IPA saved to $ipaPath');
      return ipaPath;
    }

    final tempDir = await getTemporaryDirectory();
    final apkPath = '${tempDir.path}/update.apk';
    final file = File(apkPath);
    if (await file.exists()) {
      await file.delete();
    }

    log('update: downloading APK to $apkPath');
    await _dio.download(
      downloadUrl,
      apkPath,
      onReceiveProgress: onProgress,
    );

    log('update: download complete, calling package installer');
    await _nativeChannel.invokeMethod('installApk', {'path': apkPath});
    return null;
  }

  /// Shows the update dialog (D-pad friendly for TV, touch friendly for phones).
  static Future<void> showUpdateDialog(
    BuildContext context,
    AppUpdateInfo info,
  ) async {
    final service = AppUpdateService();

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => _UpdateDialog(info: info, service: service),
    );
  }
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({required this.info, required this.service});

  final AppUpdateInfo info;
  final AppUpdateService service;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  bool _downloading = false;
  double _progress = 0;
  String? _error;
  String? _savedFileName;

  Future<void> _startDownload() async {
    setState(() {
      _downloading = true;
      _error = null;
      _savedFileName = null;
    });

    try {
      final savedPath = await widget.service.downloadAndInstall(
        downloadUrl: widget.info.downloadUrl,
        version: widget.info.latestVersion,
        onProgress: (received, total) {
          if (total > 0 && mounted) {
            setState(() => _progress = received / total);
          }
        },
      );
      if (mounted && Platform.isIOS && savedPath != null) {
        setState(() {
          _downloading = false;
          _savedFileName = savedPath.split('/').last;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _downloading = false;
          _error = 'Download failed: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xFF1F1F1F),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Container(
        width: 440,
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.system_update_rounded,
                    color: Color(0xFFE50914), size: 28),
                const SizedBox(width: 12),
                Text(
                  'Update Available',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              'A new version (${widget.info.latestVersion}) is available. Current version is ${widget.info.currentVersion}.',
              style: const TextStyle(color: Colors.white70, fontSize: 14),
            ),
            if (_savedFileName != null) ...[
              const SizedBox(height: 12),
              Text(
                'Downloaded $_savedFileName to Files → On My iPhone → TMovies. Open it from the Files app to install.',
                style: const TextStyle(color: Color(0xFF7FD39A), fontSize: 13),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: const TextStyle(color: Colors.redAccent, fontSize: 13),
              ),
            ],
            const SizedBox(height: 20),
            if (_downloading) ...[
              LinearProgressIndicator(
                value: _progress > 0 ? _progress : null,
                backgroundColor: Colors.white24,
                valueColor:
                    const AlwaysStoppedAnimation<Color>(Color(0xFFE50914)),
              ),
              const SizedBox(height: 10),
              Text(
                _progress > 0
                    ? '${(_progress * 100).toInt()}% downloaded'
                    : 'Connecting…',
                style: const TextStyle(color: Colors.white70, fontSize: 12),
              ),
            ] else if (_savedFileName != null) ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TvButton(
                    label: 'Done',
                    primary: true,
                    autofocus: true,
                    onSelect: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ] else ...[
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TvButton(
                    label: 'Later',
                    onSelect: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 12),
                  TvButton(
                    label: Platform.isIOS ? 'Download IPA' : 'Update Now',
                    primary: true,
                    autofocus: true,
                    onSelect: _startDownload,
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
