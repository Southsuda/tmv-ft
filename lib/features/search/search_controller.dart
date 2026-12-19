/// Search — port of `ui/screens/search/SearchViewModel.kt`.
///
/// Plain `ChangeNotifier` rather than a Riverpod notifier so the debounce is
/// testable in isolation (the screen owns one instance via `initState`).
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/models/tmdb_models.dart';
import '../../data/repo/catalog_rules.dart';
import '../../data/repo/catalog_source.dart';
import '../../shared/logger.dart';

@immutable
class SearchState {
  const SearchState({
    this.query = '',
    this.results = const [],
    this.recommendations = const [],
    this.isSearching = false,
    this.hasSearched = false,
    this.error,
  });

  final String query;
  final List<TmdbItem> results;

  /// Trending, shown while the query is empty ("Recommended for You").
  final List<TmdbItem> recommendations;
  final bool isSearching;
  final bool hasSearched;
  final String? error;

  /// What the list renders: results once a query is active, else recommendations.
  List<TmdbItem> get visible => query.isEmpty ? recommendations : results;

  SearchState copyWith({
    String? query,
    List<TmdbItem>? results,
    List<TmdbItem>? recommendations,
    bool? isSearching,
    bool? hasSearched,
    String? error,
  }) =>
      SearchState(
        query: query ?? this.query,
        results: results ?? this.results,
        recommendations: recommendations ?? this.recommendations,
        isSearching: isSearching ?? this.isSearching,
        hasSearched: hasSearched ?? this.hasSearched,
        error: error ?? this.error,
      );
}

class CatalogSearchController extends ChangeNotifier {
  CatalogSearchController(this._source);

  final CatalogSource _source;

  SearchState _state = const SearchState();
  SearchState get state => _state;

  Timer? _debounce;
  int _requestId = 0;

  void disposeController() => _debounce?.cancel();

  /// Trending, loaded once (Kotlin `init { fetchRecommendations() }`).
  Future<void> loadRecommendations() async {
    if (_state.recommendations.isNotEmpty) return;
    try {
      final res = await _source.getTrending();
      _emit(_state.copyWith(
        recommendations: filterSearchResults(res.results),
      ));
      log('search recommendations loaded: ${_state.recommendations.length} items');
    } catch (e) {
      log('search recommendations failed: $e');
    }
  }

  void onQueryChanged(String query) {
    _state = _state.copyWith(query: query, error: null);

    // Under 2 characters: clear results entirely, nothing is searched.
    if (query.length < kSearchMinChars) {
      _debounce?.cancel();
      _requestId++; // invalidate any in-flight response
      log('search query "$query" < $kSearchMinChars chars -> cleared');
      _emit(_state.copyWith(results: const [], hasSearched: false, isSearching: false));
      return;
    }

    _debounce?.cancel();
    _debounce = Timer(kSearchDebounce, () => _run(query));
    _emit(_state);
  }

  Future<void> _run(String query) async {
    final id = ++_requestId;
    _emit(_state.copyWith(isSearching: true));
    try {
      final res = await _source.searchMulti(query);
      if (id != _requestId) return; // a newer keystroke won
      final filtered = filterSearchResults(res.results);
      log('search "$query" -> ${res.results.length} raw, '
          '${filtered.length} after movie/tv + dedupe');
      _emit(_state.copyWith(
        results: filtered,
        isSearching: false,
        hasSearched: true,
      ));
    } catch (e) {
      if (id != _requestId) return;
      log('search "$query" failed: $e');
      _emit(_state.copyWith(
        isSearching: false,
        hasSearched: true,
        error: '$e',
      ));
    }
  }

  /// Deep-link entry (`/search?q=…`): sets the query and searches immediately.
  Future<void> submitNow(String query) async {
    _debounce?.cancel();
    _state = _state.copyWith(query: query);
    notifyListeners();
    if (query.length < kSearchMinChars) {
      _emit(_state.copyWith(results: const [], hasSearched: false));
      return;
    }
    await _run(query);
  }

  void _emit(SearchState next) {
    _state = next;
    notifyListeners();
  }
}
