/// Xtream-Codes `player_api.php` client, portal verifier, and live-stream
/// health checker.
///
/// All three talk straight to the portal — no proxy. That is the main structural
/// difference from the browser tool, which had to route every request through a
/// public CORS proxy because a page cannot reach a third-party host directly.
/// Moving this into Dart deleted ~120 lines of proxy racing and circuit
/// breakers, and with it the "Reddit blocked us via the proxy" failure mode.
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../models/iptv/iptv_models.dart';
import '../../shared/logger.dart';

/// VLC's UA. Xtream panels commonly serve different catalogues based on it, and
/// this is what a real client sends.
const String kIptvUserAgent = 'VLC/3.0.20 LibVLC/3.0.20';

class IptvClient {
  IptvClient({Dio? dio, IptvAliveChecker? checker})
      : _dio = dio ?? _defaultDio(),
        _checker = checker ?? IptvAliveChecker(dio: dio);

  final Dio _dio;
  final IptvAliveChecker _checker;

  static Dio _defaultDio() => Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 20),
        validateStatus: (_) => true,
      ));

  static String _enc(String s) => Uri.encodeQueryComponent(s);

  Future<String?> _get(String url, {Duration? timeout}) async {
    try {
      final res = await _dio.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: const {
            'User-Agent': kIptvUserAgent,
            'Accept': 'application/json,*/*',
          },
        ),
      ).timeout(timeout ?? const Duration(seconds: 10));
      final status = res.statusCode ?? 0;
      if (status < 200 || status >= 300) return null;
      final body = res.data;
      if (body == null || body.trim().isEmpty) return null;
      return body;
    } catch (_) {
      return null;
    }
  }

  String _apiUrl(IptvPortal p, String query) =>
      '${p.url}/player_api.php?username=${_enc(p.username)}'
      '&password=${_enc(p.password)}$query';

  /// Authenticate. Returns the `user_info` block, or null when the portal is
  /// dead or the credentials are wrong.
  ///
  /// Xtream is inconsistent about how it signals success, so all three shapes
  /// count: `auth == 1`, `status == 'active'`, or a `user_info` key at all.
  Future<Map<String, dynamic>?> login(
    IptvPortal portal, {
    Duration timeout = const Duration(seconds: 6),
  }) async {
    final body = await _get(_apiUrl(portal, ''), timeout: timeout);
    if (body == null) return null;
    try {
      final root = jsonDecode(body);
      if (root is! Map<String, dynamic>) return null;
      final info = root['user_info'];
      final auth = info is Map ? auth2(info) : auth2(root);
      final ok = auth == '1' ||
          (root['user_info'] is Map) ||
          (root['status']?.toString().toLowerCase() == 'active');
      return ok ? (info is Map<String, dynamic> ? info : root) : null;
    } catch (_) {
      return null;
    }
  }

  static String auth2(Map<dynamic, dynamic> m) =>
      m['auth']?.toString() ?? m['status']?.toString().toLowerCase() ?? '';

  Future<VerifiedPortal?> verify(
    IptvPortal portal, {
    Duration timeout = const Duration(seconds: 6),
    bool checkPlayback = false,
  }) async {
    final info = await login(portal, timeout: timeout);
    if (info == null) return null;
    if (checkPlayback) {
      final playable = await checkPlayable(portal);
      if (!playable) return null;
    }
    final name = info['username']?.toString() ?? '';
    return VerifiedPortal(
      portal: portal,
      name: name.isEmpty ? portal.username : name,
      expiry: formatExpiry(info['exp_date']?.toString()),
      maxConnections: info['max_connections']?.toString() ?? '1',
      activeConnections: info['active_cons']?.toString() ?? '0',
    );
  }

  /// Check whether at least one stream can actually be fetched and decoded.
  /// Tests live streams first (sample of up to [sampleSize]), falling back to VOD.
  Future<bool> checkPlayable(
    IptvPortal portal, {
    int sampleSize = 2,
  }) async {
    try {
      final live = await streams(portal, IptvSection.live);
      if (live.isNotEmpty) {
        final step = (live.length / sampleSize).floor().clamp(1, 1 << 30);
        for (var i = 0; i < live.length && i < sampleSize * step; i += step) {
          final url = streamUrl(portal, live[i]);
          if (url != null && await _checker.isAlive(url)) return true;
        }
      }

      final vod = await streams(portal, IptvSection.vod);
      if (vod.isNotEmpty) {
        final step = (vod.length / sampleSize).floor().clamp(1, 1 << 30);
        for (var i = 0; i < vod.length && i < sampleSize * step; i += step) {
          final url = streamUrl(portal, vod[i]);
          if (url != null && await _checker.isAlive(url)) return true;
        }
      }
    } catch (_) {
      return false;
    }
    return false;
  }

  /// `exp_date` is either a unix timestamp in seconds, a human string, or absent
  /// (unlimited). All three have to render as something readable.
  static String formatExpiry(String? raw) {
    if (raw == null || raw.isEmpty) return 'Unlimited';
    final ts = int.tryParse(raw);
    if (ts == null) return raw;
    try {
      final d = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
      const months = [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
      ];
      return '${d.day.toString().padLeft(2, '0')} ${months[d.month - 1]} ${d.year}';
    } catch (_) {
      return raw;
    }
  }

  Future<List<IptvCategory>> categories(
      IptvPortal portal, IptvSection section) async {
    final action = switch (section) {
      IptvSection.live => 'get_live_categories',
      IptvSection.vod => 'get_vod_categories',
      IptvSection.series => 'get_series_categories',
    };
    final body =
        await _get(_apiUrl(portal, '&action=$action'), timeout: const Duration(seconds: 8));
    if (body == null) return const [];
    try {
      final arr = jsonDecode(body);
      if (arr is! List) return const [];
      return arr.whereType<Map<String, dynamic>>().map((o) {
        return IptvCategory(
          id: o['category_id']?.toString() ?? '',
          name: o['category_name']?.toString() ?? '',
        );
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<IptvStream>> streams(
    IptvPortal portal,
    IptvSection section, [
    String categoryId = '',
  ]) async {
    final action = switch (section) {
      IptvSection.live => 'get_live_streams',
      IptvSection.vod => 'get_vod_streams',
      IptvSection.series => 'get_series',
    };
    final base = _apiUrl(portal, '&action=$action');
    final url = categoryId.isEmpty
        ? base
        : '$base&category_id=${_enc(categoryId)}';
    final body = await _get(url, timeout: const Duration(seconds: 20));
    if (body == null) return const [];
    try {
      final arr = jsonDecode(body);
      if (arr is! List) return const [];
      return arr.whereType<Map<String, dynamic>>().map((o) {
        // Extensions differ by kind and panels are sloppy about which field
        // carries the id, so fall back rather than dropping the entry.
        final ext = switch (section) {
          // Panels disagree: plenty serve live only as HLS (.m3u8) and answer
          // 404 — or an empty 200 — for .ts. Take what the catalogue says and
          // let `liveUrlCandidates` fall back at play time.
          IptvSection.live => _nonEmpty(o['container_extension']) ?? 'ts',
          IptvSection.vod => _nonEmpty(o['container_extension']) ?? 'mp4',
          IptvSection.series => '',
        };
        final rawId = section == IptvSection.series
            ? _nonEmpty(o['series_id']) ?? _nonEmpty(o['id'])
            : _nonEmpty(o['stream_id']) ?? _nonEmpty(o['id']);
        return IptvStream(
          streamId: rawId ?? '',
          name: _nonEmpty(o['name']) ?? _nonEmpty(o['title']) ?? '',
          icon: _nonEmpty(o['stream_icon']) ?? _nonEmpty(o['cover']) ?? '',
          categoryId: o['category_id']?.toString() ?? '',
          containerExt: ext,
          epgChannelId: o['epg_channel_id']?.toString() ?? '',
          kind: switch (section) {
            IptvSection.live => 'live',
            IptvSection.vod => 'vod',
            IptvSection.series => 'series',
          },
        );
      }).where((s) => s.streamId.isNotEmpty && s.name.isNotEmpty).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<IptvEpisode>> seriesEpisodes(
      IptvPortal portal, String seriesId) async {
    final body = await _get(
      _apiUrl(portal, '&action=get_series_info&series_id=${_enc(seriesId)}'),
      timeout: const Duration(seconds: 20),
    );
    if (body == null) return const [];
    try {
      final root = jsonDecode(body);
      if (root is! Map<String, dynamic>) return const [];
      final episodes = root['episodes'];
      if (episodes is! Map<String, dynamic>) return const [];

      final out = <IptvEpisode>[];
      episodes.forEach((seasonKey, value) {
        if (value is! List) return;
        final season = int.tryParse(seasonKey.toString()) ?? 0;
        for (final e in value.whereType<Map<String, dynamic>>()) {
          final info = e['info'];
          out.add(IptvEpisode(
            id: e['id']?.toString() ?? '',
            title: e['title']?.toString() ?? '',
            containerExt:
                _nonEmpty(e['container_extension']) ?? 'mp4',
            season: season,
            episode: _asInt(e['episode_num']),
            plot: info is Map<String, dynamic>
                ? info['plot']?.toString() ?? ''
                : '',
            image: info is Map<String, dynamic>
                ? info['movie_image']?.toString() ?? ''
                : '',
          ));
        }
      });
      out.sort((a, b) {
        final s = a.season.compareTo(b.season);
        return s != 0 ? s : a.episode.compareTo(b.episode);
      });
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// The playable URL for a stream. Returns null for series, which have no
  /// single stream until an episode is chosen.
  static String? streamUrl(IptvPortal portal, IptvStream stream) {
    final user = _enc(portal.username);
    final pass = _enc(portal.password);
    return switch (stream.kind) {
      'live' => '${portal.url}/live/$user/$pass/${stream.streamId}.${stream.containerExt}',
      'vod' => '${portal.url}/movie/$user/$pass/${stream.streamId}.${stream.containerExt}',
      _ => null,
    };
  }

  /// Every live URL worth trying for one stream, in order.
  ///
  /// The catalogue's extension is only a hint: the same portal will advertise
  /// `.ts` and serve `.m3u8`, or advertise nothing and serve `.ts`. A wrong
  /// guess comes back as a 404 or as an endless empty 200 that libmpv sits on
  /// forever, so playback has to walk the alternatives rather than trust one.
  static List<String> liveUrlCandidates(IptvPortal portal, IptvStream stream) {
    final base = '${portal.url}/live/${_enc(portal.username)}/'
        '${_enc(portal.password)}/${stream.streamId}';
    final seen = <String>{};
    return [
      for (final e in [stream.containerExt, 'm3u8', 'ts'])
        if (e.isNotEmpty && seen.add(e)) '$base.$e',
    ];
  }

  static String episodeUrl(IptvPortal portal, IptvEpisode episode) =>
      '${portal.url}/series/${_enc(portal.username)}/'
      '${_enc(portal.password)}/${episode.id}.${episode.containerExt}';

  /// Next [limit] programmes via `get_short_epg`. Titles and descriptions are
  /// base64 in most panels, plain text in others.
  Future<List<EpgEntry>> shortEpg(
    IptvPortal portal,
    String streamId, {
    int limit = 2,
  }) async {
    if (streamId.isEmpty) return const [];
    final body = await _get(
      _apiUrl(portal,
          '&action=get_short_epg&stream_id=${_enc(streamId)}&limit=$limit'),
      timeout: const Duration(seconds: 6),
    );
    if (body == null) return const [];
    try {
      final root = jsonDecode(body);
      final List<dynamic> arr;
      if (root is Map<String, dynamic>) {
        final l = root['epg_listings'];
        arr = l is List ? l : const [];
      } else if (root is List) {
        arr = root;
      } else {
        arr = const [];
      }

      final out = <EpgEntry>[];
      for (final e in arr.whereType<Map<String, dynamic>>()) {
        final start = _parseTimestamp(e['start_timestamp']) ??
            _parseTimestamp(e['start']);
        final stop = _parseTimestamp(e['stop_timestamp']) ??
            _parseTimestamp(e['end']);
        if (start == null || stop == null) continue;
        out.add(EpgEntry(
          title: _decodeB64(e['title']),
          description: _decodeB64(e['description']),
          start: start,
          stop: stop,
        ));
      }
      out.sort((a, b) => a.start.compareTo(b.start));
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// Six actions, summed into one catalogue tally. Sequential because the panels
  /// throttle aggressively under parallel load.
  Future<PortalCounts?> fetchCounts(IptvPortal portal) async {
    Future<int> count(String action) async {
      final body = await _get(
        _apiUrl(portal, '&action=$action'),
        timeout: const Duration(seconds: 15),
      );
      if (body == null) return 0;
      try {
        final decoded = jsonDecode(body);
        return decoded is List ? decoded.length : 0;
      } catch (_) {
        return 0;
      }
    }

    final liveCats = await count('get_live_categories');
    final vodCats = await count('get_vod_categories');
    final seriesCats = await count('get_series_categories');
    final liveStreams = await count('get_live_streams');
    final vodStreams = await count('get_vod_streams');
    final seriesList = await count('get_series');

    if (liveCats == 0 &&
        vodCats == 0 &&
        seriesCats == 0 &&
        liveStreams == 0 &&
        vodStreams == 0 &&
        seriesList == 0) {
      return null;
    }
    return PortalCounts(
      categories: liveCats + vodCats + seriesCats,
      channels: liveStreams,
      vodCount: vodStreams,
      seriesCount: seriesList,
    );
  }

  /// Fetch arbitrary text with the client UA. Used for M3U playlists, which
  /// are not `player_api.php` but still gate on a browser-ish UA often enough
  /// that VLC's is the safe choice.
  Future<String?> fetchText(String url) => _get(url,
      timeout: const Duration(seconds: 25));

  static String? _nonEmpty(Object? v) {
    final s = v?.toString() ?? '';
    return s.isEmpty ? null : s;
  }

  static int _asInt(Object? v) => switch (v) {
        final num n => n.toInt(),
        final String s => int.tryParse(s.trim()) ?? 0,
        _ => 0,
      };

  static DateTime? _parseTimestamp(Object? v) {
    if (v == null) return null;
    final s = v.toString();
    final secs = int.tryParse(s);
    if (secs != null && secs > 1000000000) {
      return DateTime.fromMillisecondsSinceEpoch(secs * 1000, isUtc: true)
          .toLocal();
    }
    try {
      return DateTime.parse(s.replaceFirst(' ', 'T')).toLocal();
    } catch (_) {
      return null;
    }
  }

  static String _decodeB64(Object? v) {
    final s = v?.toString() ?? '';
    if (s.isEmpty) return '';
    try {
      return utf8.decode(base64.decode(s), allowMalformed: true).trim();
    } catch (_) {
      return s;
    }
  }
}

/// Authenticate candidates until [target] live portals are found.
///
/// Bounded concurrency with early exit: the whole point is to stop as soon as
/// the user has enough, not to exhaust the list.
class IptvVerifier {
  IptvVerifier({
    IptvClient? client,
    this.parallel = 4,
    this.checkPlayback = true,
  }) : client = client ?? IptvClient();

  final IptvClient client;
  final int parallel;
  final bool checkPlayback;

  Future<List<VerifiedPortal>> verifyUntil({
    required List<IptvPortal> portals,
    int target = 5,
    void Function(int checked, int total, int alive)? onProgress,
    void Function(VerifiedPortal)? onAlive,
    void Function(IptvPortal)? onAttempted,
    bool Function()? isCancelled,
  }) async {
    if (portals.isEmpty) return const [];

    var next = 0;
    var checked = 0;
    var stopped = false;
    final alive = <VerifiedPortal>[];

    void checkCancelled() {
      if (stopped) return;
      if (isCancelled?.call() == true) stopped = true;
    }

    Future<void> worker() async {
      while (!stopped) {
        checkCancelled();
        if (stopped) return;
        if (alive.length >= target) {
          stopped = true;
          return;
        }
        final index = next++;
        if (index >= portals.length) return;
        final portal = portals[index];
        onAttempted?.call(portal);

        VerifiedPortal? verified;
        try {
          verified = await client.verify(portal, checkPlayback: checkPlayback);
        } catch (_) {
          verified = null;
        }
        checkCancelled();
        if (stopped) return;

        checked++;
        if (verified != null && alive.length < target) {
          alive.add(verified);
          onAlive?.call(verified);
        }
        onProgress?.call(checked, portals.length, alive.length);
      }
    }

    final workers = List.generate(
      parallel.clamp(1, portals.isEmpty ? 1 : portals.length),
      (_) => worker(),
    );
    await Future.wait(workers);
    return List.unmodifiable(alive);
  }
}

class AliveProgress {
  const AliveProgress({
    required this.checked,
    required this.total,
    required this.alive,
  });

  final int checked;
  final int total;
  final int alive;
}

/// Checks whether a stream URL actually serves video, by pulling the first few
/// kilobytes and looking at the bytes.
///
/// Why bother: a portal's catalogue is full of dead entries. `player_api.php`
/// reports a stream, then the URL 404s, or serves an HTML error page, or is an
/// `.m3u8` that no longer exists. Only the bytes settle it. This is genuinely
/// new capability — the browser tool could not do it, because it had no way to
/// read a partial response body cross-origin.
class IptvAliveChecker {
  IptvAliveChecker({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  static const int _maxBytes = 64 * 1024;
  static const Duration _timeout = Duration(seconds: 8);

  /// Decide whether [buf] is the start of a video stream.
  ///
  /// Split out as a pure function because it is the part with real logic and the
  /// part worth testing against synthetic fixtures.
  static bool looksLikeStream(List<int> buf, {required String url}) {
    if (buf.isEmpty) return false;

    // An M3U8 is text, so check the magic before the binary signatures.
    final isM3U8 = url.toLowerCase().contains('.m3u8');
    if (isM3U8 || looksLikeHls(buf)) {
      final head =
          String.fromCharCodes(buf.take(1024 < buf.length ? 1024 : buf.length));
      return head.contains('#EXTM3U');
    }

    // MPEG-TS: sync byte 0x47 at every 188-byte packet boundary.
    //
    // Decided once, here, and not re-decided by the signature fallback below.
    // A leading 0x47 alone is not enough — one sync byte is common noise — so
    // once the buffer is long enough to judge the packet structure, that
    // verdict stands either way.
    if (buf[0] == 0x47) {
      // Need three full packets to distinguish a stream from a coincidence.
      const minPackets = 3;
      if (buf.length < minPackets * 188 + 1) {
        // Too short to judge: accept on the sync byte alone.
        return true;
      }
      var valid = true;
      var packets = 0;
      var i = 0;
      while (i < buf.length - 188 && packets < 10) {
        if (buf[i] != 0x47) {
          valid = false;
          break;
        }
        packets++;
        i += 188;
      }
      return valid && packets >= minPackets;
    }

    // MP4 / ISOBMFF: 'ftyp' at offset 4.
    if (buf.length >= 8) {
      final box = String.fromCharCodes(buf.sublist(4, 8));
      if (box == 'ftyp') return true;
    }

    return _hasContainerSignature(buf);
  }

  static bool looksLikeHls(List<int> buf) {
    if (buf.length < 7) return false;
    final head = String.fromCharCodes(buf.take(7));
    return head == '#EXTM3U' || head.startsWith('#EXT');
  }

  /// Container magic bytes for the formats an IPTV stream actually arrives in.
  ///
  /// MPEG-TS is handled by the caller, so 0x47 is not repeated here — that
  /// disagreement was a bug.
  static bool _hasContainerSignature(List<int> buf) {
    if (buf.length < 4) return false;
    if (buf.length >= 7 && String.fromCharCodes(buf.take(7)) == '#EXTM3U') {
      return true;
    }
    if (buf[0] == 0x1A && buf[1] == 0x45 && buf[2] == 0xDF && buf[3] == 0xA3) {
      return true; // Matroska / WebM
    }
    if (buf.length >= 4 &&
        buf[0] == 0x4F && buf[1] == 0x67 && buf[2] == 0x67 && buf[3] == 0x53) {
      return true; // Ogg
    }
    if (buf.length >= 4 && buf[0] == 0x00 && buf[1] == 0x00 && buf[2] == 0x00 &&
        buf[3] == 0x01) {
      return true; // MPEG-PS
    }
    if (buf.length >= 4 &&
        buf[0] == 0x00 && buf[1] == 0x00 && buf[2] == 0x01 && (buf[3] & 0xFF) >= 0xB0) {
      return true; // MPEG video ES
    }
    return false;
  }

  /// Content types that mean "this is not video".
  static bool isDeadContentType(String contentType) {
    final ct = contentType.toLowerCase();
    return ct.contains('text/html') ||
        ct.contains('application/json') ||
        ct.contains('text/xml') ||
        ct.contains('text/plain');
  }

  /// Probe one URL. Cheap by construction: 64 KB max, 8 s max.
  Future<bool> isAlive(String url) async {
    final cancel = CancelToken();
    final timer = Timer(_timeout, () => cancel.cancel('timeout'));
    try {
      final res = await _dio.get<ResponseBody>(
        url,
        cancelToken: cancel,
        options: Options(
          responseType: ResponseType.stream,
          headers: const {
            'User-Agent': kIptvUserAgent,
            'Accept': '*/*',
            'Range': 'bytes=0-${_maxBytes - 1}',
          },
        ),
      );

      final status = res.statusCode ?? 0;
      if (status != 206 && (status < 200 || status >= 300)) {
        timer.cancel();
        return false;
      }
      if (isDeadContentType(res.headers.value('content-type') ?? '')) {
        timer.cancel();
        return false;
      }

      final stream = res.data?.stream;
      if (stream == null) {
        timer.cancel();
        return false;
      }

      final buf = <int>[];
      try {
        await for (final chunk in stream) {
          buf.addAll(chunk);
          if (buf.length >= _maxBytes) {
            cancel.cancel('maxBytes reached');
            break;
          }
        }
      } catch (_) {}
      timer.cancel();

      if (buf.isEmpty) return false;

      final isHls = url.toLowerCase().contains('.m3u8') || looksLikeHls(buf);
      final ended = buf.length < 16 * 1024 && status == 200 && !cancel.isCancelled;
      if (!isHls && ended) return false;

      return looksLikeStream(buf, url: url);
    } catch (_) {
      timer.cancel();
      return false;
    }
  }

  /// Probe a batch with bounded concurrency, reporting progress as it goes.
  Future<void> checkAll({
    required List<String> urls,
    required void Function(int index, String url, bool alive) onResult,
    void Function(AliveProgress)? onProgress,
    void Function()? onDone,
    bool Function()? isCancelled,
    int concurrency = 24,
  }) async {
    if (urls.isEmpty) {
      onDone?.call();
      return;
    }

    var next = 0;
    var checked = 0;
    var alive = 0;
    final total = urls.length;

    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() == true) return;
        final index = next++;
        if (index >= total) return;
        final url = urls[index];
        final ok = await isAlive(url);
        if (isCancelled?.call() == true) return;
        checked++;
        if (ok) alive++;
        onResult(index, url, ok);
        onProgress?.call(
            AliveProgress(checked: checked, total: total, alive: alive));
      }
    }

    await Future.wait(
        List.generate(concurrency.clamp(1, total), (_) => worker()));
    if (isCancelled?.call() != true) onDone?.call();
  }
}

/// Convenience wrapper so callers do not repeat the client construction.
Future<VerifiedPortal?> verifyPortal(
  IptvPortal portal, {
  IptvClient? client,
}) =>
    (client ?? IptvClient()).verify(portal);

/// Log helper re-exported so screens do not need the services import just to log.
void logIptv(String message) => log(message);