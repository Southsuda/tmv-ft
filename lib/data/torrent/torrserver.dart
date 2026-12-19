/// The torrent engine: TorrServer as a child process, driven over its local
/// HTTP API.
///
/// Why a process and not an FFI library: the engine is a Go program (anacrolix
/// torrent). PlayTorrio ships it inside their APK as
/// `jniLibs/arm64-v8a/libtorrserver.so` — a native-lib slot is the only place an
/// APK can carry a file Android extracts with the exec bit — and so do we. See
/// `android/app/src/main/jniLibs/README.md` for provenance and licensing.
///
/// Contract (verified against TorrServer's own API):
///   `libtorrserver.so -p <port> -d <dataDir>`
///   `GET  /echo`                                   → version
///   `POST /torrents {"action":"add","link":…}`      → torrent json
///   `POST /torrents {"action":"get","hash":…}`      → files + live stats
///   `POST /torrents {"action":"drop","hash":…}`     → free RAM, stop seeding
///   `GET  /stream?link=<hash>&index=<fileId>&play`  → the URL mpv plays
///   `POST /shutdown`
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import '../../shared/logger.dart';

/// Method channel for the one thing Dart cannot ask Android: where the
/// extractor put the native libs.
const MethodChannel _platform = MethodChannel('com.tmovies.flutter/native');

/// A file inside a torrent, as TorrServer reports it. [id] is 1-based and is
/// exactly the `index` the stream URL wants.
class TorrentFile {
  const TorrentFile({required this.id, required this.path, required this.length});

  final int id;
  final String path;
  final int length;

  String get name => path.split('/').last;
  String get sizeLabel => formatBytesLocal(length);
}

/// Live numbers for the stats chip. Everything here comes from TorrServer; none
/// of it is guessed.
class TorrentStats {
  const TorrentStats({
    required this.hash,
    this.name = '',
    this.downloadSpeed = 0,
    this.uploadSpeed = 0,
    this.activePeers = 0,
    this.totalPeers = 0,
    this.connectedSeeders = 0,
    this.loadedBytes = 0,
    this.totalBytes = 0,
    this.preloadedBytes = 0,
    this.statString = '',
  });

  final String hash;
  final String name;

  /// Bytes per second.
  final double downloadSpeed;
  final double uploadSpeed;
  final int activePeers;
  final int totalPeers;
  final int connectedSeeders;
  final int loadedBytes;
  final int totalBytes;
  final int preloadedBytes;
  final String statString;

  String get speedLabel => downloadSpeed <= 0
      ? '0 KB/s'
      : '${(downloadSpeed / 1024 / 1024).toStringAsFixed(downloadSpeed > 1024 * 1024 ? 1 : 2)} MB/s';

  /// Share of the *file being played* that is buffered, 0..1. TorrServer's
  /// loadedSize covers the whole torrent, so this is a floor, not a lie.
  double get bufferedFraction =>
      totalBytes <= 0 ? 0 : (loadedBytes / totalBytes).clamp(0.0, 1.0);

  String get peersLabel => '$activePeers/$totalPeers peers';
}

class TorrentEngineException implements Exception {
  TorrentEngineException(this.message);
  final String message;
  @override
  String toString() => message;
}

class TorrentEngine {
  TorrentEngine._();
  static final TorrentEngine instance = TorrentEngine._();
  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 5),
    receiveTimeout: const Duration(seconds: 20),
  ));

  Process? _process;
  int? _port;
  String? _version;
  Future<void>? _starting;

  bool get isRunning => _port != null && _process != null;
  int? get port => _port;
  String? get version => _version;

  /// Starts the engine if it is not up. Safe to call concurrently: every caller
  /// awaits the same future.
  Future<void> ensureStarted() {
    if (isRunning) return Future<void>.value();
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<void> _start() async {
    if (!Platform.isAndroid) {
      throw TorrentEngineException(
          'The torrent engine only ships for Android in this build.');
    }
    final libDir = await _nativeLibraryDir();
    if (libDir == null) {
      throw TorrentEngineException('Could not locate the Android native lib dir.');
    }
    final binary = File('$libDir/libtorrserver.so');
    if (!await binary.exists()) {
      throw TorrentEngineException(
          'Torrent engine missing at ${binary.path}. '
          'Rebuild with the bundled libtorrserver.so.');
    }

    final support = await getApplicationSupportDirectory();
    final dataDir = Directory('${support.path}/torrserver');
    if (!await dataDir.exists()) await dataDir.create(recursive: true);

    // A previous run that was killed leaves TorrServer holding its BoltDB lock
    // and the port. Clear it before starting, or the new instance exits at once
    // with "timeout" and looks like a broken binary.
    await _killStale(dataDir);

    final port = await _freePort();
    log('torrent engine: starting ${binary.path} -p $port -d ${dataDir.path}');
    final Process process;
    try {
      process = await Process.start(
        binary.path,
        ['-p', '$port', '-d', dataDir.path],
        workingDirectory: dataDir.path,
      );
    } on ProcessException catch (e) {
      throw TorrentEngineException('Torrent engine would not start: ${e.message}');
    }
    _process = process;
    _port = port;
    // Record the pid: an engine left behind by a killed app keeps seeding (and
    // downloading) with nothing on screen to stop it, so the next run has to be
    // able to find it again.
    unawaited(_writePid(dataDir, process.pid));

    final logs = <String>[];
    void capture(String line) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) return;
      logs.add(trimmed);
      if (logs.length > 40) logs.removeAt(0);
    }

    process.stdout.transform(utf8.decoder).listen(capture);
    process.stderr.transform(utf8.decoder).listen(capture);
    unawaited(process.exitCode.then((code) {
      if (_port == port) {
        log('torrent engine: exited (code $code); last: '
            '${logs.isEmpty ? '-' : logs.last}');
        _process = null;
        _port = null;
      }
    }));

    // /echo answers as soon as the HTTP listener is up. 15 s is generous for a
    // cold Go binary on a phone; shorter timeouts produced false failures.
    final deadline = DateTime.now().add(const Duration(seconds: 15));
    while (DateTime.now().isBefore(deadline)) {
      if (_process == null) {
        throw TorrentEngineException(
            'Torrent engine exited during startup. ${logs.isEmpty ? '' : logs.last}');
      }
      try {
        final res = await _dio.getUri<String>(
          Uri.parse('http://127.0.0.1:$port/echo'),
          options: Options(responseType: ResponseType.plain),
        );
        if (res.statusCode == 200) {
          _version = (res.data ?? '').trim();
          log('torrent engine: TorrServer ${_version ?? ''} on port $port');
          await _applyDefaults();
          return;
        }
      } catch (_) {
        // not up yet
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    await stop();
    throw TorrentEngineException(
        'Torrent engine did not answer on port $port within 15 s.');
  }

  /// One-time engine tuning. Read-modify-write the whole `sets` object: posting
  /// a partial one resets every other field to Go's zero value.
  Future<void> _applyDefaults() async {
    try {
      final current = await _post('/settings', {'action': 'get'});
      if (current is! Map) return;
      final sets = (current['sets'] as Map?)?.cast<String, dynamic>() ?? current;
      sets['CacheSize'] = 256 * 1024 * 1024; // 256 MB — 4K reads outrun 64 MB
      sets['Preload'] = false; // preloading the whole file is not streaming
      sets['UseDisk'] = false; // RAM cache; the file itself is never persisted
      await _post('/settings', {'action': 'set', 'sets': sets});
      log('torrent engine: cache ${(sets['CacheSize'] as num) ~/ (1024 * 1024)} MB');
    } catch (e) {
      // Tuning is not function: a failure here must not block playback.
      log('torrent engine: settings tunable failed: $e');
    }
  }

  /// Adds a magnet (or bare infohash) and returns the normalised hash.
  Future<String> addMagnet(String magnetOrHash, {String? title}) async {
    await ensureStarted();
    final magnet = magnetOrHash.startsWith('magnet:')
        ? magnetOrHash
        : 'magnet:?xt=urn:btih:$magnetOrHash';
    final res = await _post('/torrents', {
      'action': 'add',
      'link': magnet,
      if (title != null && title.isNotEmpty) 'title': title,
      'save_to_db': false,
    });
    final map = res is Map ? res.cast<String, dynamic>() : const <String, dynamic>{};
    final hash = (map['hash'] as String?)?.toLowerCase();
    if (hash == null || hash.isEmpty) {
      throw TorrentEngineException('Torrent engine rejected the magnet.');
    }
    log('torrent engine: added $hash');
    return hash;
  }

  /// Polls until the torrent has a file list. Metadata comes from the swarm, so
  /// this is the step that can legitimately fail on a dead torrent.
  Future<List<TorrentFile>> waitForFiles(
    String hash, {
    Duration timeout = const Duration(seconds: 40),
    void Function(TorrentStats stats)? onProgress,
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final stats = await info(hash);
      if (stats.files.isNotEmpty) return stats.files;
      onProgress?.call(stats.info);
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    throw TorrentEngineException(
        'Could not retrieve torrent metadata from the swarm. '
        'Check the release has seeders, then try another one.');
  }

  Future<TorrentInfoResult> info(String hash) async {
    await ensureStarted();
    final res = await _post('/torrents', {'action': 'get', 'hash': hash});
    final map = res is Map ? res.cast<String, dynamic>() : const <String, dynamic>{};
    final files = <TorrentFile>[];
    final raw = map['file_stats'];
    if (raw is List) {
      for (final f in raw) {
        if (f is! Map) continue;
        files.add(TorrentFile(
          id: (f['id'] as num?)?.toInt() ?? 0,
          path: (f['path'] as String?) ?? '',
          length: (f['length'] as num?)?.toInt() ?? 0,
        ));
      }
    }
    return TorrentInfoResult(
      files: files,
      info: TorrentStats(
        hash: hash,
        name: (map['name'] as String?) ?? '',
        downloadSpeed: (map['download_speed'] as num?)?.toDouble() ?? 0,
        uploadSpeed: (map['upload_speed'] as num?)?.toDouble() ?? 0,
        activePeers: (map['active_peers'] as num?)?.toInt() ?? 0,
        totalPeers: (map['total_peers'] as num?)?.toInt() ?? 0,
        connectedSeeders: (map['connected_seeders'] as num?)?.toInt() ?? 0,
        loadedBytes: (map['loaded_size'] as num?)?.toInt() ?? 0,
        totalBytes: (map['torrent_size'] as num?)?.toInt() ?? 0,
        preloadedBytes: (map['preloaded_bytes'] as num?)?.toInt() ?? 0,
        statString: (map['stat_string'] as String?) ?? '',
      ),
    );
  }

  /// The URL the player opens. [fileId] is TorrServer's 1-based file id.
  Uri streamUrl(String hash, int fileId) {
    final port = _port;
    if (port == null) throw TorrentEngineException('Torrent engine is not running.');
    return Uri.parse('http://127.0.0.1:$port/stream')
        .replace(queryParameters: {
      'link': hash,
      'index': '${fileId <= 0 ? 1 : fileId}',
      'play': '',
    });
  }

  /// Stops seeding and frees the cache. Called when the player closes — a phone
  /// left seeding all night is a battery complaint, not a feature.
  Future<void> drop(String hash) async {
    if (!isRunning) return;
    try {
      await _post('/torrents', {'action': 'drop', 'hash': hash});
      log('torrent engine: dropped $hash');
    } catch (e) {
      log('torrent engine: drop failed: $e');
    }
  }

  Future<void> stop() async {
    final port = _port;
    final proc = _process;
    _port = null;
    _process = null;
    if (port != null) {
      try {
        await _dio.getUri(Uri.parse('http://127.0.0.1:$port/shutdown'),
            options: Options(receiveTimeout: const Duration(seconds: 2)));
      } catch (_) {}
    }
    if (proc != null) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      proc.kill(ProcessSignal.sigkill);
    }
    try {
      final support = await getApplicationSupportDirectory();
      final pidFile = File('${support.path}/torrserver/torrserver.pid');
      if (await pidFile.exists()) await pidFile.delete();
    } catch (_) {}
    _version = null;
    log('torrent engine: stopped');
  }

  // ── plumbing ─────────────────────────────────────────────────────────────

  Future<dynamic> _post(String path, Map<String, dynamic> body) async {
    final port = _port;
    if (port == null) throw TorrentEngineException('Torrent engine is not running.');
    final res = await _dio.postUri<dynamic>(
      Uri.parse('http://127.0.0.1:$port$path'),
      data: body,
      options: Options(contentType: 'application/json'),
    );
    final data = res.data;
    if (data is String && data.trim().isEmpty) return null;
    if (data is String) {
      try {
        return jsonDecode(data);
      } catch (_) {
        return data;
      }
    }
    return data;
  }

  Future<String?> _nativeLibraryDir() async {
    try {
      return await _platform.invokeMethod<String>('nativeLibraryDir');
    } catch (e) {
      log('torrent engine: nativeLibraryDir unavailable: $e');
      return null;
    }
  }

  /// Kills an engine left behind by a previous run and deletes its pid file.
  ///
  /// Called at app start: an orphaned TorrServer is invisible (no screen, no
  /// notification) but still has a swarm attached, so it keeps using data and
  /// battery until something stops it. `am force-stop` does not reap it.
  static Future<void> cleanupOrphan() async {
    try {
      final support = await getApplicationSupportDirectory();
      final dataDir = Directory('${support.path}/torrserver');
      if (!await dataDir.exists()) return;
      await TorrentEngine.instance._killStale(dataDir);
    } catch (_) {
      // Startup must never be blocked by torrent bookkeeping.
    }
  }

  Future<void> _writePid(Directory dataDir, int pid) async {
    try {
      // pid *and* port: the reliable way to stop a TorrServer is to ask it to
      // shut down over HTTP (a Go process always obeys its own /shutdown). A
      // signal from here can be refused by the platform's policy layer, and a
      // half-dead engine still holds a swarm.
      final port = _port;
      await File('${dataDir.path}/torrserver.pid')
          .writeAsString('{"pid":$pid,"port":${port ?? 0}}');
      await _platform.invokeMethod<void>('registerTorrentPid', {'pid': pid});
    } catch (e) {
      log('torrent engine: could not record pid $pid: $e');
    }
  }

  Future<int> _freePort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  /// Stops an engine left behind by a previous run.
  ///
  /// Order matters: ask it to shut down over HTTP first, because that is the one
  /// request a Go program always honours and it also releases the BoltDB lock on
  /// [dataDir]. Then signal the pid, then delete the record. `am force-stop` does
  /// not reap a child process, so this is the only thing standing between a
  /// crashed app and a phone that keeps uploading to a swarm.
  Future<void> _killStale(Directory dataDir) async {
    final pidFile = File('${dataDir.path}/torrserver.pid');
    if (!await pidFile.exists()) return;

    var pid = 0;
    var port = 0;
    try {
      final raw = (await pidFile.readAsString()).trim();
      if (raw.startsWith('{')) {
        final map = jsonDecode(raw) as Map<String, dynamic>;
        pid = (map['pid'] as num?)?.toInt() ?? 0;
        port = (map['port'] as num?)?.toInt() ?? 0;
      } else {
        pid = int.tryParse(raw) ?? 0; // older record: pid only
      }
    } catch (_) {
      // A corrupt record is still worth deleting; a stale engine that cannot be
      // identified will be replaced on the next start anyway.
    }

    if (port > 0) {
      try {
        await _dio.getUri(
          Uri.parse('http://127.0.0.1:$port/shutdown'),
          options: Options(receiveTimeout: const Duration(seconds: 2)),
        );
        log('torrent engine: shut down stale engine on port $port');
        await Future<void>.delayed(const Duration(milliseconds: 400));
      } catch (_) {
        // Not listening any more — fall through to the pid.
      }
    }

    if (pid > 0) {
      final signalled = Process.killPid(pid, ProcessSignal.sigkill);
      log(signalled
          ? 'torrent engine: killed stale pid $pid'
          : 'torrent engine: stale pid $pid was already gone');
      if (signalled) await Future<void>.delayed(const Duration(milliseconds: 200));
    }

    try {
      await pidFile.delete();
    } catch (_) {}
  }
}

class TorrentInfoResult {
  const TorrentInfoResult({required this.files, required this.info});
  final List<TorrentFile> files;
  final TorrentStats info;
}

/// How many bytes a human-readable label means. Local copy so this file does not
/// depend on the release model just to print a size.
String formatBytesLocal(int bytes) {
  if (bytes <= 0) return '0 B';
  const suffixes = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var i = 0;
  while (value >= 1024 && i < suffixes.length - 1) {
    value /= 1024;
    i++;
  }
  return '${value.toStringAsFixed(value >= 100 || i == 0 ? 0 : 1)} ${suffixes[i]}';
}

const Set<String> kVideoExtensions = {
  '.mkv', '.mp4', '.avi', '.mov', '.webm', '.m4v', '.ts', '.m2ts', '.mpg',
  '.mpeg', '.wmv', '.flv', '.ogv', '.divx',
};

bool isVideoFile(String path) {
  final lower = path.toLowerCase();
  final dot = lower.lastIndexOf('.');
  if (dot < 0) return false;
  return kVideoExtensions.contains(lower.substring(dot));
}

final RegExp _episodeTag =
    RegExp(r'[sS](\d{1,2})[\s._-]?[eE](\d{1,3})|(\d{1,2})x(\d{1,3})');

/// Which file inside the torrent to play.
///
/// Order matters: an explicit filename from the upstream (Torrentio ships one)
/// beats guessing, a SxxEyy match beats size for TV, and size beats everything
/// else because a pack's extras are never the biggest file.
TorrentFile pickTorrentFile(
  List<TorrentFile> files, {
  String? hintName,
  int? season,
  int? episode,
}) {
  final videos = files.where((f) => isVideoFile(f.path)).toList();
  final pool = videos.isEmpty ? List<TorrentFile>.from(files) : videos;
  if (pool.isEmpty) {
    throw TorrentEngineException('No playable file inside this torrent.');
  }

  if (hintName != null && hintName.trim().isNotEmpty) {
    final needle = hintName.trim().toLowerCase();
    final exact = pool.where((f) => f.name.toLowerCase() == needle);
    if (exact.isNotEmpty) return exact.first;
    final contains = pool.where((f) => f.name.toLowerCase().contains(
        needle.replaceAll(RegExp(r'\.[a-z0-9]{2,4}$'), '')));
    if (contains.isNotEmpty) {
      return contains.reduce((a, b) => a.length >= b.length ? a : b);
    }
  }

  if (season != null && episode != null) {
    for (final f in pool) {
      final m = _episodeTag.firstMatch(f.name);
      if (m == null) continue;
      final s = int.tryParse(m.group(1) ?? m.group(3) ?? '');
      final e = int.tryParse(m.group(2) ?? m.group(4) ?? '');
      if (s == season && e == episode) return f;
    }
  }

  return pool.reduce((a, b) => a.length >= b.length ? a : b);
}
