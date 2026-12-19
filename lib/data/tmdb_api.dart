/// TMDB client — the same 14 endpoints as `TmdbApi.kt`, with the same query
/// parameters (notably `language=en-US` and `include_adult=false`).
library;

import 'package:dio/dio.dart';

import '../core/config.dart';
import 'models/tmdb_models.dart';

class TmdbApi {
  TmdbApi(this._dio);

  final Dio _dio;

  static Dio createDio() {
    final dio = Dio(BaseOptions(
      baseUrl: AppConfig.tmdbBaseUrl,
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 20),
      headers: {
        'Authorization': 'Bearer ${AppConfig.tmdbToken}',
        'accept': 'application/json',
      },
    ));
    // HostFailoverInterceptor equivalent will live here when mirror hosts are
    // needed for images/badges (P4). TMDB itself needs no failover.
    return dio;
  }

  // ── Home rows ─────────────────────────────────────────────────────────────
  Future<TmdbListResponse> getTrending() =>
      _get('/trending/all/week', {'language': 'en-US'});

  Future<TmdbListResponse> getTopRatedMovies() =>
      _get('/movie/top_rated', {'language': 'en-US', 'page': 1});

  Future<TmdbListResponse> getPopularTv() =>
      _get('/tv/popular', {'language': 'en-US', 'page': 1});

  Future<TmdbListResponse> getDiscoverTv({
    String? genres,
    String? sortBy,
    String? fromYear,
    String? toYear,
    int page = 1,
  }) =>
      _get('/discover/tv', {
        if (genres != null) 'with_genres': genres,
        if (sortBy != null) 'sort_by': sortBy,
        if (fromYear != null) 'first_air_date.gte': fromYear,
        if (toYear != null) 'first_air_date.lte': toYear,
        'include_adult': false,
        'language': 'en-US',
        'page': page,
      });

  Future<TmdbListResponse> getDiscoverMovies({
    String? genres,
    String? sortBy,
    String? fromYear,
    String? toYear,
    int page = 1,
  }) =>
      _get('/discover/movie', {
        if (genres != null) 'with_genres': genres,
        if (sortBy != null) 'sort_by': sortBy,
        if (fromYear != null) 'primary_release_date.gte': fromYear,
        if (toYear != null) 'primary_release_date.lte': toYear,
        'include_adult': false,
        'language': 'en-US',
        'page': page,
      });

  Future<List<Genre>> getGenres(String type) async {
    final res = await _dio.get<Map<String, dynamic>>('/genre/$type/list',
        queryParameters: {'language': 'en-US'});
    return (res.data?['genres'] as List? ?? [])
        .map((e) => Genre.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  // ── Details ───────────────────────────────────────────────────────────────
  Future<MovieDetailResponse> getMovieDetails(int id) async {
    final res = await _dio.get<Map<String, dynamic>>('/movie/$id',
        queryParameters: {'language': 'en-US', 'append_to_response': 'release_dates,keywords'});
    return MovieDetailResponse.fromJson(res.data!);
  }

  Future<MovieDetailResponse> getTvDetails(int id) async {
    final res = await _dio.get<Map<String, dynamic>>('/tv/$id',
        queryParameters: {'language': 'en-US', 'append_to_response': 'content_ratings,keywords'});
    return MovieDetailResponse.fromJson(res.data!);
  }

  Future<CreditsResponse> getCredits(String type, int id) async {
    if (type == 'tv') {
      try {
        final res = await _dio.get<Map<String, dynamic>>('/tv/$id/aggregate_credits',
            queryParameters: {'language': 'en-US'});
        if (res.data != null) {
          return CreditsResponse.fromJson(res.data!);
        }
      } catch (_) {}
    }
    final res = await _dio.get<Map<String, dynamic>>('/$type/$id/credits',
        queryParameters: {'language': 'en-US'});
    return CreditsResponse.fromJson(res.data!);
  }

  Future<TmdbListResponse> getRecommendations(String type, int id) =>
      _get('/$type/$id/recommendations', {'language': 'en-US'});

  Future<TmdbListResponse> getSimilar(String type, int id) =>
      _get('/$type/$id/similar', {'language': 'en-US'});

  Future<TmdbListResponse> searchMulti(String query) =>
      _get('/search/multi', {'query': query, 'language': 'en-US'});

  Future<CollectionResponse> getCollection(int id) async {
    final res = await _dio.get<Map<String, dynamic>>('/collection/$id',
        queryParameters: {'language': 'en-US'});
    return CollectionResponse.fromJson(res.data!);
  }

  Future<SeasonDetails> getSeasonDetails(int tvId, int season) async {
    final res = await _dio.get<Map<String, dynamic>>('/tv/$tvId/season/$season',
        queryParameters: {'language': 'en-US'});
    return SeasonDetails.fromJson(res.data!);
  }

  /// Per-title logo art (`logos` on the images endpoint).
  ///
  /// Picks transparent PNGs only — Flutter cannot render SVG without
  /// `flutter_svg` — preferring English artwork, then the best-voted wide
  /// (banner-shaped) candidate. Returns a TMDB `file_path` or null.
  Future<String?> getTitleLogo(String type, int id) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        '/$type/$id/images',
        queryParameters: {'include_image_language': 'en,null'},
      );
      final raw = res.data?['logos'];
      if (raw is! List) return null;

      final candidates = <Map<String, dynamic>>[];
      for (final entry in raw) {
        if (entry is! Map) continue;
        final path = entry['file_path']?.toString() ?? '';
        if (!path.toLowerCase().endsWith('.png')) continue;
        final aspect = (entry['aspect_ratio'] as num?)?.toDouble() ?? 0;
        // Badge-shaped art (square-ish) is not a wordmark.
        if (aspect > 0 && aspect < 1.4) continue;
        candidates.add(Map<String, dynamic>.from(entry));
      }
      if (candidates.isEmpty) return null;

      candidates.sort((a, b) {
        final aEn = (a['iso_639_1'] == 'en') ? 1 : 0;
        final bEn = (b['iso_639_1'] == 'en') ? 1 : 0;
        if (aEn != bEn) return bEn - aEn;
        final av = (a['vote_average'] as num?)?.toDouble() ?? 0;
        final bv = (b['vote_average'] as num?)?.toDouble() ?? 0;
        if (av != bv) return bv.compareTo(av);
        final aw = (a['width'] as num?)?.toInt() ?? 0;
        final bw = (b['width'] as num?)?.toInt() ?? 0;
        return bw.compareTo(aw);
      });
      return candidates.first['file_path']?.toString();
    } catch (_) {
      return null;
    }
  }

  /// Textless vertical poster (`posters` with `iso_639_1 == null`) for the
  /// Home Billboard so it doesn't show a baked-in title behind `TitleLogo`.
  Future<String?> getCleanPoster(String type, int id) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        '/$type/$id/images',
        queryParameters: {'include_image_language': 'null'},
      );
      final raw = res.data?['posters'];
      if (raw is! List) return null;

      final candidates = <Map<String, dynamic>>[];
      for (final entry in raw) {
        if (entry is! Map) continue;
        if (entry['iso_639_1'] != null) continue;
        final path = entry['file_path']?.toString() ?? '';
        if (path.isEmpty) continue;
        candidates.add(Map<String, dynamic>.from(entry));
      }
      if (candidates.isEmpty) return null;

      candidates.sort((a, b) {
        final av = (a['vote_average'] as num?)?.toDouble() ?? 0;
        final bv = (b['vote_average'] as num?)?.toDouble() ?? 0;
        if (av != bv) return bv.compareTo(av);
        final aw = (a['width'] as num?)?.toInt() ?? 0;
        final bw = (b['width'] as num?)?.toInt() ?? 0;
        return bw.compareTo(aw);
      });
      return candidates.first['file_path']?.toString();
    } catch (_) {
      return null;
    }
  }

  Future<ExternalIds> getExternalIds(String type, int id) async {
    try {
      final res = await _dio.get<Map<String, dynamic>>('/$type/$id/external_ids');
      final data = res.data;
      if (data == null) return ExternalIds.empty;
      return ExternalIds.fromJson(data);
    } catch (_) {
      return ExternalIds.empty;
    }
  }

  Future<String?> getImdbId(String type, int id) async {
    final ids = await getExternalIds(type, id);
    return ids.imdbId;
  }

  Future<TmdbListResponse> _get(String path, Map<String, dynamic> q) async {
    final res = await _dio.get<Map<String, dynamic>>(path, queryParameters: q);
    return TmdbListResponse.fromJson(res.data!);
  }
}
