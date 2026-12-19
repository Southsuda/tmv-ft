// Live-stream diagnostic. Answers the question `IptvAliveChecker` cannot:
// when channels fail to open, is the stream dead, or is the client failing to
// reach it at all?
//
// `IptvAliveChecker.isAlive` collapses every failure mode into `false`, so a
// refused connection and a 404 look identical, and `validateStatus` is not
// used there. Here every fact is logged: status, content-type, byte count and
// the leading bytes.
//
// Run with `--dart-define=LIVE_PROBE=true`. Optionally
// `--dart-define=LIVE_PROBE_URLS=<url>[,<url>...]` to probe specific URLs,
// and `--dart-define=LIVE_PROBE_PORTALS=<n>` to additionally walk the first
// n persisted portals and probe a sample of their live streams.

import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/livetv/iptv_controller.dart';
import '../models/iptv/iptv_models.dart';
import '../services/iptv/iptv_network.dart';
import '../shared/logger.dart';

const bool kLiveProbe = bool.fromEnvironment('LIVE_PROBE');
const String _urlList = String.fromEnvironment('LIVE_PROBE_URLS');
const int _portalLimit = int.fromEnvironment('LIVE_PROBE_PORTALS', defaultValue: 0);

/// Streams probed per portal. Small on purpose: each probe is a real connection
/// to a shared host, and these panels count connections.
const int _streamsPerPortal = 6;

Future<void> runLiveProbe(ProviderContainer container) async {
  if (!kLiveProbe) return;
  WidgetsFlutterBinding.ensureInitialized();

  final dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 10),
    // Never throw on an HTTP error status: a 401/404 body is still evidence.
    validateStatus: (_) => true,
  ));

  var n = 0;

  final urls = _urlList
      .split(',')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();
  for (final u in urls) {
    await _probe(dio, n++, u);
  }

  if (_portalLimit > 0) {
    await _probePortals(container, dio);
  }

  log('LIVEPROBE [done]');
}

/// Minimal surface we need from the provider container, so this file does not
/// have to import Riverpod's container type just to read a list.
Future<void> _probePortals(
  ProviderContainer container,
  Dio dio,
) async {
  // Read portals the same way the UI does.
  final List<IptvPortal> portals;
  try {
    portals = container
        .read(iptvControllerProvider)
        .verified
        .map((v) => v.portal)
        .toList();
  } catch (e) {
    log('LIVEPROBE could not read portals: $e');
    return;
  }

  log('LIVEPROBE walking ${portals.length} portal(s), '
      'probing $_streamsPerPortal live streams each');

  final client = IptvClient();
  var anyOk = false;
  var didVariants = false;

  for (final portal in portals.take(_portalLimit)) {
    final streams = await client.streams(portal, IptvSection.live);
    log('LIVEPROBE portal ${portal.url} (${portal.username}) '
        'lists ${streams.length} live streams');

    // Spread the sample across the list; the head is often one provider's block.
    final stride = (streams.length / _streamsPerPortal).floor().clamp(1, 1 << 30);
    final sample = <IptvStream>[];
    for (var i = 0; i < streams.length && sample.length < _streamsPerPortal; i += stride) {
      sample.add(streams[i]);
    }

    var portalOk = 0;
    for (var si = 0; si < sample.length; si++) {
      final s = sample[si];
      final url = IptvClient.streamUrl(portal, s);
      if (url == null) continue;
      // On the first stream that exists, establish whether the 401 is
      // header-driven. Cheap: 4 requests, and it settles the diagnosis.
      if (si == 0 && !didVariants) {
        didVariants = true;
        await _probeHeaderVariants(dio, url);
      }
      if (await _probe(dio, -1, url, label: s.name)) portalOk++;
    }
    if (portalOk > 0) anyOk = true;
    log('LIVEPROBE portal ${portal.url} LIVE: '
        '$portalOk/${sample.length} playable');
  }

  // VOD and series use different delivery paths from live. If live is refused
  // with 401 but VOD serves, the portal is still worth keeping for Films.
  for (final portal in portals.take(_portalLimit)) {
    final vod = await client.streams(portal, IptvSection.vod);
    log('LIVEPROBE portal ${portal.url} lists ${vod.length} VOD streams');
    final stride = (vod.length / _streamsPerPortal).floor().clamp(1, 1 << 30);
    var ok = 0;
    var tried = 0;
    for (var i = 0; i < vod.length && tried < _streamsPerPortal; i += stride) {
      final url = IptvClient.streamUrl(portal, vod[i]);
      if (url == null) continue;
      tried++;
      if (await _probe(dio, -1, url, label: vod[i].name)) ok++;
    }
    log('LIVEPROBE portal ${portal.url} VOD: $ok/$tried playable');
  }

  log('LIVEPROBE VERDICT: ${anyOk ? 'AT LEAST ONE PORTAL PLAYS LIVE' : 'NO PORTAL PLAYED ANY SAMPLE LIVE STREAM'}');
}

/// Outcome of a bounded read against a stream URL.
class _Fetch {
  _Fetch({
    required this.status,
    required this.contentType,
    required this.bytes,
    this.transportError,
    this.cutShort = false,
  });

  /// 0 when the response headers never arrived.
  final int status;
  final String contentType;
  final List<int> bytes;
  final String? transportError;

  /// True when the read was stopped by us or by the deadline rather than by the
  /// server finishing. A live stream never finishes, so this is the *expected*
  /// outcome for a working channel.
  final bool cutShort;
}

/// Reads at most [maxBytes], or until [deadline], whichever comes first.
///
/// `dio.get` with `ResponseType.bytes` is wrong for live streams: when the
/// server ignores `Range` and sends 200 with an endless body, the future never
/// completes and a perfectly healthy channel is reported as a timeout. Reading
/// the response as a stream and cancelling at the cap avoids that.
Future<_Fetch> _fetchBounded(
  Dio dio,
  String url,
  Map<String, String> headers, {
  int maxBytes = 64 * 1024,
  Duration deadline = const Duration(seconds: 8),
}) async {
  final cancel = CancelToken();
  final out = Completer<_Fetch>();
  final buf = <int>[];
  var status = 0;
  var contentType = '';
  var finished = false;

  void complete(_Fetch f) {
    if (finished) return;
    finished = true;
    if (!out.isCompleted) out.complete(f);
  }

  final timer = Timer(deadline, () {
    cancel.cancel('probe deadline');
    complete(_Fetch(
      status: status,
      contentType: contentType,
      bytes: List<int>.from(buf),
      cutShort: true,
    ));
  });

  try {
    final res = await dio.get<ResponseBody>(
      url,
      cancelToken: cancel,
      options: Options(
        responseType: ResponseType.stream,
        headers: headers,
        receiveTimeout: deadline,
      ),
    );
    status = res.statusCode ?? 0;
    contentType = res.headers.value('content-type') ?? '';

    if (status != 200 && status != 206) {
      // Error bodies are short; drain them so the preview below is useful.
      final err = <int>[];
      await res.data!.stream
          .take(4096)
          .forEach((c) => err.addAll(c))
          .timeout(const Duration(seconds: 3), onTimeout: () => err);
      timer.cancel();
      complete(_Fetch(
          status: status, contentType: contentType, bytes: err, cutShort: true));
return await out.future;
    }

    res.data!.stream.listen(
      (chunk) {
        buf.addAll(chunk);
        if (buf.length >= maxBytes) {
          timer.cancel();
          cancel.cancel('byte cap reached');
          complete(_Fetch(
            status: status,
            contentType: contentType,
            bytes: List<int>.from(buf),
            cutShort: true,
          ));
        }
      },
      onDone: () {
        timer.cancel();
        complete(_Fetch(
            status: status, contentType: contentType, bytes: List<int>.from(buf)));
      },
      onError: (Object e) {
        timer.cancel();
        complete(_Fetch(
          status: status,
          contentType: contentType,
          bytes: List<int>.from(buf),
          transportError: '$e',
          cutShort: true,
        ));
      },
      cancelOnError: true,
    );
  } catch (e) {
    timer.cancel();
    complete(_Fetch(
      status: status,
      contentType: contentType,
      bytes: List<int>.from(buf),
      transportError: '${e.runtimeType}: $e',
      cutShort: true,
    ));
  }

  return out.future;
}

/// Returns true when the probe found something that looks like real video.
Future<bool> _probe(Dio dio, int i, String url, {String? label}) async {
  final tag = i < 0 ? '  ' : '[$i]';
  final name = label == null ? '' : ' "$label"';
  log('LIVEPROBE $tag GET$name $url');

  final f = await _fetchBounded(dio, url, const {
    'User-Agent': kIptvUserAgent,
    'Accept': '*/*',
    'Range': 'bytes=0-65535',
  });

  final cut = f.cutShort ? ' (read capped)' : '';
  log('LIVEPROBE $tag status=${f.status} type=${f.contentType} '
      'got=${f.bytes.length}B$cut'
      '${f.transportError == null ? '' : ' err=${f.transportError}'}');

  if (f.status == 401 || f.status == 403) {
    log('LIVEPROBE $tag VERDICT: server rejected our credentials '
        '(${f.status}) - source-side, not a client bug');
    return false;
  }
  if (f.status >= 200 && f.status < 300 && f.bytes.isNotEmpty) {
    final stream = IptvAliveChecker.looksLikeStream(f.bytes, url: url);
    final head =
        f.bytes.take(16).map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
    log('LIVEPROBE $tag first bytes: $head');
    log('LIVEPROBE $tag VERDICT: '
        '${stream ? 'REAL STREAM - bytes are flowing, libmpv should play this' : 'video-ish but unrecognised container'}');
    return stream;
  }
  if (f.transportError != null) {
    log('LIVEPROBE $tag VERDICT: transport failure, no status - '
        '${f.transportError}');
    return false;
  }
  if (f.status >= 200 && f.status < 300) {
    log('LIVEPROBE $tag VERDICT: ${f.status} but zero bytes - dead channel');
    return false;
  }
  if (f.bytes.isNotEmpty) {
    final preview = String.fromCharCodes(
        f.bytes.take(120).map((b) => b > 31 && b < 127 ? b : 0x2E));
    log('LIVEPROBE $tag VERDICT: not video (${f.status} ${f.contentType}). '
        'body="$preview"');
    return false;
  }
  log('LIVEPROBE $tag VERDICT: HTTP ${f.status} - stream refused');
  return false;
}

/// Some panels gate stream delivery on the request shape rather than the
/// credentials, so try the plausible shapes before blaming the source.
Future<void> _probeHeaderVariants(Dio dio, String url) async {
  final variants = <String, Map<String, String>>{
    'vlc-ua + range': {
      'User-Agent': kIptvUserAgent,
      'Accept': '*/*',
      'Range': 'bytes=0-65535',
    },
    'no user-agent': {'Accept': '*/*'},
    'browser-ua': {
      'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
          '(KHTML, like Gecko) Chrome/120 Safari/537.36',
      'Accept': '*/*',
      'Referer': '${Uri.parse(url).origin}/',
    },
  };

  log('LIVEPROBE header-variant probe on $url');
  for (final e in variants.entries) {
    final f = await _fetchBounded(dio, url, e.value,
        deadline: const Duration(seconds: 6));
    log('LIVEPROBE variant "${e.key}" -> status=${f.status} '
        'type=${f.contentType} got=${f.bytes.length}B'
        '${f.transportError == null ? '' : ' err=${f.transportError}'}');
  }
}