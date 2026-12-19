/// VixSrc (`vixsrc.to`) — API gives the embed, the embed gives the master.
///
/// ```text
/// GET https://vixsrc.to/api/movie/{tmdb}
/// GET https://vixsrc.to/api/tv/{tmdb}/{s}/{e}
///     → {"src":"/embed/…?token=…"}
/// GET https://vixsrc.to{src}   (Referer: the site)
///     → page carrying  masterPlaylist = {params:{token,expires}, url:…}
/// GET {url}?token=…&expires=…&h=1&lang=en   (Referer: the embed)
///     → #EXTM3U master, optionally with TYPE=AUDIO renditions
/// ```
///
/// The master is verified live 2026-11-16 (movie 603: `200` + `#EXTM3U` with
/// English/Italian audio renditions) with a browser UA and the embed as
/// Referer. Media segments want the same headers, so they travel on the row.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class VixsrcScraper implements StreamScraper {
  VixsrcScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://vixsrc.to';

  static const _headers = {
    'User-Agent': kScraperUserAgent,
    'Accept': 'application/json, text/javascript, */*; q=0.01',
    'Referer': '$_base/',
    'Origin': _base,
  };

  @override
  String get id => 'vixsrc';

  @override
  String get label => 'VixSrc';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final apiUrl = request.isTv
          ? '$_base/api/tv/${request.tmdbId}/${request.season ?? 1}/'
              '${request.episode ?? 1}'
          : '$_base/api/movie/${request.tmdbId}';
      final api = await fetchDynamic(_dio, apiUrl, headers: _headers);
      final src = dig(api, ['src']);
      if (src is! String || src.isEmpty) return const [];
      final embedUrl = src.startsWith('http') ? src : '$_base$src';
      final page = await getRaw(_dio, embedUrl, headers: _headers);
      if (page == null || page.status >= 300 || page.body.isEmpty) {
        return const [];
      }
      final master = extractVixsrcMaster(page.body);
      if (master == null) return const [];
      final masterRes = await getRaw(
        _dio,
        master.url,
        headers: {..._headers, 'Referer': embedUrl},
      );
      if (masterRes == null ||
          masterRes.status >= 300 ||
          !masterRes.body.contains('#EXTM3U')) {
        return const [];
      }
      final playback = {..._headers, 'Referer': '$_base/'};
      final tracks = parseVixsrcAudioTracks(masterRes.body);
      if (tracks.isEmpty) {
        return [
          ScrapedSource(
            provider: 'VixSrc',
            title: 'HLS · ${master.lang.toUpperCase()}',
            url: master.url,
            headers: playback,
          ),
        ];
      }
      final sep = master.playlist.contains('?') ? '&' : '?';
      return [
        for (final t in tracks)
          ScrapedSource(
            provider: 'VixSrc (${t.name})',
            title: 'HLS · ${t.lang.toUpperCase()}',
            url: '${master.playlist}${sep}token=${master.token}'
                '&expires=${master.expires}&h=1&lang=${t.lang}',
            headers: playback,
          ),
      ];
    } catch (e) {
      log('scraper vixsrc: $e');
      return const [];
    }
  }
}

/// A resolved master playlist: the playable URL plus the parts to rebuild it
/// per audio rendition.
class VixsrcMaster {
  const VixsrcMaster({
    required this.url,
    required this.playlist,
    required this.token,
    required this.expires,
    required this.lang,
  });

  final String url;
  final String playlist;
  final String token;
  final String expires;
  final String lang;
}

/// One `TYPE=AUDIO` rendition out of a master playlist.
class VixsrcAudioTrack {
  const VixsrcAudioTrack({required this.name, required this.lang});

  final String name;
  final String lang;
}

/// Unescape the embed's JS string literals (`\/`, `\u0026`, stray `\`).
String _unescape(String s) => s
    .replaceAll(r'\/', '/')
    .replaceAll(RegExp(r'\\u0026', caseSensitive: false), '&')
    .replaceAll(r'\', '');

String? _extract(RegExp re, String text) {
  final m = re.firstMatch(text);
  return m == null ? null : _unescape(m[1]!);
}

/// Keys arrive quoted (`"token":"…"`) or bare (`url: '…'`), so the separator
/// between key and colon is optional.
const _keySep = '''["']?\\s*:\\s*["']''';

/// Pull the master playlist parts out of the embed page. Pure so fixtures pin
/// it: token, expires, url, and an optional 2–5 letter language.
VixsrcMaster? extractVixsrcMaster(String html) {
  final token = _extract(RegExp('token$_keySep([^"\']+)'), html);
  final expires = _extract(RegExp('expires$_keySep([^"\']+)'), html);
  var playlist = _extract(RegExp('url$_keySep([^"\']+)'), html);
  if (token == null || expires == null || playlist == null) return null;
  if (playlist.startsWith('/')) playlist = '${VixsrcScraper._base}$playlist';
  if (!playlist.startsWith('http')) return null;
  final lang = _extract(
        RegExp('lang(?:uage)?$_keySep([a-z]{2,5})', caseSensitive: false),
        html,
      ) ??
      'en';
  final sep = playlist.contains('?') ? '&' : '?';
  return VixsrcMaster(
    url: '$playlist${sep}token=$token&expires=$expires&h=1&lang=$lang',
    playlist: playlist,
    token: token,
    expires: expires,
    lang: lang,
  );
}

/// Every `TYPE=AUDIO` rendition in a master playlist, deduped by rendition id
/// (`rendition=` wins, else `LANGUAGE`, else the display name).
List<VixsrcAudioTrack> parseVixsrcAudioTracks(String master) {
  final out = <VixsrcAudioTrack>[];
  final seen = <String>{};
  for (final line in master.split('\n')) {
    if (!line.startsWith('#EXT-X-MEDIA') || !line.contains('TYPE=AUDIO')) {
      continue;
    }
    final name =
        RegExp('NAME=["\']([^"\']+)["\']').firstMatch(line)?[1] ?? 'Default';
    final rendition =
        RegExp('rendition=([a-zA-Z0-9_-]+)').firstMatch(line)?[1] ??
            RegExp('LANGUAGE=["\']([^"\']+)["\']').firstMatch(line)?[1] ??
            name;
    if (!seen.add(rendition.toLowerCase())) continue;
    out.add(VixsrcAudioTrack(name: name, lang: rendition));
  }
  return out;
}
