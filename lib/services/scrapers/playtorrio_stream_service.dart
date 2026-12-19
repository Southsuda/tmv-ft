import 'dart:async';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';

/// Direct HTTPS stream resolved via PlayTorrio scrapers.
class PlayTorrioStream {
  const PlayTorrioStream({
    required this.server,
    required this.quality,
    required this.url,
    this.headers = const {},
    this.subtitles = const [],
    this.thumbnail,
  });

  final String server;
  final String quality;
  final String url;
  final Map<String, String> headers;
  final List<PlayTorrioSubtitle> subtitles;
  final String? thumbnail;

  String get label => '$server • $quality';
}

class PlayTorrioSubtitle {
  const PlayTorrioSubtitle({required this.lang, required this.url});
  final String lang;
  final String url;
}

const Map<String, String> kPlayTorrioStreamHeaders = {
  'Accept': '*/*',
  'Origin': 'https://player.videasy.to',
  'Referer': 'https://player.videasy.to/',
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36',
};

/// PlayTorrio direct HTTPS stream resolver.
class PlayTorrioStreamService {
  PlayTorrioStreamService({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 12),
              validateStatus: (_) => true,
            ));

  final Dio _dio;

  static const List<String> availableServers = [
    'boise',
    'vegas',
    'reno',
    'oakland',
    'seattle',
    'phoenix',
    'atlanta',
    'portland',
    'austin',
    'dallas',
    'tampa',
    'orlando',
    'miami',
  ];

  static const String _apiDec = 'https://enc-dec.app/api/dec-videasy';

  /// Resolves direct stream candidates for a movie or TV episode using default failover.
  Future<List<PlayTorrioStream>> resolve({
    required int tmdbId,
    required String title,
    required String year,
    required String mediaType, // 'movie' or 'tv'
    int season = 1,
    int episode = 1,
    int maxServersToTry = 3,
  }) async {
    log('playtorrio resolver: resolving $mediaType "$title" ($year) tmdb:$tmdbId');

    final seed = await _fetchSeed(tmdbId);
    if (seed == null) {
      log('playtorrio resolver: could not acquire session seed');
      return const [];
    }

    final encTitle = Uri.encodeComponent(Uri.encodeComponent(title));

    var tried = 0;
    for (final server in availableServers) {
      if (tried >= maxServersToTry) break;
      tried++;

      final streams = await resolveForServer(
        server: server,
        tmdbId: tmdbId,
        encTitle: encTitle,
        year: year,
        mediaType: mediaType,
        seed: seed,
        season: season,
        episode: episode,
      );

      if (streams.isNotEmpty) {
        log('playtorrio resolver: server $server returned ${streams.length} stream(s)');
        return streams;
      }
    }

    return const [];
  }

  /// Resolve stream specifically for [server].
  Future<List<PlayTorrioStream>> resolveForServer({
    required String server,
    required int tmdbId,
    String? encTitle,
    String? title,
    required String year,
    required String mediaType,
    String? seed,
    int season = 1,
    int episode = 1,
  }) async {
    final effectiveSeed = seed ?? await _fetchSeed(tmdbId);
    if (effectiveSeed == null) return const [];

    final safeEncTitle = encTitle ??
        (title != null ? Uri.encodeComponent(Uri.encodeComponent(title)) : '');

    try {
      final query = StringBuffer(
        'title=$safeEncTitle'
        '&mediaType=$mediaType'
        '&year=$year'
        '&tmdbId=$tmdbId'
        '&imdbId='
        '&enc=2'
        '&seed=$effectiveSeed',
      );
      if (mediaType == 'tv') {
        query.write('&season=$season&episode=$episode');
      }

      final sourceUrl =
          'https://api.wecollege.net/$server/sources?${query.toString()}';

      final res = await _dio.get<String>(
        sourceUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: kPlayTorrioStreamHeaders,
        ),
      );

      if (res.statusCode != 200 || res.data == null || res.data!.isEmpty) {
        return const [];
      }

      // Same reason as the seed call: a typed Map request makes Dio cast the
      // body, so an HTML error page from the decoder throws a TypeError instead
      // of reading as "no result".
      final decRes = await _dio.post<dynamic>(
        _apiDec,
        data: {
          'text': res.data,
          'id': tmdbId.toString(),
          'seed': effectiveSeed,
        },
        options: Options(headers: {'Content-Type': 'application/json'}),
      );

      final decoded = decRes.data;
      if (decRes.statusCode != 200 || decoded is! Map) return const [];
      final result = decoded['result'];
      if (result is! Map<String, dynamic>) return const [];

      final playlist = result['playlist']?.toString();
      final rawSources = (result['sources'] as List?) ?? const [];
      final rawSubs = (result['subtitles'] as List?) ?? const [];
      final thumb = result['thumbnail']?.toString();

      final subs = <PlayTorrioSubtitle>[];
      for (final s in rawSubs) {
        if (s is Map<String, dynamic>) {
          final url = s['url']?.toString();
          final lang =
              s['lang']?.toString() ?? s['language']?.toString() ?? 'en';
          if (url != null && url.isNotEmpty) {
            subs.add(PlayTorrioSubtitle(lang: lang, url: url));
          }
        }
      }

      final streams = <PlayTorrioStream>[];
      final serverName = server[0].toUpperCase() + server.substring(1);

      if (playlist != null && playlist.isNotEmpty) {
        streams.add(PlayTorrioStream(
          server: serverName,
          quality: 'Adaptive HLS',
          url: playlist,
          headers: kPlayTorrioStreamHeaders,
          subtitles: subs,
          thumbnail: thumb,
        ));
      }

      for (final s in rawSources) {
        if (s is Map<String, dynamic>) {
          final url = s['url']?.toString();
          final quality = s['quality']?.toString() ?? 'Auto';
          if (url != null && url.isNotEmpty && url != playlist) {
            streams.add(PlayTorrioStream(
              server: serverName,
              quality: quality,
              url: url,
              headers: kPlayTorrioStreamHeaders,
              subtitles: subs,
              thumbnail: thumb,
            ));
          }
        }
      }

      return streams;
    } catch (e) {
      log('playtorrio resolver: server $server failed: $e');
      return const [];
    }
  }

  /// Probes which servers actually have streams for this title.
  Future<Map<String, bool>> probeServerAvailability({
    required int tmdbId,
    required String title,
    required String year,
    required String mediaType,
    int season = 1,
    int episode = 1,
  }) async {
    final seed = await _fetchSeed(tmdbId);
    if (seed == null) return {for (final s in availableServers) s: false};

    final encTitle = Uri.encodeComponent(Uri.encodeComponent(title));
    final results = <String, bool>{};

    final futures = availableServers.map((s) async {
      final query = StringBuffer(
        'title=$encTitle'
        '&mediaType=$mediaType'
        '&year=$year'
        '&tmdbId=$tmdbId'
        '&imdbId='
        '&enc=2'
        '&seed=$seed',
      );
      if (mediaType == 'tv') {
        query.write('&season=$season&episode=$episode');
      }

      try {
        final res = await _dio.get<String>(
          'https://api.wecollege.net/$s/sources?${query.toString()}',
          options: Options(
            responseType: ResponseType.plain,
            headers: kPlayTorrioStreamHeaders,
          ),
        ).timeout(const Duration(seconds: 4));

        results[s] = res.statusCode == 200 &&
            res.data != null &&
            res.data!.length > 100;
      } catch (_) {
        results[s] = false;
      }
    });

    await Future.wait(futures);
    return results;
  }

  Future<String?> _fetchSeed(int tmdbId) async {
    try {
      // `get<dynamic>`, not `get<Map<String, dynamic>>`: asking Dio for a Map
      // makes it *cast* the body, and when the host answers with an HTML error
      // page (Cloudflare returned 403 / text-html for this endpoint on
      // 2026-10-26) that cast throws a type error inside the transformer, which
      // surfaces as an unhandled-error print above this catch. Checking the type
      // here keeps a blocked host to one log line and zero noise.
      final res = await _dio.get<dynamic>(
        'https://api.wecollege.net/seed?mediaId=$tmdbId',
        options: Options(headers: kPlayTorrioStreamHeaders),
      );
      final data = res.data;
      if (res.statusCode == 200 && data is Map) {
        return data['seed']?.toString();
      }
      if (res.statusCode != 200) {
        log('playtorrio resolver: seed endpoint returned ${res.statusCode}');
        return null;
      }
    } catch (e) {
      log('playtorrio resolver: seed fetch failed: $e');
    }
    return null;
  }
}
