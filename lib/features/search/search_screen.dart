/// Search — port of `ui/screens/search/SearchScreen.kt` + `SearchViewModel.kt`.
///
/// 500 ms debounce, 2-character minimum, `search/multi` filtered to movie/TV,
/// and trending shown as "Recommended for You" while the box is empty.
library;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../core/media/app_image_cache.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import 'tv_search_screen.dart';
import '../../core/providers.dart';
import '../../data/models/tmdb_models.dart';
import 'search_controller.dart';

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key, this.initialQuery});

  /// Set when arriving from `/search?q=…` (also how the emulator self-check
  /// types into a focused field without pixel-tapping).
  final String? initialQuery;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  late final CatalogSearchController _controller;
  final _field = TextEditingController();
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _controller = CatalogSearchController(ref.read(catalogSourceProvider));
    _controller.addListener(_onChange);
    _controller.loadRecommendations();
    final q = widget.initialQuery;
    if (q != null && q.isNotEmpty) {
      _field.text = q;
      _controller.submitNow(q);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onChange);
    _controller.disposeController();
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    // TV gets its own surface (turn 4 of the port plan); the phone below is
    // untouched.
    if (ref.watch(isTvProvider)) {
      return TvSearchScreen(initialQuery: widget.initialQuery);
    }
    final state = _controller.state;
    final showRecommendationsHeader = state.query.isEmpty && state.recommendations.isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Search'),
        leading: context.canPop()
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => context.pop(),
              )
            : null,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: TextField(
              controller: _field,
              focusNode: _focus,
              autofocus: widget.initialQuery != null,
              onChanged: _controller.onQueryChanged,
              maxLines: 1,
              style: const TextStyle(color: kTextMain),
              decoration: InputDecoration(
                hintText: 'Search movies & TV shows...',
                hintStyle: const TextStyle(color: kTextVeryMuted),
                prefixIcon: const Icon(Icons.search, color: kTextMuted),
                filled: true,
                fillColor: kBackgroundCard,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Expanded(
            child: Builder(
              builder: (context) {
                if (state.isSearching) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (state.hasSearched && state.results.isEmpty) {
                  return const Center(
                    child: Text('No results found.',
                        style: TextStyle(color: kTextMuted)),
                  );
                }
                final items = state.visible;
                return ListView.separated(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  itemCount: items.length + (showRecommendationsHeader ? 1 : 0),
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (_, i) {
                    if (showRecommendationsHeader) {
                      if (i == 0) {
                        return const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Text('✨ Recommended for You',
                              style: TextStyle(
                                  fontSize: 18, fontWeight: FontWeight.bold)),
                        );
                      }
                      return _ResultRow(item: items[i - 1]);
                    }
                    return _ResultRow(item: items[i]);
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// One search hit — poster + title + "Movie • year" + rating (SearchScreen.kt).
class _ResultRow extends StatelessWidget {
  const _ResultRow({required this.item});

  final TmdbItem item;

  @override
  Widget build(BuildContext context) {
    final type = item.resolvedMediaType;
    return InkWell(
      onTap: () => context.push('/details/${item.id}/$type'),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        decoration: BoxDecoration(
          color: kBackgroundCard,
          borderRadius: BorderRadius.circular(12),
        ),
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 60,
                height: 90,
                child: item.posterPath == null
                    ? Container(
                        color: kBackgroundDark,
                        child: const Icon(Icons.movie_outlined,
                            color: kTextVeryMuted),
                      )
                    : CachedNetworkImage(
                        cacheManager: AppImageCacheManager.instance,
                        memCacheWidth: 360,
                        imageUrl: item.posterUrl,
                        fit: BoxFit.cover,
                        placeholder: (_, __) =>
                            Container(color: kBackgroundDark),
                      ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 15)),
                  const SizedBox(height: 4),
                  Text(
                    '${type == 'tv' ? 'TV Show' : 'Movie'} • ${item.displayYear}',
                    style: const TextStyle(fontSize: 12, color: kTextMuted),
                  ),
                  const SizedBox(height: 4),
                  Text(item.displayRating,
                      style: const TextStyle(
                          fontSize: 12,
                          color: kGreenMatch,
                          fontWeight: FontWeight.bold)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
