/// Discover — port of `DiscoverViewModel.kt`.
///
/// `type`/`sortBy`/`selectedGenre` start from the route args (`View All` on a
/// Home row passes them), genres reload per type, and paging dedupes on
/// `${id}_${resolvedMediaType}`.
library;

import 'package:flutter/foundation.dart';

import '../../data/models/tmdb_models.dart';
import '../../data/repo/catalog_rules.dart';
import '../../data/repo/catalog_source.dart';
import '../../shared/logger.dart';

@immutable
class DiscoverState {
  const DiscoverState({
    this.items = const [],
    this.genres = const [],
    this.type = 'movie',
    this.sortBy = 'popularity.desc',
    this.selectedGenre,
    this.fromYear,
    this.toYear,
    this.page = 1,
    this.totalPages = 1,
    this.isLoading = true,
    this.isFetchingNextPage = false,
    this.error,
  });

  final List<TmdbItem> items;
  final List<Genre> genres;
  final String type;
  final String sortBy;
  final String? selectedGenre;
  final String? fromYear;
  final String? toYear;
  final int page;
  final int totalPages;
  final bool isLoading;
  final bool isFetchingNextPage;
  final String? error;

  DiscoverState copyWith({
    List<TmdbItem>? items,
    List<Genre>? genres,
    String? type,
    String? sortBy,
    String? selectedGenre,
    bool clearGenre = false,
    String? fromYear,
    bool clearYears = false,
    String? toYear,
    int? page,
    int? totalPages,
    bool? isLoading,
    bool? isFetchingNextPage,
    String? error,
  }) =>
      DiscoverState(
        items: items ?? this.items,
        genres: genres ?? this.genres,
        type: type ?? this.type,
        sortBy: sortBy ?? this.sortBy,
        selectedGenre: clearGenre ? null : (selectedGenre ?? this.selectedGenre),
        fromYear: clearYears ? null : (fromYear ?? this.fromYear),
        toYear: clearYears ? null : (toYear ?? this.toYear),
        page: page ?? this.page,
        totalPages: totalPages ?? this.totalPages,
        isLoading: isLoading ?? this.isLoading,
        isFetchingNextPage: isFetchingNextPage ?? this.isFetchingNextPage,
        error: error,
      );
}

class DiscoverController extends ChangeNotifier {
  DiscoverController(
    this._source, {
    String type = 'movie',
    String sort = 'popularity.desc',
    String? genre,
  }) : _state = DiscoverState(type: type, sortBy: sort, selectedGenre: genre);

  final CatalogSource _source;

  DiscoverState _state;
  DiscoverState get state => _state;

  /// Mirrors the Kotlin `init`: load genres, then page 1.
  Future<void> start() async {
    log('discover start type=${_state.type} sort=${_state.sortBy} '
        'genre=${_state.selectedGenre}');
    await _loadGenres();
    await _fetch(reset: true);
  }

  Future<void> _loadGenres() async {
    try {
      final genres = await _source.getGenres(_state.type);
      _emit(_state.copyWith(genres: genres));
      log('discover genres(${_state.type}): ${genres.length}');
    } catch (e) {
      log('discover genres(${_state.type}) failed: $e');
    }
  }

  Future<void> setType(String type) async {
    if (_state.type == type) return;
    // Genre belongs to the previous type — drop it, and reload the genre list.
    _emit(_state.copyWith(type: type, genres: const [], clearGenre: true));
    await _loadGenres();
    await _fetch(reset: true);
  }

  Future<void> setSortBy(String sortBy) async {
    if (_state.sortBy == sortBy) return;
    _emit(_state.copyWith(sortBy: sortBy));
    await _fetch(reset: true);
  }

  Future<void> setGenre(String? genreId) async {
    if (_state.selectedGenre == genreId) return;
    _emit(_state.copyWith(selectedGenre: genreId, clearGenre: genreId == null));
    await _fetch(reset: true);
  }

  Future<void> setYear(String? year) async {
    _emit(_state.copyWith(fromYear: year, toYear: year, clearYears: year == null));
    await _fetch(reset: true);
  }

  Future<void> loadNextPage() async {
    if (!canLoadNextPage(
      page: _state.page,
      totalPages: _state.totalPages,
      isLoading: _state.isLoading,
      isFetchingNextPage: _state.isFetchingNextPage,
    )) {
      return;
    }
    _emit(_state.copyWith(isFetchingNextPage: true));
    await _fetch(reset: false, targetPage: _state.page + 1);
  }

  Future<void> _fetch({required bool reset, int targetPage = 1}) async {
    if (reset) {
      _emit(_state.copyWith(
          isLoading: true, error: null, page: 1, items: const []));
    }
    try {
      final page = reset ? 1 : targetPage;
      final res = _state.type == 'movie'
          ? await _source.getDiscoverMovies(
              genres: _state.selectedGenre,
              sortBy: _state.sortBy,
              fromYear: yearStart(_state.fromYear),
              toYear: yearEnd(_state.toYear),
              page: page,
            )
          : await _source.getDiscoverTv(
              genres: _state.selectedGenre,
              sortBy: _state.sortBy,
              fromYear: yearStart(_state.fromYear),
              toYear: yearEnd(_state.toYear),
              page: page,
            );

      final merged = reset
          ? mergeDiscoverPage(const [], res.results)
          : mergeDiscoverPage(_state.items, res.results);
      final dropped = (reset ? res.results.length : _state.items.length + res.results.length) -
          merged.length;
      log('discover page ${res.page}/${res.totalPages} ${_state.type} '
          'sort=${_state.sortBy} genre=${_state.selectedGenre} year=${_state.fromYear} '
          '-> +${res.results.length} items, ${merged.length} total, '
          '$dropped deduped');

      _emit(_state.copyWith(
        items: merged,
        page: res.page,
        totalPages: res.totalPages,
        isLoading: false,
        isFetchingNextPage: false,
      ));
    } catch (e) {
      log('discover fetch failed (page $targetPage): $e');
      _emit(_state.copyWith(
        isLoading: false,
        isFetchingNextPage: false,
        error: '$e',
      ));
    }
  }

  void _emit(DiscoverState next) {
    _state = next;
    notifyListeners();
  }
}
