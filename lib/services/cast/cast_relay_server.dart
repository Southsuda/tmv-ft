import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../shared/logger.dart';
import '../../core/media/subtitle_parser.dart';

/// Lightweight LAN HTTP server used when casting:
/// 1. Local downloaded files (`localFilePath`) with `Range` / 206 support so
///    Chromecast and DLNA TVs can stream & seek files stored on the phone.
/// 2. Protected remote streams that require custom headers (`Referer`,
///    `User-Agent`, `Origin`, `Cookie`), relaying segments & rewriting `.m3u8`
///    playlists to route through this server.
/// 3. Active WebVTT subtitle tracks converted from parsed [SubtitleCue]s.
class CastRelayServer {
  HttpServer? _server;
  String? _lanIp;
  HttpClient? _client;

  String? _localFilePath;
  String? _remoteUrl;
  Map<String, String> _remoteHeaders = const {};
  String? _vttContent;

  bool get isRunning => _server != null;
  int? get port => _server?.port;
  String? get lanIp => _lanIp;

  /// Starts (or reuses) the LAN HTTP server and returns the castable URLs for
  /// [sourceUrl] / [localFilePath] and optional [subtitleCues].
  ///
  /// Public HTTP/HTTPS URLs without custom headers are returned directly
  /// without proxying unless [forceProxy] is true.
  Future<({String mediaUrl, String? subtitleUrl, String contentType})> prepare({
    required String sourceUrl,
    String? localFilePath,
    Map<String, String> headers = const {},
    List<SubtitleCue> subtitleCues = const [],
    bool forceProxy = false,
  }) async {
    await _ensureStarted();
    final ip = _lanIp;
    final p = _server?.port;
    if (ip == null || p == null) {
      throw StateError('No Wi-Fi / LAN IPv4 address available for casting');
    }

    _vttContent = subtitleCues.isNotEmpty ? cuesToWebVtt(subtitleCues) : null;
    final subUrl = _vttContent != null ? 'http://$ip:$p/subs.vtt' : null;

    final isLocal = localFilePath != null && localFilePath.isNotEmpty;
    if (isLocal) {
      _localFilePath = localFilePath;
      _remoteUrl = null;
      _remoteHeaders = const {};
      final ext = _extensionOf(localFilePath);
      return (
        mediaUrl: 'http://$ip:$p/media$ext',
        subtitleUrl: subUrl,
        contentType: _mimeForExt(ext),
      );
    }

    final needsProxy = forceProxy || headers.isNotEmpty || sourceUrl.startsWith('file://');
    if (!needsProxy) {
      _localFilePath = null;
      _remoteUrl = null;
      _remoteHeaders = const {};
      return (
        mediaUrl: sourceUrl,
        subtitleUrl: subUrl,
        contentType: _mimeForUrl(sourceUrl),
      );
    }

    if (sourceUrl.startsWith('file://')) {
      final path = Uri.parse(sourceUrl).toFilePath();
      _localFilePath = path;
      _remoteUrl = null;
      _remoteHeaders = const {};
      final ext = _extensionOf(path);
      return (
        mediaUrl: 'http://$ip:$p/media$ext',
        subtitleUrl: subUrl,
        contentType: _mimeForExt(ext),
      );
    }

    _localFilePath = null;
    _remoteUrl = sourceUrl;
    _remoteHeaders = Map<String, String>.from(headers);
    final isHls = sourceUrl.toLowerCase().contains('.m3u8');
    final endpoint = isHls ? '/stream.m3u8' : '/stream';
    return (
      mediaUrl: 'http://$ip:$p$endpoint',
      subtitleUrl: subUrl,
      contentType: _mimeForUrl(sourceUrl),
    );
  }

  Future<void> _ensureStarted() async {
    _lanIp ??= await findLanIpv4();
    if (_server != null) return;
    _client ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 12)
      ..autoUncompress = false;
    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0, shared: true);
    _server!.listen(_handleRequest, onError: (e) {
      log('cast relay: server error: $e');
    });
    log('cast relay: listening on ${_lanIp ?? '0.0.0.0'}:${_server!.port}');
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final res = req.response;
    res.headers.set('Access-Control-Allow-Origin', '*');
    res.headers.set('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS');
    res.headers.set('Access-Control-Allow-Headers', 'Range, Content-Type');

    if (req.method == 'OPTIONS') {
      res.statusCode = HttpStatus.noContent;
      await res.close();
      return;
    }

    try {
      final path = req.uri.path;
      if (path == '/subs.vtt') {
        final vtt = _vttContent;
        if (vtt == null) {
          res.statusCode = HttpStatus.notFound;
          await res.close();
          return;
        }
        res.statusCode = HttpStatus.ok;
        res.headers.contentType = ContentType('text', 'vtt', charset: 'utf-8');
        res.write(vtt);
        await res.close();
        return;
      }

      if (path.startsWith('/media') && _localFilePath != null) {
        await _serveLocalFile(req, _localFilePath!);
        return;
      }

      if (path == '/proxy') {
        final target = req.uri.queryParameters['url'];
        if (target == null || target.isEmpty) {
          res.statusCode = HttpStatus.badRequest;
          await res.close();
          return;
        }
        await _proxyRemote(req, target);
        return;
      }

      if ((path == '/stream' || path == '/stream.m3u8') && _remoteUrl != null) {
        await _proxyRemote(req, _remoteUrl!);
        return;
      }

      res.statusCode = HttpStatus.notFound;
      await res.close();
    } catch (e) {
      log('cast relay: request ${req.uri} failed: $e');
      try {
        res.statusCode = HttpStatus.internalServerError;
        await res.close();
      } catch (_) {}
    }
  }

  Future<void> _serveLocalFile(HttpRequest req, String filePath) async {
    final res = req.response;
    final file = File(filePath);
    if (!await file.exists()) {
      res.statusCode = HttpStatus.notFound;
      await res.close();
      return;
    }
    final total = await file.length();
    final mime = _mimeForExt(_extensionOf(filePath));
    res.headers.set('Content-Type', mime);
    res.headers.set('Accept-Ranges', 'bytes');

    final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
    int start = 0;
    int end = total - 1;
    var isPartial = false;

    if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
      final spec = rangeHeader.substring(6).split(',').first.trim();
      final parts = spec.split('-');
      if (parts.length == 2) {
        if (parts[0].isNotEmpty) {
          start = int.tryParse(parts[0]) ?? 0;
          end = parts[1].isNotEmpty ? (int.tryParse(parts[1]) ?? total - 1) : total - 1;
        } else if (parts[1].isNotEmpty) {
          final suffix = int.tryParse(parts[1]) ?? 0;
          start = (total - suffix).clamp(0, total - 1);
          end = total - 1;
        }
        isPartial = true;
      }
    }

    if (start >= total || start > end) {
      res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      res.headers.set('Content-Range', 'bytes */$total');
      await res.close();
      return;
    }

    end = end.clamp(start, total - 1);
    final length = end - start + 1;
    res.statusCode = isPartial ? HttpStatus.partialContent : HttpStatus.ok;
    if (isPartial) {
      res.headers.set('Content-Range', 'bytes $start-$end/$total');
    }
    res.headers.contentLength = length;

    if (req.method == 'HEAD') {
      await res.close();
      return;
    }

    await res.addStream(file.openRead(start, end + 1));
    await res.close();
  }

  Future<void> _proxyRemote(HttpRequest req, String targetUrl) async {
    final res = req.response;
    final client = _client!;
    final uri = Uri.parse(targetUrl);
    final upstreamReq = await client.openUrl(req.method == 'HEAD' ? 'HEAD' : 'GET', uri);
    _remoteHeaders.forEach((k, v) {
      upstreamReq.headers.set(k, v);
    });
    final range = req.headers.value(HttpHeaders.rangeHeader);
    if (range != null) {
      upstreamReq.headers.set(HttpHeaders.rangeHeader, range);
    }

    final upstreamRes = await upstreamReq.close();
    final contentType = upstreamRes.headers.contentType?.toString() ?? _mimeForUrl(targetUrl);
    final isPlaylist = targetUrl.toLowerCase().contains('.m3u8') ||
        contentType.toLowerCase().contains('mpegurl');

    if (isPlaylist && req.method != 'HEAD') {
      final rawBytes = await upstreamRes.fold<List<int>>([], (acc, d) => acc..addAll(d));
      final body = utf8.decode(rawBytes, allowMalformed: true);
      final rewritten = rewriteHlsPlaylist(
        body,
        baseUri: uri,
        proxyBase: 'http://${_lanIp!}:${_server!.port}/proxy',
      );
      final outBytes = utf8.encode(rewritten);
      res.statusCode = upstreamRes.statusCode;
      res.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
      res.headers.contentLength = outBytes.length;
      res.add(outBytes);
      await res.close();
      return;
    }

    res.statusCode = upstreamRes.statusCode;
    res.headers.set('Content-Type', contentType);
    final acceptRanges = upstreamRes.headers.value('accept-ranges');
    if (acceptRanges != null) res.headers.set('Accept-Ranges', acceptRanges);
    final contentRange = upstreamRes.headers.value('content-range');
    if (contentRange != null) res.headers.set('Content-Range', contentRange);
    if (upstreamRes.contentLength >= 0) {
      res.headers.contentLength = upstreamRes.contentLength;
    }

    if (req.method == 'HEAD') {
      await upstreamRes.drain<void>();
      await res.close();
      return;
    }

    await res.addStream(upstreamRes);
    await res.close();
  }

  Future<void> dispose() async {
    await _server?.close(force: true);
    _server = null;
    _client?.close(force: true);
    _client = null;
    _localFilePath = null;
    _remoteUrl = null;
    _vttContent = null;
  }

  /// Rewrites relative/absolute segment and sub-playlist URIs in an HLS
  /// manifest so every fetch passes through the LAN relay with headers intact.
  static String rewriteHlsPlaylist(
    String playlist, {
    required Uri baseUri,
    required String proxyBase,
  }) {
    final lines = const LineSplitter().convert(playlist);
    final out = StringBuffer();
    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        out.writeln(line);
        continue;
      }
      if (trimmed.startsWith('#')) {
        // Rewrite URI="..." attributes inside #EXT-X-KEY / #EXT-X-MAP / #EXT-X-MEDIA
        final updated = line.replaceAllMapped(
          RegExp(r'URI="([^"]+)"'),
          (m) {
            final resolved = baseUri.resolve(m.group(1)!).toString();
            return 'URI="$proxyBase?url=${Uri.encodeQueryComponent(resolved)}"';
          },
        );
        out.writeln(updated);
      } else {
        final resolved = baseUri.resolve(trimmed).toString();
        out.writeln('$proxyBase?url=${Uri.encodeQueryComponent(resolved)}');
      }
    }
    return out.toString();
  }

  /// Converts parsed [SubtitleCue]s into a standard WebVTT string.
  static String cuesToWebVtt(List<SubtitleCue> cues) {
    final buf = StringBuffer('WEBVTT\n\n');
    for (var i = 0; i < cues.length; i++) {
      final c = cues[i];
      buf.writeln('${_formatVttTime(c.startMs)} --> ${_formatVttTime(c.endMs)}');
      buf.writeln(c.text);
      buf.writeln();
    }
    return buf.toString();
  }

  static String _formatVttTime(int ms) {
    final clamped = ms < 0 ? 0 : ms;
    final h = clamped ~/ 3600000;
    final m = (clamped % 3600000) ~/ 60000;
    final s = (clamped % 60000) ~/ 1000;
    final rem = clamped % 1000;
    return '${h.toString().padLeft(2, '0')}:'
        '${m.toString().padLeft(2, '0')}:'
        '${s.toString().padLeft(2, '0')}.'
        '${rem.toString().padLeft(3, '0')}';
  }

  /// Picks the device's active non-loopback IPv4 address on Wi-Fi / Ethernet.
  static Future<String?> findLanIpv4() async {
    try {
      final ifaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      String? fallback;
      for (final iface in ifaces) {
        final name = iface.name.toLowerCase();
        for (final addr in iface.addresses) {
          if (addr.isLoopback) continue;
          if (name.contains('wlan') || name.contains('eth') || name.contains('en')) {
            return addr.address;
          }
          fallback ??= addr.address;
        }
      }
      return fallback;
    } catch (_) {
      return null;
    }
  }

  static String _extensionOf(String path) {
    final dot = path.lastIndexOf('.');
    if (dot < 0 || dot == path.length - 1) return '.mp4';
    return path.substring(dot).toLowerCase();
  }

  static String _mimeForExt(String ext) => switch (ext.toLowerCase()) {
        '.mkv' => 'video/x-matroska',
        '.webm' => 'video/webm',
        '.m3u8' => 'application/x-mpegURL',
        '.mpd' => 'application/dash+xml',
        '.ts' => 'video/mp2t',
        _ => 'video/mp4',
      };

  static String _mimeForUrl(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('.m3u8')) return 'application/x-mpegURL';
    if (lower.contains('.mpd')) return 'application/dash+xml';
    if (lower.contains('.mkv')) return 'video/x-matroska';
    if (lower.contains('.webm')) return 'video/webm';
    return 'video/mp4';
  }
}
