/// Plays streamed.pk (`embed.st`) feeds in the native player.
///
/// Why this exists
/// ---------------
/// The embed's own player is dead: it loads clappr + a WASM "lock", never
/// attaches a source, and paints `Remove sandbox attributes on the iframe tag`
/// over the video area. That text is their catch-all, not a fact.
///
/// What the chain really looks like (verified byte by byte):
///
///  1. `POST https://embed.st/fetch` (protobuf `admin / <id> / <n>`) →
///     encrypted blob the page turns into
///     `https://lbNN.strmd.st/secure/<t>/rtmp/stream/<ch>/<n>/playlist.m3u8`.
///  2. That host fingerprints the TLS client: curl/Node/libavformat get **403**,
///     the page gets **200**. So a browser must mint and re-read the playlist;
///     nothing else can.
///  3. The playlist's segments live on `p16-common-sign.tiktokcdn.com` and are
///     served as `image/webp` — a decoy 13-byte `VP8L` chunk plus an `EXIF`
///     chunk that is the real payload: **MPEG-TS, H.264 + AAC**
///     (`ffprobe` reads 1280×720 h264 + aac straight out of the chunk).
///
/// So: a hidden WebView keeps the minted variant playlist flowing in, this proxy
/// unwraps each segment back to TS, and mpv plays a local HLS playlist. Ads are
/// gone with the page (the DOM is wiped before takeover), so the ad shield has
/// nothing left to fight after the mint phase.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../shared/logger.dart';

/// One segment of the minted playlist.
class _Seg {
  _Seg(this.url, this.bytes);
  final String url;
  Uint8List? bytes;
}

class StreamedProxy {
  StreamedProxy({this.userAgent = _kUa});

  static const String _kUa =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  final String userAgent;

  HttpServer? _server;
  Uri? _local;
  final List<_Seg> _segs = <_Seg>[];
  final Map<int, _Seg> _byId = <int, _Seg>{};
  int _mediaSequence = 0;
  double _targetDuration = 6.0;
  bool _disposed = false;

  Uri? get localUri => _local;

  /// Fixed by the caller (usually `0`) so the WebView can post to
  /// `http://127.0.0.1:<port>/variant` if it ever wants to.
  Future<Uri> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _local = Uri.parse('http://127.0.0.1:${server.port}/live.m3u8');
    server.listen(_handle, onError: (Object e) => log('streamed proxy: $e'));
    log('streamed proxy: listening on $_local');
    return _local!;
  }

  Future<void> stop() async {
    if (_disposed) return;
    _disposed = true;
    await _server?.close(force: true);
    _server = null;
    _local = null;
  }

  /// Feed a freshly minted variant playlist (the page re-reads it every few
  /// seconds because the segment URLs are short-lived).
  void onVariant(String baseUrl, String body) {
    if (!body.contains('#EXTM3U')) return;
    double target = _targetDuration;
    var sequence = _mediaSequence;
    final fresh = <_Seg>[];
    for (final raw in const LineSplitter().convert(body)) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line.startsWith('#EXT-X-TARGETDURATION:')) {
        target = double.tryParse(line.split(':').last) ?? target;
      } else if (line.startsWith('#EXT-X-MEDIA-SEQUENCE:')) {
        sequence = int.tryParse(line.split(':').last) ?? sequence;
      } else if (!line.startsWith('#')) {
        final abs = Uri.tryParse(line)?.hasScheme == true
            ? line
            : Uri.parse(baseUrl).resolve(line).toString();
        fresh.add(_Seg(abs, null));
      }
    }
    if (fresh.isEmpty) return;
    _targetDuration = target;
    _mediaSequence = sequence;
    // Keep recently seen URLs so ids stay stable between refreshes; new ones are
    // appended in playlist order.
    final known = {for (final s in _segs) s.url: s};
    final merged = <_Seg>[];
    for (final s in fresh) {
      final existing = known.remove(s.url);
      merged.add(existing ?? s);
    }
    _segs
      ..clear()
      ..addAll(merged);
    _byId
      ..clear();
    for (var i = 0; i < _segs.length; i++) {
      _byId[i] = _segs[i];
    }
    log('streamed proxy: variant ${_segs.length} seg(s) base='
        '${Uri.parse(baseUrl).host}');
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    try {
      if (path == '/live.m3u8') {
        await _servePlaylist(request);
      } else if (path.startsWith('/seg/')) {
        await _serveSegment(request, int.tryParse(path.substring(5)) ?? -1);
      } else {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }
    } catch (e) {
      log('streamed proxy: handler $path failed: $e');
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _servePlaylist(HttpRequest request) async {
    if (_segs.isEmpty) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    final out = StringBuffer()
      ..writeln('#EXTM3U')
      ..writeln('#EXT-X-VERSION:3')
      ..writeln('#EXT-X-TARGETDURATION:${_targetDuration.round()}')
      ..writeln('#EXT-X-MEDIA-SEQUENCE:$_mediaSequence');
    for (final entry in _byId.entries) {
      out
        ..writeln('#EXTINF:${_targetDuration.toStringAsFixed(1)},')
        ..writeln('/seg/${entry.key}');
    }
    request.response.headers.contentType =
        ContentType('application', 'vnd.apple.mpegurl');
    request.response.write(out.toString());
    await request.response.close();
  }

  Future<void> _serveSegment(HttpRequest request, int id) async {
    final seg = _byId[id];
    if (seg == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    var bytes = seg.bytes;
    if (bytes == null) {
      bytes = await _fetchTs(seg.url);
      if (bytes == null) {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
        return;
      }
      seg.bytes = bytes;
    }
    request.response.headers.contentType = ContentType('video', 'mp2t');
    request.response.headers.contentLength = bytes.length;
    request.response.add(bytes);
    await request.response.close();
  }

  /// Fetch one disguised segment and return the TS payload inside it.
  Future<Uint8List?> _fetchTs(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set('User-Agent', userAgent);
      req.headers.set('Referer', 'https://embed.st/');
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) {
        log('streamed proxy: segment ${res.statusCode} ${Uri.parse(url).host}');
        return null;
      }
      final raw = await res
          .fold<BytesBuilder>(BytesBuilder(copy: false), (b, c) => b..add(c))
          .timeout(const Duration(seconds: 30));
      final data = raw.takeBytes();
      return unwrapTs(data) ?? data;
    } catch (e) {
      log('streamed proxy: segment fetch failed: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }
}

/// Strip the RIFF/WEBP decoy and return the MPEG-TS payload.
///
/// Their segments are `RIFF….WEBP` with a 13-byte `VP8L` chunk and an `EXIF`
/// chunk that holds the real transport stream. Returns null when the input is
/// not such a wrapper (a plain `.ts` passes through untouched).
Uint8List? unwrapTs(Uint8List data) {
  if (data.length < 20) return null;
  if (String.fromCharCodes(data.sublist(0, 4)) != 'RIFF') return null;
  if (String.fromCharCodes(data.sublist(8, 12)) != 'WEBP') return null;
  var off = 12;
  final view = ByteData.sublistView(data);
  while (off + 8 <= data.length) {
    final id = String.fromCharCodes(data.sublist(off, off + 4));
    final size = view.getUint32(off + 4, Endian.little);
    final start = off + 8;
    if (size <= 0 || start + size > data.length) return null;
    if (id == 'EXIF' || id == 'TS  ' || id == 'VIDE') {
      var payload = data.sublist(start, start + size);
      // Some encoders prefix EXIF with "Exif\0\0"; TS starts at 0x47.
      if (payload.length > 6 &&
          payload[0] == 0x45 && // 'E'
          payload[1] == 0x78 && // 'x'
          payload[2] == 0x69 && // 'i'
          payload[3] == 0x66) {
        payload = payload.sublist(6);
      }
      if (payload.isNotEmpty && payload[0] == 0x47) return payload;
      return payload;
    }
    off = start + size + (size & 1);
  }
  return null;
}
