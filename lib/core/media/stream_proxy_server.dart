/// Local loopback proxy for streaming to external media players (VLC, Just Player, Nova).
///
/// External players launch via Android ACTION_VIEW intents and do not forward
/// custom HTTP request headers (like User-Agent and Referer). Because scraped stream
/// CDNs (VidAPI, PlayTorrio, Debrid, Rive) strictly reject requests without a browser
/// User-Agent (returning HTTP 403 Forbidden), external players fail and close immediately.
///
/// This proxy runs locally on 127.0.0.1 and injects the required headers on every
/// upstream segment and chunk request, forwarding HTTP Range headers so seeking
/// works seamlessly.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../shared/logger.dart';
import 'player_surface.dart' show kNativePlayerUserAgent;

class StreamProxyServer {
  static StreamProxyServer? _instance;
  static StreamProxyServer get instance => _instance ??= StreamProxyServer._();
  StreamProxyServer._();

  HttpServer? _server;
  final HttpClient _httpClient = HttpClient()
    ..connectionTimeout = const Duration(seconds: 12)
    ..autoUncompress = false // CRITICAL: preserve raw binary streams and accurate byte lengths
    ..badCertificateCallback = ((cert, host, port) => true);

  String? _currentTargetUrl;
  Map<String, String> _currentHeaders = {};

  /// Start the loopback server if not running and return a proxied URL for [streamUrl].
  Future<String> getProxiedUrl(
    String streamUrl, {
    Map<String, String>? headers,
    bool? forceHls,
  }) async {
    _currentTargetUrl = streamUrl;
    _currentHeaders = {
      'User-Agent': kNativePlayerUserAgent,
      'Accept': '*/*',
      ...?headers,
    };

    if (_server == null) {
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      _server!.listen(_handleRequest, onError: (e) => log('StreamProxyServer error: $e'));
      log('StreamProxyServer started on port ${_server!.port}');
    }

    final port = _server!.port;
    final isHls =
        forceHls ?? (streamUrl.contains('.m3u8') || streamUrl.contains('/hls'));

    if (isHls) {
      return 'http://127.0.0.1:$port/playlist.m3u8?target=${Uri.encodeComponent(streamUrl)}';
    } else {
      final ext = streamUrl.contains('.mkv') ? 'video.mkv' : 'video.mp4';
      return 'http://127.0.0.1:$port/$ext?target=${Uri.encodeComponent(streamUrl)}';
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      if (request.method == 'OPTIONS') {
        request.response.statusCode = HttpStatus.noContent;
        request.response.headers.set('Access-Control-Allow-Origin', '*');
        request.response.headers.set('Access-Control-Allow-Headers', '*');
        request.response.headers.set('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS');
        await request.response.close();
        return;
      }

      final path = request.uri.path;
      final targetParam = request.uri.queryParameters['target'];
      final target = targetParam != null && targetParam.isNotEmpty
          ? targetParam
          : _currentTargetUrl;

      if (target == null || target.isEmpty) {
        request.response.statusCode = HttpStatus.badRequest;
        await request.response.close();
        return;
      }

      if (path == '/playlist.m3u8' ||
          path == '/hls_sub' ||
          path == '/hls_sub.m3u8') {
        await _handleHlsPlaylist(request, target);
      } else if (path == '/hls_seg' || path == '/hls_seg.ts') {
        await _handleDirectStream(request, target, isHlsSegment: true);
      } else {
        // Direct stream (/video.mp4, /video.mkv, etc.)
        await _handleDirectStream(request, target, isHlsSegment: false);
      }
    } catch (e) {
      log('StreamProxyServer handle error: $e');
      try {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } catch (_) {}
    }
  }

  /// Follows HTTP redirects manually so that custom headers (User-Agent, Referer, Origin, Range)
  /// are re-injected on every single hop rather than stripped by Dart's default cross-authority security.
  Future<({HttpClientResponse response, Uri finalUri})> _fetchWithRedirects(
    String initialUrl, {
    String? range,
    int maxHops = 6,
  }) async {
    var currentUrl = initialUrl;
    for (var hop = 0; hop < maxHops; hop++) {
      final uri = Uri.parse(currentUrl).removeFragment();
      final req = await _httpClient.getUrl(uri);
      req.followRedirects = false; // Handle redirects manually
      _applyHeaders(req, currentUrl);

      if (range != null && range.isNotEmpty) {
        req.headers.set('Range', range);
      }

      final res = await req.close();
      if (res.isRedirect) {
        final location = res.headers.value(HttpHeaders.locationHeader);
        if (location != null && location.isNotEmpty) {
          final nextUri = uri.resolve(location);
          currentUrl = nextUri.toString();
          await res.drain<void>();
          continue;
        }
      }
      return (response: res, finalUri: uri);
    }

    final uri = Uri.parse(currentUrl).removeFragment();
    final req = await _httpClient.getUrl(uri);
    _applyHeaders(req, currentUrl);
    if (range != null && range.isNotEmpty) {
      req.headers.set('Range', range);
    }
    final res = await req.close();
    return (response: res, finalUri: uri);
  }

  /// Rewrite HLS playlists so that nested playlists and media segments route through the proxy.
  /// Crucially uses the final redirected URI as the base URI so relative segment paths resolve correctly.
  Future<void> _handleHlsPlaylist(HttpRequest request, String playlistUrl) async {
    final fetched = await _fetchWithRedirects(playlistUrl);
    final upstreamRes = fetched.response;
    final baseUri = fetched.finalUri;

    if (upstreamRes.statusCode != HttpStatus.ok) {
      request.response.statusCode = upstreamRes.statusCode;
      await upstreamRes.drain<void>();
      await request.response.close();
      return;
    }

    final bodyBytes = await upstreamRes.fold<List<int>>([], (acc, chunk) => acc..addAll(chunk));
    final String body;
    if (bodyBytes.length >= 2 && bodyBytes[0] == 0x1f && bodyBytes[1] == 0x8b) {
      body = utf8.decode(gzip.decode(bodyBytes));
    } else {
      body = utf8.decode(bodyBytes, allowMalformed: true);
    }

    final port = _server?.port ?? 8080;
    final lines = const LineSplitter().convert(body);
    final rewritten = <String>[];
    var prevWasStreamInf = false;

    for (final line in lines) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        rewritten.add('');
        continue;
      }
      if (trimmed.startsWith('#')) {
        // Tag line - if it has URI="..." in it (like subtitle, audio renditions, or encryption keys)
        if (trimmed.contains('URI="')) {
          final isSubTag =
              trimmed.startsWith('#EXT-X-MEDIA') ||
              trimmed.startsWith('#EXT-X-I-FRAME-STREAM-INF');
          final rewrittenTag = trimmed.replaceAllMapped(
            RegExp(r'URI="([^"]+)"'),
            (match) {
              final uriStr = match.group(1)!;
              final abs = baseUri.resolve(uriStr).toString();
              final isPlaylist = abs.contains('.m3u8') || isSubTag;
              final proxyPath = isPlaylist ? '/hls_sub.m3u8' : '/hls_seg.ts';
              return 'URI="http://127.0.0.1:$port$proxyPath?target=${Uri.encodeComponent(abs)}"';
            },
          );
          rewritten.add(rewrittenTag);
        } else {
          rewritten.add(trimmed);
        }
        prevWasStreamInf = trimmed.startsWith('#EXT-X-STREAM-INF');
      } else {
        // Media segment or nested playlist URL
        final abs = baseUri.resolve(trimmed).toString();
        final isPlaylist = prevWasStreamInf || abs.contains('.m3u8');
        final proxyPath = isPlaylist ? '/hls_sub.m3u8' : '/hls_seg.ts';
        rewritten.add('http://127.0.0.1:$port$proxyPath?target=${Uri.encodeComponent(abs)}');
        prevWasStreamInf = false;
      }
    }

    final output = rewritten.join('\n');
    request.response.statusCode = HttpStatus.ok;
    request.response.headers.set('Content-Type', 'application/vnd.apple.mpegurl');
    request.response.headers.set('Cache-Control', 'no-store');
    request.response.headers.set('Access-Control-Allow-Origin', '*');
    request.response.write(output);
    await request.response.close();
  }

  /// Pipe direct streams and HLS segments, forwarding Range headers for fast seeking.
  Future<void> _handleDirectStream(
    HttpRequest request,
    String streamUrl, {
    required bool isHlsSegment,
  }) async {
    final clientRange = request.headers.value('range');
    final fetched = await _fetchWithRedirects(streamUrl, range: clientRange);
    final upstreamRes = fetched.response;

    request.response.statusCode = upstreamRes.statusCode;

    // Deduce or forward content-type
    var contentType = upstreamRes.headers.value('content-type');
    final ctLower = (contentType ?? '').toLowerCase();
    final isDisguisedOrGeneric =
        contentType == null ||
        contentType.isEmpty ||
        ctLower.contains('application/octet-stream') ||
        ctLower.startsWith('image/') ||
        ctLower.startsWith('text/');
    if (isDisguisedOrGeneric) {
      if (isHlsSegment) {
        if (streamUrl.contains('.m4s') || streamUrl.contains('.mp4')) {
          contentType = 'video/mp4';
        } else if (streamUrl.contains('.aac')) {
          contentType = 'audio/aac';
        } else {
          contentType = 'video/mp2t';
        }
      } else {
        contentType = streamUrl.contains('.mkv') ? 'video/x-matroska' : 'video/mp4';
      }
    }

    request.response.headers.set('Content-Type', contentType);

    final contentLength = upstreamRes.headers.value('content-length');
    if (contentLength != null) {
      request.response.headers.set('Content-Length', contentLength);
    }

    final contentRange = upstreamRes.headers.value('content-range');
    if (contentRange != null) {
      request.response.headers.set('Content-Range', contentRange);
    }

    request.response.headers.set('Accept-Ranges', 'bytes');
    request.response.headers.set('Access-Control-Allow-Origin', '*');

    try {
      await request.response.addStream(upstreamRes);
      await request.response.close();
    } catch (_) {
      // Normal when external player seeks or closes the socket
    }
  }

  void _applyHeaders(HttpClientRequest clientReq, String streamUrl) {
    _currentHeaders.forEach((k, v) {
      clientReq.headers.set(k, v);
    });

    // Derive Referer if absent
    if (!_currentHeaders.containsKey('Referer') && !_currentHeaders.containsKey('referer')) {
      final parsed = Uri.tryParse(streamUrl);
      if (parsed != null && parsed.host.isNotEmpty) {
        clientReq.headers.set('Referer', '${parsed.scheme}://${parsed.host}/');
      }
    }
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }
}
