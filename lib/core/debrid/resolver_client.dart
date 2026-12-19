/// Client for the Stremio-style debrid resolver behind the `Auto` source.
///
/// The wire protocol, verified live 2026-09:
///
/// ```text
/// config = "https://a.111477.xyz/::sort=file-asc::limit=8"
/// base64url(config)  (no padding, + -> -, / -> _)
/// GET <resolverBaseUrl>/config/<b64>/stream/movie/tmdb:278.json
/// GET <resolverBaseUrl>/config/<b64>/stream/series/tmdb:1396:1:1.json
/// ```
///
/// Response:
/// ```json
/// {"streams":[{"title":"<release name> [<tag> <size>]",
///               "url":"https://<pool>.workers.dev/d/<md5>"}]}
/// ```
///
/// Two things about that contract drive this file:
///
///  * **Invalid config options are silently ignored by the service.** A typo in
///    `::sort=` does not error, it just reorders nothing. So [ResolverConfig]
///    validation happens here, where a mistake is still visible.
///  * **`tmdb:<id>` is accepted**, so no IMDb mapping is needed. This app is
///    TMDB-native and can skip that step entirely.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'source_config.dart';

/// The `host::opt=v::opt=v` string that gets base64url-encoded into the path.
class ResolverConfigString {
  ResolverConfigString({
    required this.host,
    required this.sort,
    required this.limit,
  });

  final String host;
  final ResolverSort sort;
  final int limit;

  /// e.g. `https://a.111477.xyz/::sort=file-asc::limit=8`
  String build() {
    final buffer = StringBuffer(host.endsWith('/') ? host : '$host/');
    if (sort != ResolverSort.none) buffer.write('::sort=${sort.wire}');
    // The service's own default limit appears to be 3; only pass it when it
    // differs, to keep the generated path stable for the default case.
    if (limit > 0 && limit != 3) buffer.write('::limit=$limit');
    return buffer.toString();
  }

  /// base64url without padding — the form the path segment expects.
  String encode() {
    final bytes = utf8.encode(build());
    return base64UrlEncode(bytes).replaceAll('=', '');
  }
}

/// One candidate returned by the resolver.
class ResolverStream {
  const ResolverStream({
    required this.title,
    required this.url,
    this.mimeType,
    this.subtitles = const [],
  });

  /// The raw release name plus the `[<tag> <size>]` suffix, e.g.
  /// `The Shawshank Redemption...mkv-[N-Z-B]-xpost.mkv [a11 3.9 GB]`.
  final String title;

  /// A range-served direct link. HEAD on one of these returns
  /// `Content-Type: application/octet-stream`,
  /// `Content-Disposition: inline; filename="download.mkv"`,
  /// `Accept-Ranges: bytes` — i.e. the actual torrent payload, up to ~29 GB.
  final String url;

  /// Optional MIME type (`application/x-mpegURL`, `application/dash+xml`) so
  /// Media3 can pick the right media source for extensionless relay URLs.
  final String? mimeType;

  /// Subtitle files attached to this stream by the provider (anime
  /// aggregators ship them in-band). Merged into the player's subtitle menu
  /// alongside the catalogue rows, like the embed player does.
  final List<({String lang, String url})> subtitles;

  @override
  String toString() => 'ResolverStream($title)';
}

/// Raised when the resolver is unusable. Carries whether a retry could help so
/// the UI can choose between "try again" and "pick another source".
class ResolverException implements Exception {
  ResolverException(this.message, {this.retryable = false, this.statusCode});

  final String message;
  final bool retryable;
  final int? statusCode;

  /// 429 is the service's documented-by-behaviour throttle.
  bool get isRateLimited => statusCode == 429;

  @override
  String toString() =>
      'ResolverException($message, '
      'retryable: $retryable, status: $statusCode)';
}

class ResolverClient {
  ResolverClient({Dio? dio}) : _dio = dio ?? _defaultDio();

  final Dio _dio;

  static Dio _defaultDio() => Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 10),
      receiveTimeout: const Duration(seconds: 20),
      // Non-2xx is handled explicitly below, so let everything through and
      // inspect it rather than having Dio throw on 3xx/4xx.
      validateStatus: (_) => true,
    ),
  );

  static const String _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/131.0.0.0 Safari/537.36';

  /// The request path for a title. Movies take `/movie/`, series take
  /// `/series/<id>:<season>:<episode>/`.
  static String buildPath({
    required String itemType,
    required int tmdbId,
    int season = 1,
    int episode = 1,
  }) {
    final isTv = itemType == 'tv' || itemType == 'series';
    return isTv
        ? 'stream/series/tmdb:$tmdbId:$season:$episode.json'
        : 'stream/movie/tmdb:$tmdbId.json';
  }

  Uri buildUri(SourceConfig config, String path) {
    final encoded = ResolverConfigString(
      host: config.configHost,
      sort: config.sort,
      limit: config.limit,
    ).encode();
    final base = config.resolverBaseUrl.endsWith('/')
        ? config.resolverBaseUrl.substring(0, config.resolverBaseUrl.length - 1)
        : config.resolverBaseUrl;
    return Uri.parse('$base/config/$encoded/$path');
  }

  /// Fetch and parse candidates. Returns an empty list when the resolver has
  /// nothing for the title — that is a legitimate answer, not an error.
  ///
  /// Throws [ResolverException] for transport failures and 429.
  Future<List<ResolverStream>> resolve(SourceConfig config, String path) async {
    final uri = buildUri(config, path);
    log('resolver request: $uri');

    final Response<Object?> response;
    try {
      response = await _dio.get<Object?>(
        uri.toString(),
        options: Options(
          responseType: ResponseType.json,
          headers: const {'User-Agent': _ua, 'Accept': 'application/json'},
        ),
      );
    } catch (e) {
      throw ResolverException('resolver unreachable: $e', retryable: true);
    }

    final status = response.statusCode ?? 0;
    if (status == 429) {
      throw ResolverException(
        'resolver is rate limiting (429)',
        retryable: true,
        statusCode: 429,
      );
    }
    if (status < 200 || status >= 300) {
      throw ResolverException(
        'resolver returned HTTP $status',
        retryable: status >= 500,
        statusCode: status,
      );
    }

    final body = response.data;
    final Map<Object?, Object?> root;
    if (body is String) {
      // Some proxies hand back a JSON string rather than an object.
      try {
        final decoded = jsonDecode(body);
        if (decoded is! Map) return const [];
        root = decoded.cast<Object?, Object?>();
      } catch (_) {
        return const [];
      }
    } else if (body is Map) {
      root = body.cast<Object?, Object?>();
    } else {
      return const [];
    }

    final streams = root['streams'];
    if (streams is! List) return const [];

    final out = <ResolverStream>[];
    for (final entry in streams) {
      if (entry is! Map) continue;
      final url = entry['url']?.toString().trim() ?? '';
      final title = entry['title']?.toString().trim() ?? '';
      if (url.isEmpty || !url.startsWith('http')) continue;
      if (title.isEmpty) continue;
      final subs = <({String lang, String url})>[];
      final rawSubs = entry['subtitles'];
      if (rawSubs is List) {
        for (final sub in rawSubs) {
          if (sub is! Map) continue;
          final subUrl = sub['url']?.toString().trim() ?? '';
          if (subUrl.isEmpty || !subUrl.startsWith('http')) continue;
          final lang = (sub['lang'] ?? sub['language'] ?? 'en')
              .toString()
              .trim();
          subs.add((lang: lang.isEmpty ? 'en' : lang, url: subUrl));
        }
      }
      out.add(ResolverStream(title: title, url: url, subtitles: subs));
    }
    log('resolver returned ${out.length} candidate(s)');
    return out;
  }
}
