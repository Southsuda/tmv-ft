import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../data/models/download_item.dart';
import '../data/torrent/torrserver.dart';
import '../shared/logger.dart';
import 'download_notification_service.dart';
import 'download_service.dart';
import 'subtitles/subtitle_service.dart';

class _DownloadTask {
  _DownloadTask({
    required this.id,
    required this.hash,
    required this.targetFile,
    required this.partFile,
  });

  final String id;
  final String hash;
  final File targetFile;
  final File partFile;

  HttpClient? client;
  StreamSubscription<List<int>>? subscription;
  IOSink? sink;
  Timer? statsTimer;
  bool isCancelled = false;

  void cancel() {
    isCancelled = true;
    statsTimer?.cancel();
    statsTimer = null;
    subscription?.cancel();
    subscription = null;
    try {
      sink?.flush();
      sink?.close();
    } catch (_) {}
    sink = null;
    client?.close(force: true);
    client = null;
  }
}

class TorrentDownloadManager {
  TorrentDownloadManager({
    required DownloadService downloadService,
    TorrentEngine? engine,
  }) : _downloadService = downloadService,
       _engine = engine ?? TorrentEngine.instance;

  final DownloadService _downloadService;
  final TorrentEngine _engine;
  final Map<String, _DownloadTask> _tasks = {};

  bool isDownloading(String id) => _tasks.containsKey(id);

  Future<Directory> _getDownloadDirectory() async {
    Directory? dir;
    if (Platform.isAndroid) {
      dir = await getExternalStorageDirectory();
    }
    dir ??= await getApplicationDocumentsDirectory();
    final downloadsDir = Directory('${dir.path}/downloads');
    if (!await downloadsDir.exists()) {
      await downloadsDir.create(recursive: true);
    }
    return downloadsDir;
  }

  /// Begins downloading a torrent release.
  Future<void> startDownload(
    DownloadedItem item, {
    String? imdbId,
    String? preferredSubtitleLang,
    bool includeSubtitles = true,
  }) async {
    if (_tasks.containsKey(item.id)) {
      log('torrent download manager: item ${item.id} already active');
      return;
    }

    final magnet = item.magnetUri;
    if (magnet == null || magnet.isEmpty) {
      await _downloadService.addDownload(
        item.copyWith(
          status: 'error',
          errorMessage: 'Missing magnet URI for download',
        ),
      );
      return;
    }

    // Set status to starting
    await _downloadService.addDownload(
      item.copyWith(
        status: 'starting',
        errorMessage: null,
        downloadSpeed: 0,
        peers: 0,
      ),
    );

    if (includeSubtitles && imdbId != null && imdbId.isNotEmpty) {
      unawaited(
        _autoFetchSubtitles(
          item: item,
          imdbId: imdbId,
          preferredLang: preferredSubtitleLang ?? 'English',
        ),
      );
    }

    try {
      await _engine.ensureStarted();

      final hash = await _engine.addMagnet(magnet, title: item.title);

      final files = await _engine.waitForFiles(
        hash,
        onProgress: (stats) {
          final current = _downloadService.currentDownloads.firstWhere(
            (e) => e.id == item.id,
            orElse: () => item,
          );
          _downloadService.addDownload(
            current.copyWith(peers: stats.activePeers, torrentHash: hash),
          );
        },
      );

      final file = pickTorrentFile(
        files,
        season: item.season,
        episode: item.episode,
      );

      final downloadsDir = await _getDownloadDirectory();
      final ext = file.name.contains('.')
          ? file.name.substring(file.name.lastIndexOf('.'))
          : '.mkv';
      final safeName = '${item.id}$ext';
      final targetFile = File('${downloadsDir.path}/$safeName');
      final partFile = File('${downloadsDir.path}/$safeName.part');

      // Check if already completely downloaded
      if (await targetFile.exists() &&
          await targetFile.length() == file.length) {
        log(
          'torrent download manager: file already downloaded: ${targetFile.path}',
        );
        await _engine.drop(hash);
        await _downloadService.addDownload(
          item.copyWith(
            status: 'completed',
            localFilePath: targetFile.path,
            totalBytes: file.length,
            downloadedBytes: file.length,
            downloadSpeed: 0,
            peers: 0,
            fileSizeLabel: formatBytesLocal(file.length),
          ),
        );
        return;
      }

      var downloadedBytes = 0;
      if (await partFile.exists()) {
        downloadedBytes = await partFile.length();
        if (downloadedBytes >= file.length) {
          if (await targetFile.exists()) await targetFile.delete();
          await partFile.rename(targetFile.path);
          await _engine.drop(hash);
          await _downloadService.addDownload(
            item.copyWith(
              status: 'completed',
              localFilePath: targetFile.path,
              totalBytes: file.length,
              downloadedBytes: file.length,
              downloadSpeed: 0,
              peers: 0,
              fileSizeLabel: formatBytesLocal(file.length),
            ),
          );
          return;
        }
      }

      final task = _DownloadTask(
        id: item.id,
        hash: hash,
        targetFile: targetFile,
        partFile: partFile,
      );
      _tasks[item.id] = task;

      final displayTitle = item.season != null && item.episode != null
          ? '${item.title} S${item.season}:E${item.episode}'
          : item.title;
      unawaited(
        DownloadNotificationService.start(title: 'Downloading $displayTitle'),
      );

      final streamUri = _engine.streamUrl(hash, file.id);
      final client = HttpClient();
      task.client = client;
      final request = await client.getUrl(streamUri);
      if (downloadedBytes > 0) {
        request.headers.add('Range', 'bytes=$downloadedBytes-');
      }
      final response = await request.close();

      if (task.isCancelled) return;

      final sink = partFile.openWrite(
        mode: downloadedBytes > 0 ? FileMode.append : FileMode.write,
      );
      task.sink = sink;

      await _downloadService.addDownload(
        item.copyWith(
          status: 'downloading',
          torrentHash: hash,
          totalBytes: file.length,
          downloadedBytes: downloadedBytes,
          localFilePath: targetFile.path,
          fileSizeLabel: formatBytesLocal(file.length),
        ),
      );

      var bytesSinceTick = 0;
      var lastTick = DateTime.now();

      task.statsTimer = Timer.periodic(const Duration(milliseconds: 1000), (
        timer,
      ) async {
        if (task.isCancelled) {
          timer.cancel();
          return;
        }
        final now = DateTime.now();
        final elapsedMs = now.difference(lastTick).inMilliseconds;
        final speed = elapsedMs > 0
            ? (bytesSinceTick / (elapsedMs / 1000.0))
            : 0.0;
        bytesSinceTick = 0;
        lastTick = now;

        var peers = 0;
        try {
          final stats = await _engine.info(hash);
          peers = stats.info.activePeers;
        } catch (_) {}

        final current = _downloadService.currentDownloads.firstWhere(
          (e) => e.id == item.id,
          orElse: () => item,
        );
        if (current.status == 'downloading') {
          _downloadService.addDownload(
            current.copyWith(
              downloadedBytes: downloadedBytes,
              totalBytes: file.length,
              downloadSpeed: speed,
              peers: peers,
            ),
          );

          final displayTitle = item.season != null && item.episode != null
              ? '${item.title} S${item.season}:E${item.episode}'
              : item.title;
          final pct = file.length > 0
              ? ((downloadedBytes / file.length) * 100).toInt()
              : 0;
          final speedStr = '${formatBytesLocal(speed.toInt())}/s';
          final dlStr = formatBytesLocal(downloadedBytes);
          final totalStr = formatBytesLocal(file.length);

          unawaited(
            DownloadNotificationService.update(
              title: displayTitle,
              progress: pct,
              speed: speedStr,
              downloaded: dlStr,
              total: totalStr,
            ),
          );
        }
      });

      task.subscription = response.listen(
        (chunk) {
          if (task.isCancelled) return;
          sink.add(chunk);
          downloadedBytes += chunk.length;
          bytesSinceTick += chunk.length;
        },
        onDone: () async {
          task.statsTimer?.cancel();
          try {
            await sink.flush();
            await sink.close();
          } catch (_) {}
          task.sink = null;
          task.client?.close();

          if (task.isCancelled) return;

          final completed =
              downloadedBytes >= file.length ||
              (await partFile.exists() &&
                  await partFile.length() >= file.length);

          if (completed) {
            if (await targetFile.exists()) {
              await targetFile.delete();
            }
            await partFile.rename(targetFile.path);
            await _engine.drop(hash);
            _tasks.remove(item.id);

            final current = _downloadService.currentDownloads.firstWhere(
              (e) => e.id == item.id,
              orElse: () => item,
            );
            await _downloadService.addDownload(
              current.copyWith(
                status: 'completed',
                localFilePath: targetFile.path,
                downloadedBytes: file.length,
                totalBytes: file.length,
                downloadSpeed: 0,
                peers: 0,
                fileSizeLabel: formatBytesLocal(file.length),
              ),
            );
            log('torrent download manager: completed download ${item.id}');

            if (_tasks.isEmpty) {
              final displayTitle = item.season != null && item.episode != null
                  ? '${item.title} S${item.season}:E${item.episode}'
                  : item.title;
              unawaited(
                DownloadNotificationService.stop(
                  completed: true,
                  title: displayTitle,
                ),
              );
            }
          } else {
            _tasks.remove(item.id);
            if (_tasks.isEmpty) {
              unawaited(DownloadNotificationService.stop());
            }
            final current = _downloadService.currentDownloads.firstWhere(
              (e) => e.id == item.id,
              orElse: () => item,
            );
            await _downloadService.addDownload(
              current.copyWith(
                status: 'paused',
                downloadedBytes: downloadedBytes,
                downloadSpeed: 0,
                peers: 0,
              ),
            );
          }
        },
        onError: (Object e) async {
          task.statsTimer?.cancel();
          try {
            await sink.flush();
            await sink.close();
          } catch (_) {}
          task.sink = null;
          task.client?.close();
          _tasks.remove(item.id);
          if (_tasks.isEmpty) {
            unawaited(DownloadNotificationService.stop());
          }

          log('torrent download manager error for ${item.id}: $e');
          final current = _downloadService.currentDownloads.firstWhere(
            (e) => e.id == item.id,
            orElse: () => item,
          );
          await _downloadService.addDownload(
            current.copyWith(
              status: 'error',
              errorMessage: e.toString(),
              downloadSpeed: 0,
              peers: 0,
            ),
          );
        },
        cancelOnError: true,
      );
    } catch (e) {
      log(
        'torrent download manager: failed to start download for ${item.id}: $e',
      );
      _tasks.remove(item.id);
      final current = _downloadService.currentDownloads.firstWhere(
        (e) => e.id == item.id,
        orElse: () => item,
      );
      await _downloadService.addDownload(
        current.copyWith(
          status: 'error',
          errorMessage: e.toString(),
          downloadSpeed: 0,
          peers: 0,
        ),
      );
    }
  }

  /// Pauses an active download.
  Future<void> pauseDownload(String id) async {
    final task = _tasks.remove(id);
    if (task != null) {
      task.cancel();
      await _engine.drop(task.hash);
    }
    if (_tasks.isEmpty) {
      unawaited(DownloadNotificationService.stop());
    }
    final item = _downloadService.currentDownloads.firstWhere(
      (e) => e.id == id,
      orElse: () => throw StateError('Item $id not found in downloads'),
    );
    await _downloadService.addDownload(
      item.copyWith(status: 'paused', downloadSpeed: 0, peers: 0),
    );
    log('torrent download manager: paused download $id');
  }

  /// Resumes a paused or failed download.
  Future<void> resumeDownload(String id) async {
    final item = _downloadService.currentDownloads.firstWhere(
      (e) => e.id == id,
      orElse: () => throw StateError('Item $id not found in downloads'),
    );
    await startDownload(item);
  }

  /// Cancels an in-progress download and cleans up temporary partial files.
  Future<void> cancelDownload(String id) async {
    final task = _tasks.remove(id);
    if (task != null) {
      task.cancel();
      await _engine.drop(task.hash);
      if (await task.partFile.exists()) {
        await task.partFile.delete();
      }
    }
    if (_tasks.isEmpty) {
      unawaited(DownloadNotificationService.stop());
    }
    final item = _downloadService.currentDownloads.firstWhere(
      (e) => e.id == id,
      orElse: () => throw StateError('Item $id not found in downloads'),
    );
    if (item.localFilePath != null) {
      final partFile = File('${item.localFilePath}.part');
      if (await partFile.exists()) await partFile.delete();
    }
    await _downloadService.removeDownload(id);
    log('torrent download manager: cancelled download $id');
  }

  /// Deletes a completed or paused download, including its file on disk.
  Future<void> deleteDownload(String id) async {
    final task = _tasks.remove(id);
    if (task != null) {
      task.cancel();
      await _engine.drop(task.hash);
      if (await task.partFile.exists()) await task.partFile.delete();
      if (await task.targetFile.exists()) await task.targetFile.delete();
    }
    if (_tasks.isEmpty) {
      unawaited(DownloadNotificationService.stop());
    }
    final item = _downloadService.currentDownloads.firstWhere(
      (e) => e.id == id,
      orElse: () => throw StateError('Item $id not found in downloads'),
    );
    if (item.localFilePath != null) {
      final file = File(item.localFilePath!);
      if (await file.exists()) await file.delete();
      final partFile = File('${item.localFilePath}.part');
      if (await partFile.exists()) await partFile.delete();
    }
    for (final path in item.subtitleFilePaths.values) {
      try {
        final subFile = File(path);
        if (await subFile.exists()) await subFile.delete();
      } catch (_) {}
    }
    await _downloadService.removeDownload(id);
    log('torrent download manager: deleted download $id');
  }

  Future<void> _autoFetchSubtitles({
    required DownloadedItem item,
    required String imdbId,
    required String preferredLang,
  }) async {
    try {
      final subs = await SubtitleService().fetchSubtitles(
        imdbId: imdbId,
        type: item.mediaType,
        season: item.season ?? 1,
        episode: item.episode ?? 1,
      );
      if (subs.isEmpty) return;

      final needle = preferredLang.toLowerCase();
      final match = subs.firstWhere(
        (s) =>
            s.language.toLowerCase() == needle ||
            s.lang.toLowerCase() == needle,
        orElse: () => subs.first,
      );

      await downloadSubtitleForItem(
        id: item.id,
        language: match.language,
        subUrl: match.url,
      );
    } catch (e) {
      log('torrent download manager: auto subtitle download failed: $e');
    }
  }

  /// Downloads and attaches a single subtitle file to a downloaded item.
  Future<bool> downloadSubtitleForItem({
    required String id,
    required String language,
    required String subUrl,
  }) async {
    final item = _downloadService.currentDownloads.firstWhere(
      (e) => e.id == id,
      orElse: () => throw StateError('Item $id not found in downloads'),
    );
    var existingCount = 0;
    for (final key in item.subtitleFilePaths.keys) {
      if (key == language || key.startsWith('$language (')) existingCount++;
    }
    final added = await downloadSubtitlesForItem(
      id: id,
      language: language,
      subUrls: [subUrl],
      startIndex: existingCount,
    );
    return added > 0;
  }

  /// Downloads several candidate subtitles for one language (for example every
  /// English release) and attaches them all. The first keeps the plain language
  /// label and later ones become `English (2)`, `English (3)`, so the player
  /// lists each as a separate selectable track.
  ///
  /// [startIndex] lets the picker add only the backups that are still missing
  /// without overwriting the ones already on disk.
  Future<int> downloadSubtitlesForItem({
    required String id,
    required String language,
    required List<String> subUrls,
    int startIndex = 0,
  }) async {
    if (subUrls.isEmpty) return 0;

    var item = _downloadService.currentDownloads.firstWhere(
      (e) => e.id == id,
      orElse: () => throw StateError('Item $id not found in downloads'),
    );
    final downloadsDir = await _getDownloadDirectory();
    var added = 0;

    for (var i = 0; i < subUrls.length; i++) {
      final copy = startIndex + i;
      final label = copy == 0 ? language : '$language (${copy + 1})';
      final safeLang = label.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '_');
      final code = subUrls[i].toLowerCase();
      final ext = code.contains('.vtt') ? '.vtt' : '.srt';
      final targetPath = '${downloadsDir.path}/${item.id}_$safeLang$ext';

      final file = await SubtitleService().downloadSubtitleFile(
        url: subUrls[i],
        targetPath: targetPath,
      );
      if (file == null || !await file.exists()) continue;

      final updatedSubs = List<String>.from(item.downloadedSubtitles);
      if (!updatedSubs.contains(label)) updatedSubs.add(label);

      final updatedPaths = Map<String, String>.from(item.subtitleFilePaths);
      updatedPaths[label] = targetPath;

      item = item.copyWith(
        downloadedSubtitles: updatedSubs,
        subtitleFilePaths: updatedPaths,
      );
      await _downloadService.addDownload(item);
      added++;
    }

    if (added > 0) {
      log(
        'torrent download manager: attached $added $language subtitle(s) '
        'to ${item.id}',
      );
    }
    return added;
  }

  void dispose() {
    for (final task in _tasks.values) {
      task.cancel();
    }
    _tasks.clear();
    unawaited(DownloadNotificationService.stop());
  }
}
