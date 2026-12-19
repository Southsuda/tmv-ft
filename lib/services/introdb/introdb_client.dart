/// HTTP client for TheIntroDB API v4 (`https://api.theintrodb.org/v4`).
///
/// Keyed by `tvdb_id`, `tmdb_id`, and `imdb_id` per `https://theintrodb.org/docs`.
/// All network and parse errors degrade silently to [MediaSegments.empty] so
/// an outage or missing entry never interferes with playback.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'introdb_models.dart';

class IntroDbClient {
  IntroDbClient({Dio? dio}) : _dio = dio ?? createDio();

  static const String baseUrl = 'https://api.theintrodb.org/v4';

  final Dio _dio;

  /// In-memory session cache keyed by `type:tmdbId:season:episode`.
  final Map<String, Future<MediaSegments>> _cache = {};

  static Dio createDio() => Dio(
        BaseOptions(
          baseUrl: baseUrl,
          connectTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 8),
          headers: const {
            'accept': 'application/json',
          },
        ),
      );

  /// Fetches skip segments for a movie or TV episode, deduplicating in-flight
  /// and completed lookups per session.
  Future<MediaSegments> getMediaSegments({
    required String type,
    required int tmdbId,
    int? tvdbId,
    String? imdbId,
    int? season,
    int? episode,
    int? durationMs,
    String mapping = 'default',
  }) {
    final isTv = type == 'tv';
    final s = isTv ? (season ?? 1) : 0;
    final e = isTv ? (episode ?? 1) : 0;
    final key = '$type:$tmdbId:$s:$e';

    return _cache.putIfAbsent(
      key,
      () => _fetch(
        type: type,
        tmdbId: tmdbId,
        tvdbId: tvdbId,
        imdbId: imdbId,
        season: isTv ? s : null,
        episode: isTv ? e : null,
        durationMs: durationMs,
        mapping: mapping,
      ),
    );
  }

  void clearCache() => _cache.clear();

  Future<MediaSegments> _fetch({
    required String type,
    required int tmdbId,
    int? tvdbId,
    String? imdbId,
    int? season,
    int? episode,
    int? durationMs,
    required String mapping,
  }) async {
    final params = <String, dynamic>{
      'tmdb_id': tmdbId,
      if (tvdbId != null && tvdbId > 0) 'tvdb_id': tvdbId,
      if (imdbId != null && imdbId.isNotEmpty) 'imdb_id': imdbId,
      if (season != null && season > 0) 'season': season,
      if (episode != null && episode > 0) 'episode': episode,
      if (durationMs != null && durationMs > 0) 'duration_ms': durationMs,
      if (type == 'tv' && mapping.isNotEmpty) 'mapping': mapping,
    };

    try {
      final res = await _dio.get<Map<String, dynamic>>(
        '/media',
        queryParameters: params,
      );
      final data = res.data;
      if (data == null) return MediaSegments.empty;
      final parsed = MediaSegments.fromJson(data);
      log(
        'introdb: $type/$tmdbId${season != null ? ' S${season}E$episode' : ''} -> '
        'recap=${parsed.recap.length} intro=${parsed.intro.length} '
        'credits=${parsed.credits.length} preview=${parsed.preview.length}',
      );
      return parsed;
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if (code == 404) {
        log(
          'introdb: no segments (404) for $type/$tmdbId'
          '${season != null ? ' S${season}E$episode' : ''}',
        );
      } else {
        log('introdb: request failed (${code ?? e.type.name}): ${e.message}');
      }
      return MediaSegments.empty;
    } catch (e) {
      log('introdb: unexpected error: $e');
      return MediaSegments.empty;
    }
  }
}
