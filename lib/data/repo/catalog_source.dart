/// The slice of TMDB the catalog screens need.
///
/// `MovieRepository` implements it; tests substitute a fake so Search and
/// Discover can be exercised without Dio or Drift.
library;

import '../models/tmdb_models.dart';

abstract class CatalogSource {
  Future<TmdbListResponse> getTrending();

  Future<TmdbListResponse> searchMulti(String query);

  Future<TmdbListResponse> getDiscoverMovies({
    String? genres,
    String? sortBy,
    String? fromYear,
    String? toYear,
    int page = 1,
  });

  Future<TmdbListResponse> getDiscoverTv({
    String? genres,
    String? sortBy,
    String? fromYear,
    String? toYear,
    int page = 1,
  });

  Future<List<Genre>> getGenres(String type);
}
