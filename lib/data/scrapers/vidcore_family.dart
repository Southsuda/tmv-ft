/// VidCore / VidUp — the same staged flow on two hosts.
///
/// ```text
/// GET {base}/movie/{tmdb}/  (or /tv/{tmdb}/{s}/{e}/)
///     → page HTML carrying \"en":"<token>" (or \"token":"<token>")
/// GET https://enc-dec.app/api/enc-{api}?text=<token>&stage=1
///     → {"status":200,"result":{"stage1":<url>,"token":<csrf>}}
/// POST <stage1>  {X-CSRF-Token} → blob
/// GET https://enc-dec.app/api/enc-{api}?text=<blob>&stage=2
///     → {"status":200,"result":{"servers":<url>,"stream":<base>,"token":<csrf>}}
/// POST <servers> {X-CSRF-Token} → encrypted list
/// POST https://enc-dec.app/api/dec-{api} {"text":…}
///     → {"status":200,"result":[{"data":…,"name"?}]}
/// POST <stream>/<data> {X-CSRF-Token} → encrypted stream
/// POST https://enc-dec.app/api/dec-{api} {"text":…}
///     → {"status":200,"result":<url> | {"url"|"file":…}}
/// ```
///
/// One request per stage, in order — the stages hand each other URLs and CSRF
/// tokens, so there is nothing to fan out until the final per-server resolve.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

/// Shared staged flow. [baseUrl] is the watch host, [apiName] the enc-dec.app
/// service name, [serverLabel] the row prefix (`VidCore`, `VidUp`).
Future<List<ScrapedSource>> scrapeVidcoreFamily(
  Dio dio, {
  required String baseUrl,
  required String apiName,
  required String serverLabel,
  required ScrapeRequest request,
}) async {
  try {
    final target = request.isTv
        ? '$baseUrl/tv/${request.tmdbId}/${request.season ?? 1}/'
            '${request.episode ?? 1}/'
        : '$baseUrl/movie/${request.tmdbId}';
    final page =
        await getRaw(dio, target, headers: const {'User-Agent': kScraperUserAgent});
    if (page == null || page.status >= 300 || page.body.isEmpty) {
      return const [];
    }
    final token = extractVidcoreToken(page.body);
    if (token.isEmpty) return const [];

    final baseHeaders = {
      'User-Agent': kScraperUserAgent,
      'Referer': '$baseUrl/',
      'X-Requested-With': 'XMLHttpRequest',
    };
    final s1 = await encStage(dio, apiName, token, 1);
    final stage1Url = dig(s1, ['result', 'stage1']);
    final csrf1 = dig(s1, ['result', 'token']);
    if (s1 == null ||
        s1['status'] != 200 ||
        stage1Url is! String ||
        stage1Url.isEmpty ||
        csrf1 == null) {
      return const [];
    }
    final post1 = await postText(dio, stage1Url,
        headers: {...baseHeaders, 'X-CSRF-Token': '$csrf1'});
    if (post1 == null || post1.status >= 300 || post1.body.isEmpty) {
      return const [];
    }
    final s2 = await encStage(dio, apiName, post1.body, 2);
    final serversUrl = dig(s2, ['result', 'servers']);
    final streamBase = dig(s2, ['result', 'stream']);
    final csrf2 = dig(s2, ['result', 'token']);
    if (s2 == null ||
        s2['status'] != 200 ||
        serversUrl is! String ||
        serversUrl.isEmpty ||
        streamBase is! String ||
        streamBase.isEmpty ||
        csrf2 == null) {
      return const [];
    }
    final currentHeaders = {...baseHeaders, 'X-CSRF-Token': '$csrf2'};
    final serversRes =
        await postText(dio, serversUrl, headers: currentHeaders);
    if (serversRes == null ||
        serversRes.status >= 300 ||
        serversRes.body.isEmpty) {
      return const [];
    }
    final dec = await decCall(dio, apiName, {'text': serversRes.body});
    final servers = dig(dec, ['result']);
    if (dec == null || dec['status'] != 200 || servers is! List) {
      return const [];
    }
    final out = <ScrapedSource>[];
    final seen = <String>{};
    for (final server in servers) {
      if (server is! Map || dig(server, ['data']) == null) continue;
      try {
        final enc = await postText(dio, '$streamBase/${server['data']}',
            headers: currentHeaders);
        if (enc == null || enc.status >= 300 || enc.body.isEmpty) continue;
        final d = await decCall(dio, apiName, {'text': enc.body});
        if (d == null || d['status'] != 200) continue;
        final r = d['result'];
        final url = r is String
            ? r
            : r is Map
                ? firstString(r, ['url', 'file'])
                : '';
        if (!url.startsWith('http') || !seen.add(url)) continue;
        final name = r is Map ? firstString(r, ['name', 'title']) : '';
        final serverName = '${server['name'] ?? server['title'] ?? ''}';
        out.add(ScrapedSource(
          provider:
              '$serverLabel · ${serverName.isEmpty ? 'Server' : serverName}',
          title: name.isEmpty ? 'Auto' : name,
          url: url,
          headers: {'User-Agent': kScraperUserAgent, 'Referer': '$baseUrl/'},
        ));
      } catch (e) {
        log('scraper ${apiName.toLowerCase()}: server failed: $e');
      }
    }
    return out;
  } catch (e) {
    log('scraper $serverLabel: $e');
    return const [];
  }
}

/// The watch page hides its stage-1 token as `\"en":"…"` (or `\"token":"…"`).
String extractVidcoreToken(String html) {
  final m = RegExp(r'\\"(?:en|token)\\":\\"([^\\]+)\\"').firstMatch(html);
  return m?.group(1) ?? '';
}

class VidcoreScraper implements StreamScraper {
  VidcoreScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  @override
  String get id => 'vidcore';

  @override
  String get label => 'VidCore';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) =>
      scrapeVidcoreFamily(
        _dio,
        baseUrl: 'https://vidcore.io',
        apiName: 'vidcore',
        serverLabel: 'VidCore',
        request: request,
      );
}

class VidupScraper implements StreamScraper {
  VidupScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  @override
  String get id => 'vidup';

  @override
  String get label => 'VidUp';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) =>
      scrapeVidcoreFamily(
        _dio,
        baseUrl: 'https://vidup.to',
        apiName: 'vidup',
        serverLabel: 'VidUp',
        request: request,
      );
}
