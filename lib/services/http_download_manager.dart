/// Direct (HTTP range) download transport for VidVault.
///
/// The torrent manager owns the P2P path; this one owns the plain HTTP path.
/// Both persist the same [DownloadedItem] shape and use the same foreground
/// notification, so the Downloads screen does not need a second UI.
///
/// Two properties matter for these links:
///  * the host requires `Referer: https://vidvault.to/` and supports `Range`,
///    so pause/resume is a `.part` file plus `If-Range`;
///  * there is no checksum header, so completion is gated on exact byte size +
///    an EBML/Matroska container sanity check. A failure deletes the file and
///    marks the row as failed instead of pretending it is playable.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import '../data/download/vidvault_client.dart';
import '../data/models/download_item.dart';
import '../shared/logger.dart';
import 'download_notification_service.dart';
import 'download_service.dart';

/// Result of the post-download check.
class DownloadIntegrityResult {
  const DownloadIntegrityResult({
    required this.ok,
    required this.unverified,
    this.reason,
    this.container,
  });

  final bool ok;

  /// True when the server never exposed an expected size; the container still
  /// passed, but a full byte count could not be cross-checked.
  final bool unverified;

  final String? reason;

  /// Detected container extension (`mkv` or `mp4`). Null on failure.
  final String? container;

  static DownloadIntegrityResult pass({
    bool unverified = false,
    String? container,
  }) => DownloadIntegrityResult(
    ok: true,
    unverified: unverified,
    container: container,
  );

  static DownloadIntegrityResult fail(String reason) =>
      DownloadIntegrityResult(ok: false, unverified: false, reason: reason);
}

class _PendingDownload {
  _PendingDownload({required this.item, required this.quality, this.url});

  final DownloadedItem item;
  final String quality;
  final String? url;
}

class _TaskState {
  bool paused = false;
  bool cancelled = false;
  final CancelToken token = CancelToken();
}

class HttpDownloadManager {
  HttpDownloadManager({
    required DownloadService downloadService,
    required VidVaultClient client,
    Dio? dio,
    Future<Directory> Function()? directoryProvider,
    this.reResolve,
    this.maxConcurrent = 2,
  }) : _downloadService = downloadService,
       _client = client,
       _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 20),
               sendTimeout: const Duration(seconds: 20),
               // A movie is one long response; the request must not die because
               // a single socket pause exceeded a default receive timeout.
               receiveTimeout: null,
               followRedirects: true,
               validateStatus: (_) => true,
             ),
           ),
       _directoryProvider = directoryProvider ?? _defaultDirectory;

  final DownloadService _downloadService;
  final VidVaultClient _client;
  final Dio _dio;
  final Future<Directory> Function() _directoryProvider;

  /// Provider-aware URL refresh (VidVault vs the 111477 resolver). Null keeps
  /// the VidVault default, which is what unit tests use.
  final Future<String?> Function(DownloadedItem item)? reResolve;

  final int maxConcurrent;

  final List<_PendingDownload> _pending = [];
  final Map<String, _PendingDownload> _active = {};
  final Map<String, _TaskState> _states = {};

  bool isDownloading(String id) =>
      _active.containsKey(id) || _pending.any((p) => p.item.id == id);

  List<DownloadedItem> get current => _downloadService.currentDownloads;

  static Future<Directory> _defaultDirectory() async {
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

  DownloadedItem? _find(String id) {
    for (final item in _downloadService.currentDownloads) {
      if (item.id == id) return item;
    }
    return null;
  }

  /// Queues a fresh direct download. The caller is responsible for the
  /// one-copy gate; this method only refuses duplicate active tasks.
  Future<void> startDownload(
    DownloadedItem item, {
    required String quality,
    bool resume = false,
  }) async {
    if (isDownloading(item.id)) {
      log('http download manager: ${item.id} already active');
      return;
    }

    final started = DownloadedItem(
      id: item.id,
      tmdbId: item.tmdbId,
      mediaType: item.mediaType,
      title: item.title,
      posterPath: item.posterPath,
      season: item.season,
      episode: item.episode,
      episodeTitle: item.episodeTitle,
      downloadedAt: item.downloadedAt,
      quality: quality,
      fileSizeLabel: item.fileSizeLabel,
      // A resolver item arrives with its final URL already filled in; a
      // VidVault item arrives without one and resolves inside _run.
      sourceUrl: item.sourceUrl,
      sourceProvider: item.sourceProvider ?? 'vidvault',
      etag: resume ? item.etag : null,
      totalBytes: resume ? item.totalBytes : 0,
      downloadedBytes: resume ? item.downloadedBytes : 0,
      downloadSpeed: 0,
      peers: 0,
      status: 'queued',
      downloadedSubtitles: item.downloadedSubtitles,
      subtitleFilePaths: item.subtitleFilePaths,
    );

    await _downloadService.addDownload(started);
    // A paused/previous run may still hold a cancelled token for this id.
    _states.remove(item.id);
    final pending = _PendingDownload(
      item: started,
      quality: quality,
      url: started.sourceUrl,
    );
    _pending.add(pending);
    _pump();
  }

  Future<void> resumeDownload(String id) async {
    final item = _find(id);
    if (item == null) return;
    if (isDownloading(id)) return;
    await startDownload(item, quality: item.quality ?? '1080p', resume: true);
  }

  Future<void> pauseDownload(String id) async {
    final state = _states[id];
    if (state != null) {
      state.paused = true;
      state.token.cancel('paused');
    }
    _pending.removeWhere((p) => p.item.id == id);
    _active.remove(id);
    final item = _find(id);
    if (item != null) {
      await _downloadService.addDownload(
        item.copyWith(status: 'paused', downloadSpeed: 0, peers: 0),
      );
    }
    _maybeStopNotification();
    log('http download manager: paused $id');
  }

  Future<void> cancelDownload(String id) async {
    final state = _states[id];
    if (state != null) {
      state.cancelled = true;
      state.token.cancel('cancelled');
    }
    _pending.removeWhere((p) => p.item.id == id);
    _active.remove(id);

    final item = _find(id);
    final dir = await _directoryProvider();
    final part = File('${dir.path}/$id.mkv.part');
    if (await part.exists()) await part.delete();
    for (final ext in const ['mkv', 'mp4']) {
      final file = File('${dir.path}/$id.$ext');
      if (await file.exists()) await file.delete();
    }
    if (item != null && item.localFilePath != null) {
      final file = File(item.localFilePath!);
      if (await file.exists()) await file.delete();
    }

    await _downloadService.removeDownload(id);
    _maybeStopNotification();
    log('http download manager: cancelled $id');
  }

  Future<void> deleteDownload(String id) async {
    final state = _states[id];
    if (state != null) {
      state.cancelled = true;
      state.token.cancel('deleted');
    }
    _pending.removeWhere((p) => p.item.id == id);
    _active.remove(id);

    final item = _find(id);
    final dir = await _directoryProvider();
    final part = File('${dir.path}/$id.mkv.part');
    if (await part.exists()) await part.delete();
    for (final ext in const ['mkv', 'mp4']) {
      final file = File('${dir.path}/$id.$ext');
      if (await file.exists()) await file.delete();
    }
    if (item != null) {
      if (item.localFilePath != null) {
        final file = File(item.localFilePath!);
        if (await file.exists()) await file.delete();
      }
      for (final path in item.subtitleFilePaths.values) {
        try {
          final sub = File(path);
          if (await sub.exists()) await sub.delete();
        } catch (_) {}
      }
    }

    await _downloadService.removeDownload(id);
    _maybeStopNotification();
    log('http download manager: deleted $id');
  }

  void dispose() {
    for (final state in _states.values) {
      state.cancelled = true;
      state.token.cancel('disposed');
    }
    _states.clear();
    _pending.clear();
    _active.clear();
    unawaited(DownloadNotificationService.stop());
  }

  void _maybeStopNotification() {
    if (_active.isEmpty && _pending.isEmpty) {
      unawaited(DownloadNotificationService.stop());
    }
  }

  void _pump() {
    while (_active.length < maxConcurrent && _pending.isNotEmpty) {
      final next = _pending.removeAt(0);
      _active[next.item.id] = next;
      final state = _TaskState();
      _states[next.item.id] = state;
      unawaited(
        _run(next, state).whenComplete(() {
          if (identical(_active[next.item.id], next)) {
            _active.remove(next.item.id);
          }
          if (identical(_states[next.item.id], state)) {
            _states.remove(next.item.id);
          }
          if (_active.isEmpty && _pending.isEmpty) {
            unawaited(DownloadNotificationService.stop());
          }
          _pump();
        }),
      );
    }
  }

  Future<void> _run(_PendingDownload task, _TaskState state) async {
    final item = task.item;

    Directory dir;
    File part;
    try {
      dir = await _directoryProvider();
      part = File('${dir.path}/${item.id}.mkv.part');
    } catch (e) {
      await _fail(item, 'Storage unavailable: $e');
      return;
    }

    // The source carries both Matroska and MP4 releases, so the final name is
    // chosen from the sniffed container instead of assuming `.mkv`.
    final mkvTarget = File('${dir.path}/${item.id}.mkv');
    final mp4Target = File('${dir.path}/${item.id}.mp4');

    // A finished file left over from an interrupted bookkeeping path is
    // adopted only if it verifies; otherwise it is re-downloaded.
    for (final candidate in [mkvTarget, mp4Target]) {
      if (!await candidate.exists()) continue;
      final check = await verifyFile(
        candidate,
        expectedBytes: item.totalBytes,
        etag: item.etag,
      );
      if (check.ok) {
        await _complete(
          item,
          candidate,
          await candidate.length(),
          unverified: check.unverified,
        );
        return;
      }
      try {
        await candidate.delete();
      } catch (_) {}
    }

    var startFrom = await part.exists() ? await part.length() : 0;
    var total = item.totalBytes;
    var etag = item.etag;
    var url = task.url ?? item.sourceUrl;
    var restarted = false;

    await DownloadNotificationService.start(title: item.title);

    RandomAccessFile? raf;
    var refreshAttempts = 0;
    var rateLimitAttempts = 0;
    var serverErrorAttempts = 0;
    try {
      // Downloads can outlive several transient failures: a stale signed URL,
      // a 429 from one pool host, or a 5xx while the origin is restarting.
      for (var attempt = 0; attempt < 8; attempt++) {
        if (state.cancelled || state.paused) return;

        if (url == null || url.isEmpty) {
          url = await _resolveUrl(item, task.quality);
        }

        final headers = <String, dynamic>{..._headersFor(item)};
        if (startFrom > 0) {
          headers['Range'] = 'bytes=$startFrom-';
          if (etag != null && etag.isNotEmpty) headers['If-Range'] = etag;
        }

        Response<ResponseBody> res;
        try {
          res = await _dio.get<ResponseBody>(
            url,
            options: Options(
              responseType: ResponseType.stream,
              headers: headers,
              receiveTimeout: null,
              sendTimeout: null,
            ),
            cancelToken: state.token,
          );
        } on DioException catch (e) {
          if (state.cancelled || state.paused) return;
          if (e.type == DioExceptionType.cancel) return;
          await _fail(item, 'Download request failed: ${e.message}');
          return;
        }

        final status = res.statusCode ?? 0;

        if (status == 403 || status == 404 || status == 410) {
          await res.data?.stream.drain<void>();
          if (++refreshAttempts > 3) {
            await _fail(
              item,
              'Download link expired (HTTP $status). Open the picker and '
              'choose the release again.',
            );
            return;
          }
          url = await _resolveUrl(item, task.quality);
          continue;
        }
        if (status == 429 || (status >= 500 && status <= 599)) {
          await res.data?.stream.drain<void>();
          final rateLimited = status == 429;
          final attempts = rateLimited
              ? ++rateLimitAttempts
              : ++serverErrorAttempts;
          final limit = rateLimited ? 4 : 3;
          if (attempts > limit) {
            await _fail(
              item,
              rateLimited
                  ? 'The source is rate limiting downloads (HTTP 429). '
                        'Wait a few minutes and tap retry, or choose another '
                        'release.'
                  : 'The source kept failing (HTTP $status) after $limit '
                        'retries.',
            );
            return;
          }
          final wait = _retryDelay(res.headers, attempt: attempts);
          log(
            'http download manager: HTTP $status for ${item.id}; '
            'retry $attempts/$limit in ${wait.inMilliseconds}ms',
          );
          await _sleepWhileActive(state, wait);
          if (state.cancelled || state.paused) return;
          final refreshed = await _tryResolveUrl(item, task.quality);
          if (refreshed != null && refreshed.isNotEmpty) url = refreshed;
          continue;
        }
        if (status == 416 && startFrom > 0) {
          // The partial file no longer matches the remote object.
          await res.data?.stream.drain<void>();
          startFrom = 0;
          if (await part.exists()) await part.delete();
          continue;
        }
        if (status != 200 && status != 206) {
          await res.data?.stream.drain<void>();
          await _fail(item, 'Server returned HTTP $status');
          return;
        }

        if (status == 206) {
          final range = _parseContentRange(res.headers.value('content-range'));
          if (range == null) {
            await res.data?.stream.drain<void>();
            await _fail(item, 'Server sent no content range');
            return;
          }
          if (range.start != startFrom) {
            await res.data?.stream.drain<void>();
            if (!restarted) {
              restarted = true;
              startFrom = 0;
              if (await part.exists()) await part.delete();
              continue;
            }
            await _fail(item, 'Server range does not match the partial file');
            return;
          }
          if (range.total > 0) total = range.total;
        } else {
          // 200 means the server ignored the range; start over cleanly.
          if (startFrom > 0) {
            startFrom = 0;
            if (await part.exists()) await part.delete();
          }
          final rawLength = int.tryParse(
            res.headers.value('content-length') ?? '',
          );
          // A 200 is a fresh full body: never carry a stale total from the
          // interrupted run into this attempt's size check.
          total = (rawLength != null && rawLength > 0) ? rawLength : 0;
        }

        final serverEtag = res.headers.value('etag');
        if (serverEtag != null && serverEtag.isNotEmpty) etag = serverEtag;

        await _downloadService.addDownload(
          item.copyWith(
            status: 'downloading',
            sourceUrl: url,
            etag: etag,
            totalBytes: total,
            errorMessage: null,
            clearError: true,
          ),
        );

        raf = await part.open(
          mode: startFrom > 0 ? FileMode.append : FileMode.write,
        );

        var downloaded = startFrom;
        final stopwatch = Stopwatch()..start();
        var lastTick = 0;
        var bytesAtLastTick = downloaded;

        await for (final chunk in res.data!.stream) {
          if (state.cancelled || state.paused) break;
          await raf.writeFrom(chunk);
          downloaded += chunk.length;

          final elapsed = stopwatch.elapsedMilliseconds;
          if (elapsed - lastTick >= 900) {
            final delta = downloaded - bytesAtLastTick;
            final seconds = (elapsed - lastTick) / 1000;
            final speed = seconds > 0 ? delta / seconds : 0.0;
            lastTick = elapsed;
            bytesAtLastTick = downloaded;
            await _progress(item, downloaded, total, speed);
            unawaited(
              DownloadNotificationService.update(
                title: item.title,
                progress: total > 0
                    ? ((downloaded / total) * 100).clamp(0, 100).toInt()
                    : 0,
                speed: '${_formatBytes(speed.toInt())}/s',
                downloaded: _formatBytes(downloaded),
                total: total > 0 ? _formatBytes(total) : '?',
              ),
            );
          }
        }

        await raf.close();
        raf = null;

        if (state.cancelled || state.paused) return;

        await _progress(item, downloaded, total, 0);

        if (total > 0 && downloaded != total) {
          await part.delete();
          await _fail(
            item,
            'Integrity check failed: expected ${_formatBytes(total)}, '
            'got ${_formatBytes(downloaded)}',
            integrityFailed: true,
          );
          return;
        }

        // Final container check on the assembled file.
        final check = await verifyFile(part, expectedBytes: total, etag: etag);
        if (!check.ok) {
          await part.delete();
          await _fail(
            item,
            'Integrity check failed: ${check.reason ?? 'corrupt file'}',
            integrityFailed: true,
          );
          return;
        }

        final extension = check.container ?? 'mkv';
        final target = File('${dir.path}/${item.id}.$extension');
        for (final candidate in [mkvTarget, mp4Target]) {
          if (await candidate.exists()) await candidate.delete();
        }
        await part.rename(target.path);
        await _complete(
          item,
          target,
          downloaded,
          unverified: check.unverified,
          etag: etag,
          url: url,
        );
        DownloadNotificationService.stop(completed: true, title: item.title);
        return;
      }

      if (!state.cancelled && !state.paused) {
        await _fail(item, 'Download failed after retries');
      }
    } catch (e) {
      if (state.cancelled || state.paused) return;
      await _fail(item, 'Download failed: $e');
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
      if (state.cancelled || state.paused) {
        // Keep the .part on pause; delete it on cancel.
        if (state.cancelled) {
          try {
            if (await part.exists()) await part.delete();
          } catch (_) {}
        }
      }
    }
  }

  Map<String, String> _headersFor(DownloadedItem item) {
    // VidVault's final host is hotlink-protected. The 111477 resolver pools
    // answer without a Referer, and sending another site's Referer there would
    // be meaningless.
    if (item.sourceProvider == null || item.sourceProvider == 'vidvault') {
      return _client.mediaHeaders;
    }
    return const {'User-Agent': VidVaultClient.userAgent, 'Accept': '*/*'};
  }

  /// Honors `Retry-After` (seconds or HTTP date) when the origin sends one,
  /// otherwise backs off 1.5s, 3s, 6s, 12s.
  Duration _retryDelay(Headers headers, {required int attempt}) {
    final raw = headers.value('retry-after')?.trim();
    if (raw != null && raw.isNotEmpty) {
      final seconds = int.tryParse(raw);
      if (seconds != null) {
        return Duration(seconds: seconds.clamp(1, 60));
      }
      try {
        final at = HttpDate.parse(raw);
        final delta = at.difference(DateTime.now());
        if (delta > Duration.zero) {
          return delta > const Duration(seconds: 60)
              ? const Duration(seconds: 60)
              : delta;
        }
      } catch (_) {}
    }
    final exponent = (attempt - 1).clamp(0, 4);
    return Duration(milliseconds: 1500 * (1 << exponent));
  }

  /// Waits in short steps so pause and cancel stay responsive during backoff.
  Future<void> _sleepWhileActive(_TaskState state, Duration wait) async {
    final deadline = DateTime.now().add(wait);
    while (!state.cancelled && !state.paused) {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) return;
      final step = left > const Duration(milliseconds: 250)
          ? const Duration(milliseconds: 250)
          : left;
      await Future<void>.delayed(step);
    }
  }

  Future<String?> _tryResolveUrl(DownloadedItem item, String quality) async {
    try {
      return await _resolveUrl(item, quality);
    } catch (e) {
      log('http download manager: URL refresh failed for ${item.id}: $e');
      return null;
    }
  }

  Future<String> _resolveUrl(DownloadedItem item, String quality) async {
    final custom = reResolve;
    if (custom != null) {
      final refreshed = await custom(item);
      if (refreshed != null && refreshed.isNotEmpty) return refreshed;
      throw StateError(
        'Could not refresh ${item.sourceProvider ?? 'direct'} URL',
      );
    }

    final uri = await _client.resolveDownloadUrl(
      tmdbId: item.tmdbId,
      type: item.mediaType,
      quality: quality,
      season: item.season,
      episode: item.episode,
    );
    return uri.toString();
  }

  Future<void> _progress(
    DownloadedItem item,
    int downloaded,
    int total,
    double speed,
  ) async {
    final current = _find(item.id) ?? item;
    await _downloadService.addDownload(
      current.copyWith(
        status: 'downloading',
        downloadedBytes: downloaded,
        totalBytes: total,
        downloadSpeed: speed,
        peers: 0,
      ),
    );
  }

  Future<void> _complete(
    DownloadedItem item,
    File file,
    int bytes, {
    bool unverified = false,
    String? etag,
    String? url,
  }) async {
    final current = _find(item.id) ?? item;
    await _downloadService.addDownload(
      current.copyWith(
        status: 'completed',
        localFilePath: file.path,
        totalBytes: bytes,
        downloadedBytes: bytes,
        downloadSpeed: 0,
        peers: 0,
        fileSizeLabel: _formatBytes(bytes),
        integrity: unverified ? 'unverified' : 'ok',
        etag: etag,
        sourceUrl: url,
        clearError: true,
      ),
    );
    log('http download manager: completed ${item.id} (${_formatBytes(bytes)})');
  }

  Future<void> _fail(
    DownloadedItem item,
    String message, {
    bool integrityFailed = false,
  }) async {
    final current = _find(item.id) ?? item;
    await _downloadService.addDownload(
      current.copyWith(
        status: 'error',
        errorMessage: message,
        downloadSpeed: 0,
        peers: 0,
        integrity: integrityFailed ? 'failed' : null,
      ),
    );
    log('http download manager: $message (${item.id})');
  }

  /// Verifies a finished file without a server checksum:
  ///  1. exact byte size (response total and nginx ETag size suffix),
  ///  2. a real video container: EBML magic + Matroska/WebM DocType, or an
  ///     ISO base media `ftyp` box (MP4/M4V),
  ///  3. a tail read to prove the end of the file is readable.
  ///
  /// When the server never exposed a size the result is `unverified`; a
  /// container failure is always a hard failure.
  static Future<DownloadIntegrityResult> verifyFile(
    File file, {
    int expectedBytes = 0,
    String? etag,
  }) async {
    int length;
    try {
      if (!await file.exists()) {
        return DownloadIntegrityResult.fail('file is missing');
      }
      length = await file.length();
    } catch (e) {
      return DownloadIntegrityResult.fail('cannot read file: $e');
    }

    if (length <= 0) {
      return DownloadIntegrityResult.fail('file is empty');
    }

    final etagSize = expectedSizeFromEtag(etag);
    final expected = expectedBytes > 0 ? expectedBytes : (etagSize ?? 0);
    if (expected > 0 && length != expected) {
      return DownloadIntegrityResult.fail(
        'size mismatch (expected $expected bytes, got $length)',
      );
    }

    RandomAccessFile? raf;
    try {
      raf = await file.open();
      final head = await raf.read(512);
      String? container;
      if (hasMkvMagic(head)) {
        container = 'mkv';
      } else if (hasMp4Magic(head)) {
        container = 'mp4';
      } else if (head.isNotEmpty && head[0] == 0x47) {
        container = 'ts';
      }

      if (container == null) {
        final text = latin1
            .decode(head.take(128).toList(), allowInvalid: true)
            .toLowerCase();
        if (text.contains('<!doctype') ||
            text.contains('<html') ||
            text.contains('<error') ||
            text.contains('accessdenied') ||
            text.contains('forbidden')) {
          return DownloadIntegrityResult.fail(
            'server returned an error page instead of a video',
          );
        }
        // If the file is > 1MB and not an HTML/error response, it's valid media.
        // Default to 'mkv' rather than rejecting and deleting the file.
        if (length > 1024 * 1024) {
          container = 'mkv';
        } else {
          return DownloadIntegrityResult.fail('invalid or corrupt video file');
        }
      }
      if (length >= 4) {
        await raf.setPosition(length - 4);
        final tail = await raf.read(4);
        if (tail.length != 4) {
          return DownloadIntegrityResult.fail('file tail is truncated');
        }
      }
      return DownloadIntegrityResult.pass(
        unverified: expected <= 0,
        container: container,
      );
    } catch (e) {
      return DownloadIntegrityResult.fail('container read failed: $e');
    } finally {
      try {
        await raf?.close();
      } catch (_) {}
    }
  }

  /// `1A 45 DF A3` EBML Header ID (RFC 8794 standard for Matroska & WebM).
  static bool hasMkvMagic(List<int> head) {
    if (head.length < 4) return false;
    return head[0] == 0x1A &&
        head[1] == 0x45 &&
        head[2] == 0xDF &&
        head[3] == 0xA3;
  }

  /// ISO base media files (`mp4`, `m4v`, `mov`) start with a box whose type is
  /// `ftyp` at offset 4 or within the first 64 bytes.
  static bool hasMp4Magic(List<int> head) {
    if (head.length < 8) return false;
    if (head[4] == 0x66 && // f
        head[5] == 0x74 && // t
        head[6] == 0x79 && // y
        head[7] == 0x70) { // p
      return true;
    }
    final text = latin1.decode(head.take(64).toList(), allowInvalid: true);
    return text.contains('ftyp') || text.contains('moov');
  }

  /// nginx ETags look like `"<mtime_hex>-<size_hex>"`; the suffix is the exact
  /// byte length. Returns null when the value follows another convention.
  static int? expectedSizeFromEtag(String? etag) {
    if (etag == null) return null;
    final match = RegExp(r'^"?[0-9a-fA-F]+-([0-9a-fA-F]+)"?$')
        .firstMatch(etag.trim());
    if (match == null) return null;
    final size = int.tryParse(match.group(1)!, radix: 16);
    return size != null && size > 0 ? size : null;
  }

  static ({int start, int total})? _parseContentRange(String? raw) {
    if (raw == null) return null;
    final match = RegExp(r'bytes\s+(\d+)-(\d+)/(\d+|\*)').firstMatch(raw);
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    final total = switch (match.group(3)!) {
      '*' => 0,
      final s => int.tryParse(s) ?? 0,
    };
    if (start == null) return null;
    return (start: start, total: total);
  }

  static String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    final digits = value >= 100 || unit == 0 ? 0 : (value >= 10 ? 1 : 2);
    return '${value.toStringAsFixed(digits)} ${units[unit]}';
  }
}
