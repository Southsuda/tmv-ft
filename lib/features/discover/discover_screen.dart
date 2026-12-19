/// Discover — port of `ui/screens/discover/DiscoverScreen.kt` + `DiscoverViewModel.kt`.
///
/// Type / sort / genre / year filters, an adaptive poster grid, and a
/// scroll-triggered next page that pre-loads 6 items before the end.
library;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../core/media/app_image_cache.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import 'tv_discover_screen.dart';
import '../../core/providers.dart';
import '../../data/models/tmdb_models.dart';
import '../../data/repo/catalog_rules.dart';
import 'discover_controller.dart';

class DiscoverScreen extends ConsumerStatefulWidget {
  const DiscoverScreen({super.key, this.type, this.sort, this.genre});

  final String? type;
  final String? sort;
  final String? genre;

  @override
  ConsumerState<DiscoverScreen> createState() => _DiscoverScreenState();
}

class _DiscoverScreenState extends ConsumerState<DiscoverScreen> {
  late final DiscoverController _controller;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _controller = DiscoverController(
      ref.read(catalogSourceProvider),
      type: widget.type ?? 'movie',
      sort: widget.sort ?? 'popularity.desc',
      genre: widget.genre,
    );
    _controller.addListener(_onChange);
    _scroll.addListener(_maybeLoadMore);
    _controller.start();
  }

  @override
  void dispose() {
    _controller.removeListener(_onChange);
    _scroll.dispose();
    super.dispose();
  }

  void _onChange() {
    if (mounted) setState(() {});
    // Also re-check after the list rebuilds: if the content still does not fill
    // the viewport there is no scroll event to hook, so the next page has to be
    // requested here (Kotlin's LaunchedEffect(isScrolledToEnd) does the same).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _maybeLoadMore();
    });
  }

  /// Kotlin's `isScrolledToEnd`: within [kDiscoverPrefetchWindow] items of the
  /// end. Measured as remaining scroll distance — see [shouldPrefetchNextPage].
  void _maybeLoadMore() {
    if (!_scroll.hasClients) return;
    final s = _controller.state;
    if (s.isLoading || s.isFetchingNextPage) return;
    final pos = _scroll.position;
    if (shouldPrefetchNextPage(pos.maxScrollExtent - pos.pixels)) {
      _controller.loadNextPage();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(isTvProvider)) {
      return TvDiscoverScreen(
        initialType: widget.type,
        initialSort: widget.sort,
        initialGenre: widget.genre,
      );
    }
    final s = _controller.state;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Discover'),
        leading: context.canPop()
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => context.pop(),
              )
            : null,
      ),
      body: Column(
        children: [
          _FilterRow(controller: _controller, state: s),
          const SizedBox(height: 12),
          Expanded(child: _body(s)),
        ],
      ),
    );
  }

  Widget _body(DiscoverState s) {
    if (s.isLoading && s.items.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (s.error != null && s.items.isEmpty) {
      return Center(
        child: Text('Failed to load content.\n${s.error}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.redAccent)),
      );
    }
    if (s.items.isEmpty) {
      return const Center(
        child: Text('No results found.', style: TextStyle(color: kTextMuted)),
      );
    }
    return GridView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 140,
        crossAxisSpacing: 12,
        mainAxisSpacing: 16,
        childAspectRatio: 0.56,
      ),
      itemCount: s.items.length + (s.isFetchingNextPage ? 1 : 0),
      itemBuilder: (_, i) {
        if (i >= s.items.length) {
          return const Center(
            child: SizedBox(
                width: 28, height: 28, child: CircularProgressIndicator()),
          );
        }
        final item = s.items[i];
        return _PosterCard(
          item: item,
          onTap: () =>
              context.push('/details/${item.id}/${item.resolvedMediaType}'),
        );
      },
    );
  }
}

class _PosterCard extends StatelessWidget {
  const _PosterCard({required this.item, required this.onTap});

  final TmdbItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: double.infinity,
                child: item.posterPath == null
                    ? Container(color: kBackgroundCard)
                    : CachedNetworkImage(
                        cacheManager: AppImageCacheManager.instance,
                        memCacheWidth: 360,
                        imageUrl: item.posterUrl,
                        fit: BoxFit.cover,
                        placeholder: (_, __) =>
                            Container(color: kBackgroundCard),
                      ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(item.displayTitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: kTextMuted)),
        ],
      ),
    );
  }
}

/// The four filter dropdowns — `FilterRow` / `FilterChipDropdown` in Kotlin.
class _FilterRow extends StatelessWidget {
  const _FilterRow({required this.controller, required this.state});

  final DiscoverController controller;
  final DiscoverState state;

  @override
  Widget build(BuildContext context) {
    final genreLabel = _genreName(state) ?? 'All Genres';

    final yearLabel = state.fromYear == null
        ? 'All Years'
        : (state.fromYear == state.toYear ? state.fromYear! : '${state.fromYear}+');

    final years = <MapEntry<String, String?>>[
      const MapEntry('All Years', null),
      for (var y = DateTime.now().year; y >= 1900; y--)
        MapEntry('$y', '$y'),
    ];

    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          _Dropdown(
            label: state.type == 'movie' ? 'Movies' : 'Series',
            selected: state.type,
            options: const [
              MapEntry('Movies', 'movie'),
              MapEntry('Series', 'tv'),
            ],
            onSelect: (v) => v == null ? null : controller.setType(v),
          ),
          const SizedBox(width: 8),
          _Dropdown(
            label: discoverSortLabel(state.sortBy),
            selected: state.sortBy,
            options: [
              for (final e in kDiscoverSortLabels.entries) MapEntry(e.value, e.key),
            ],
            onSelect: (v) => v == null ? null : controller.setSortBy(v),
          ),
          const SizedBox(width: 8),
          _Dropdown(
            label: genreLabel,
            selected: state.selectedGenre,
            options: [
              const MapEntry('All Genres', null),
              for (final g in state.genres) MapEntry(g.name, g.id.toString()),
            ],
            onSelect: controller.setGenre,
          ),
          const SizedBox(width: 8),
          _Dropdown(
            label: yearLabel,
            selected: state.fromYear,
            options: years,
            onSelect: controller.setYear,
          ),
        ],
      ),
    );
  }
}

/// The genre dropdown label — resolved from the loaded genre list, falling back
/// to "All Genres" (Kotlin: `state.genres.find { … }?.name ?: "All Genres"`).
String? _genreName(DiscoverState state) {
  for (final g in state.genres) {
    if (g.id.toString() == state.selectedGenre) return g.name;
  }
  return null;
}

class _Dropdown extends StatelessWidget {
  const _Dropdown({
    required this.label,
    required this.selected,
    required this.options,
    required this.onSelect,
  });

  final String label;
  final String? selected;
  final List<MapEntry<String, String?>> options;
  final void Function(String? value) onSelect;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String?>(
      tooltip: label,
      color: kBackgroundCard,
      onSelected: onSelect,
      itemBuilder: (_) => [
        for (final o in options)
          PopupMenuItem<String?>(
            value: o.value,
            child: Text(
              o.key,
              style: TextStyle(
                color: o.value == selected ? kPrimaryAccent : kTextMain,
                fontWeight:
                    o.value == selected ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(
          children: [
            Text(label, style: const TextStyle(fontSize: 14)),
            const SizedBox(width: 4),
            const Icon(Icons.arrow_drop_down, size: 18),
          ],
        ),
      ),
    );
  }
}
