/// Discover, at 10 feet: the same `DiscoverController`, a grid instead of a
/// scrolling list, and the four filter dropdowns turned into focusable dialogs.
///
/// Paging rule unchanged — `shouldPrefetchNextPage` is pixel-based, so it works
/// with DPAD exactly as it does with a fling: holding DOWN at the bottom edge
/// chains pages. The grid also asks for the next page when focus reaches the
/// last two rows, because on a TV the trigger is *focus*, not scroll momentum.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/providers.dart';
import '../../data/repo/catalog_rules.dart';
import '../../shared/logger.dart';
import '../../shared/tv_widgets.dart';
import 'discover_controller.dart';

class TvDiscoverScreen extends ConsumerStatefulWidget {
  const TvDiscoverScreen({super.key, this.initialType, this.initialSort, this.initialGenre});

  final String? initialType;
  final String? initialSort;
  final String? initialGenre;

  @override
  ConsumerState<TvDiscoverScreen> createState() => _TvDiscoverScreenState();
}

class _TvDiscoverScreenState extends ConsumerState<TvDiscoverScreen> {
  late final DiscoverController _controller;
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _controller = DiscoverController(
      ref.read(catalogSourceProvider),
      type: widget.initialType ?? 'movie',
      sort: widget.initialSort ?? 'popularity.desc',
      genre: widget.initialGenre,
    );
    _controller.addListener(_onChange);
    _controller.start();
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    // Re-check after every rebuild: content shorter than the viewport produces
    // no scroll notification at all.
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybePrefetch());
  }

  void _maybePrefetch() {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    // Same pixel rule the phone uses, just a wider row extent for 6 columns.
    final remaining = p.maxScrollExtent - p.pixels;
    if (shouldPrefetchNextPage(remaining, rowExtent: 300, columns: 6)) {
      _controller.loadNextPage();
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onChange);
    _controller.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _pick<T>({
    required String title,
    required List<MapEntry<String, T>> options,
    required T? selected,
    required void Function(T) onPick,
  }) async {
    final choice = await showTvChoiceDialog<T>(
      context,
      title: title,
      choices: [
        for (final o in options)
          TvChoice<T>(
            label: o.key,
            value: o.value,
            selected: o.value == selected,
          ),
      ],
    );
    if (choice != null) onPick(choice);
  }

  @override
  Widget build(BuildContext context) {
    final s = _controller.state;

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                s.type == 'tv' ? 'TV Shows' : 'Movies',
                style: TvText.section,
              ),
              const Spacer(),
              Text('page ${s.page}/${s.totalPages}', style: TvText.caption),
            ],
          ),
          const SizedBox(height: 12),
          // Filters: four focusable chips, each opening a focusable dialog.
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                TvButton(
                  label: s.type == 'movie' ? 'Movies' : 'Series',
                  focusId: 'filter:type',
                  autofocus: true,
                  onSelect: () => _pick<String>(
                    title: 'Type',
                    options: const [
                      MapEntry('Movies', 'movie'),
                      MapEntry('Series', 'tv'),
                    ],
                    selected: s.type,
                    onPick: _controller.setType,
                  ),
                ),
                const SizedBox(width: 12),
                TvButton(
                  label: discoverSortLabel(s.sortBy),
                  focusId: 'filter:sort',
                  onSelect: () => _pick<String>(
                    title: 'Sort by',
                    options: const [
                      MapEntry('Popularity', 'popularity.desc'),
                      MapEntry('Rating', 'vote_average.desc'),
                      MapEntry('Newest', 'primary_release_date.desc'),
                    ],
                    selected: s.sortBy,
                    onPick: _controller.setSortBy,
                  ),
                ),
                const SizedBox(width: 12),
                TvButton(
                  label: _genreLabel(s),
                  focusId: 'filter:genre',
                  onSelect: () => _pick<String>(
                    title: 'Genre',
                    options: [
                      const MapEntry('All genres', ''),
                      for (final g in s.genres) MapEntry(g.name, g.id.toString()),
                    ],
                    selected: s.selectedGenre ?? '',
                    onPick: (v) => _controller.setGenre(v.isEmpty ? null : v),
                  ),
                ),
                const SizedBox(width: 12),
                TvButton(
                  label: s.fromYear == null ? 'Any year' : '${s.fromYear}+',
                  focusId: 'filter:year',
                  onSelect: () => _pick<String>(
                    title: 'Year',
                    options: const [
                      MapEntry('Any year', ''),
                      MapEntry('2026+', '2026'),
                      MapEntry('2020+', '2020'),
                      MapEntry('2010+', '2010'),
                      MapEntry('2000+', '2000'),
                      MapEntry('1990+', '1990'),
                    ],
                    selected: s.fromYear ?? '',
                    onPick: (v) => _controller.setYear(v.isEmpty ? null : v),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Expanded(
            child: s.isLoading
                ? const Center(child: CircularProgressIndicator())
                : s.error != null
                    ? Center(child: Text('Failed: ${s.error}', style: TvText.muted))
                    : GridView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.only(bottom: 24),
                        gridDelegate:
                            const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 6,
                          mainAxisSpacing: 18,
                          crossAxisSpacing: 16,
                          childAspectRatio: 0.58,
                        ),
                        itemCount: s.items.length,
                        itemBuilder: (context, i) {
                          final item = s.items[i];
                          // Focus near the end of the page is this screen's
                          // paging trigger (DPAD has no momentum to measure).
                          if (i >= s.items.length - 12) {
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              _controller.loadNextPage();
                            });
                          }
                          return TvGridCard(
                            item: item,
                            focusId: 'discover:${item.id}',
                            onSelect: (it) =>
                                _open(context, it.id, it.resolvedMediaType),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  String _genreLabel(DiscoverState s) {
    if (s.selectedGenre == null) return 'All genres';
    for (final g in s.genres) {
      if (g.id.toString() == s.selectedGenre) return g.name;
    }
    return 'All genres';
  }

  void _open(BuildContext context, int id, String type) {
    log('tv discover open: $id/$type');
    context.push('/details/$id/$type');
  }
}
