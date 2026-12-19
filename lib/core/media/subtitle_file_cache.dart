import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import '../../shared/logger.dart';

/// Inflates a subtitle payload when a catalogue shipped it compressed:
/// gzip (OpenSubtitles) or zip (SubDL/YIFY ship `.zip` archives, sometimes
/// behind extension-less URLs — hence magic-byte checks, not suffixes).
/// For zips the first `.srt`/`.vtt` entry wins, else the first file entry.
Uint8List inflateSubtitleBytes(Uint8List bytes) {
  if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
    return Uint8List.fromList(gzip.decode(bytes));
  }
  if (bytes.length >= 4 &&
      bytes[0] == 0x50 &&
      bytes[1] == 0x4b &&
      bytes[2] == 0x03 &&
      bytes[3] == 0x04) {
    final archive = ZipDecoder().decodeBytes(bytes);
    ArchiveFile? firstFile;
    for (final entry in archive.files) {
      if (entry.isFile) firstFile ??= entry;
      final name = entry.name.toLowerCase();
      if (entry.isFile && (name.endsWith('.srt') || name.endsWith('.vtt'))) {
        return Uint8List.fromList(entry.content as List<int>);
      }
    }
    if (firstFile != null) {
      return Uint8List.fromList(firstFile.content as List<int>);
    }
  }
  return bytes;
}

/// Downloads an HTTP subtitle to a local file and returns its path.
///
/// Two failures made this necessary:
/// * compressed payloads (`.gz` from OpenSubtitles, `.zip` from SubDL) —
///   libmpv cannot open those URLs at all, so every compressed entry failed;
/// * plain URLs on flaky phone networks — mpv's own HTTP stack errors on
///   `sub-add` for hosts Dio reaches fine (observed with the embed proxy:
///   the same URL answers 200 in Dart/http clients, mpv rejects it).
/// Downloading in Dart and side-loading a file sidesteps both.
///
/// Cached by URL hash under the app's temp dir; a downloaded subtitle is small
/// and immutable, so no invalidation is needed.
Future<String> localSubtitlePath(String url) async {
  if (!url.startsWith('http://') && !url.startsWith('https://')) return url;

  final dir = Directory('${(await getTemporaryDirectory()).path}/subs');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final name = url.hashCode.toRadixString(16);
  final out = File('${dir.path}/$name.srt');
  if (out.existsSync() && out.lengthSync() > 0) return out.path;

  try {
    final res =
        await Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 10),
            receiveTimeout: const Duration(seconds: 20),
          ),
        ).get<List<int>>(
          url,
          options: Options(
            responseType: ResponseType.bytes,
            followRedirects: true,
            validateStatus: (s) => s != null && s < 400,
            headers: const {
              'User-Agent':
                  'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
                  '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
            },
          ),
        );
    var bytes = res.data;
    if (bytes == null || bytes.isEmpty) return url;
    bytes = inflateSubtitleBytes(Uint8List.fromList(bytes));
    // Strip a UTF-8 BOM: mpv tolerates it, but some SRTs start with one and
    // then the first timestamp is the only line that could fail to parse.
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      bytes = bytes.sublist(3);
    }
    await out.writeAsBytes(bytes, flush: true);
    log('subtitle cache: ${bytes.length}B → ${out.path}');
    return out.path;
  } catch (e) {
    log('subtitle cache: download failed: $e');
    return url;
  }
}

/// Downloads or reads a subtitle file (supporting plain SRT/VTT and gzipped
/// `.gz` archives) and decodes it to text without touching any native player.
Future<String?> loadSubtitleText(String urlOrPath) async {
  try {
    List<int>? bytes;
    final isHttp =
        urlOrPath.startsWith('http://') || urlOrPath.startsWith('https://');
    if (isHttp) {
      final res =
          await Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 15),
            ),
          ).get<List<int>>(
            urlOrPath,
            options: Options(
              responseType: ResponseType.bytes,
              followRedirects: true,
              validateStatus: (s) => s != null && s < 400,
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
                    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
              },
            ),
          );
      bytes = res.data;
    } else {
      var localPath = urlOrPath;
      if (localPath.startsWith('file://')) {
        localPath = Uri.parse(localPath).toFilePath();
      }
      final file = File(localPath);
      if (!await file.exists()) return null;
      bytes = await file.readAsBytes();
    }

    if (bytes == null || bytes.isEmpty) return null;

    // Gzip/zip payloads (magic-checked inside) inflate to text; plain
    // SRT/VTT passes through untouched.
    bytes = inflateSubtitleBytes(Uint8List.fromList(bytes));

    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      bytes = bytes.sublist(3);
    }

    try {
      return utf8.decode(bytes, allowMalformed: false);
    } on FormatException {
      return latin1.decode(bytes);
    }
  } catch (e) {
    log('subtitle text load failed ($urlOrPath): $e');
    return null;
  }
}
