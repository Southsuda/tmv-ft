/// Home, at 10 feet — redesigned to match the Netflix TV reference
/// (`homepage_movie.jpg`, `homepage_tv.jpg`, `continuewatchingmovie.jpg`,
/// `continuewatchingtv.jpg`).
///
/// Layout on the 960×540 dp TV canvas:
/// * Top 272 dp: Dynamic Focused-Item Hero (right-aligned backdrop with smooth
///   left + bottom black fades, left-aligned Title Logo wordmark, metadata +
///   micro-badges, synopsis, and Continue Watching inline progress + remaining
///   time when a CW card is focused).
/// * Bottom 268 dp: Vertically locked caption-less 2:3 poster rails (112×168 dp,
///   3 dp crisp white focus ring) with left-anchored horizontal pivot so the
///   next row always peeks at the bottom edge.
library;

import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/providers.dart';
import '../../data/db/app_db.dart';
import '../../data/models/tmdb_models.dart';
import '../../shared/motion.dart';
import '../../shared/tv_widgets.dart';
import '../details/details_screen.dart' show detailsProvider;

sealed class _HeroFocusTarget {
  const _HeroFocusTarget();

  int get tmdbId;
  String get mediaType;
  String get title;
  String? get backdropPath;
  String? get posterPath;
  String? get overview;
  String get year;
  double get voteAverage;
}

class _CatalogHeroTarget extends _HeroFocusTarget {
  const _CatalogHeroTarget(this.item, {this.trendingRank});

  final TmdbItem item;
  final int? trendingRank;

  @override
  int get tmdbId => item.id;
  @override
  String get mediaType => item.resolvedMediaType;
  @override
  String get title => item.displayTitle;
  @override
  String? get backdropPath => item.backdropPath;
  @override
  String? get posterPath => item.posterPath;
  @override
  String? get overview => item.overview;
  @override
  String get year => item.displayYear;
  @override
  double get voteAverage => item.voteAverage;

  @override
  bool operator ==(Object other) =>
      other is _CatalogHeroTarget &&
      other.tmdbId == tmdbId &&
      other.mediaType == mediaType &&
      other.trendingRank == trendingRank;

  @override
  int get hashCode => Object.hash(tmdbId, mediaType, trendingRank);
}

class _ContinueHeroTarget extends _HeroFocusTarget {
  const _ContinueHeroTarget(this.data);

  final ContinueWatchingData data;

  @override
  int get tmdbId => data.tmdbId;
  @override
  String get mediaType => data.mediaType;
  @override
  String get title => data.title;
  @override
  String? get backdropPath => null;
  @override
  String? get posterPath => data.posterPath;
  @override
  String? get overview => data.episodeOverview;
  @override
  String get year => '';
  @override
  double get voteAverage => 0;

  @override
  bool operator ==(Object other) =>
      other is _ContinueHeroTarget &&
      other.tmdbId == tmdbId &&
      other.mediaType == mediaType &&
      other.data.progressMs == data.progressMs &&
      other.data.season == data.season &&
      other.data.episode == data.episode;

  @override
  int get hashCode =>
      Object.hash(tmdbId, mediaType, data.progressMs, data.season, data.episode);
}

class TvHomeScreen extends ConsumerStatefulWidget {
  const TvHomeScreen({super.key});

  @override
  ConsumerState<TvHomeScreen> createState() => _TvHomeScreenState();
}

class _TvHomeScreenState extends ConsumerState<TvHomeScreen> {
  static const double _rowHeight = 208;

  final ScrollController _verticalScroll = ScrollController();
  _HeroFocusTarget? _immediateTarget;
  _HeroFocusTarget? _settledTarget;
  Timer? _settleTimer;

  @override
  void dispose() {
    _settleTimer?.cancel();
    _verticalScroll.dispose();
    super.dispose();
  }

  void _onCardFocused(_HeroFocusTarget target, int rowIndex) {
    if (_immediateTarget != target) {
      setState(() => _immediateTarget = target);
      _settleTimer?.cancel();
      _settleTimer = Timer(const Duration(milliseconds: 180), () {
        if (!mounted) return;
        setState(() => _settledTarget = target);
      });
    }
    _lockRow(rowIndex);
  }

  void _lockRow(int rowIndex) {
    if (!_verticalScroll.hasClients) return;
    final pos = _verticalScroll.position;
    final targetOffset =
        (rowIndex * _rowHeight).clamp(0.0, pos.maxScrollExtent);
    if ((pos.pixels - targetOffset).abs() < 1.0) return;
    _verticalScroll.animateTo(
      targetOffset,
      duration: TvDims.revealAnim,
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final home = ref.watch(homeContentProvider);
    final continueWatching = ref.watch(continueWatchingProvider).value ??
        const <ContinueWatchingData>[];

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: home.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, size: 48, color: Colors.white24),
              const SizedBox(height: 16),
              Text('Failed to load: $e',
                  style: TvText.muted, textAlign: TextAlign.center),
              const SizedBox(height: 20),
              TvButton(
                label: 'Retry',
                primary: true,
                autofocus: true,
                onSelect: () => ref.invalidate(homeContentProvider),
              ),
            ],
          ),
        ),
        data: (content) {
          final rows = _buildRows(content, continueWatching);
          final defaultTarget = _defaultTarget(content, continueWatching);
          final activeTarget = _immediateTarget ?? defaultTarget;
          final settledTarget = _settledTarget ?? activeTarget;

          return Stack(
            fit: StackFit.expand,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    height: TvDims.homeHeroHeight,
                    child: activeTarget == null
                        ? const SizedBox.shrink()
                        : _DynamicHero(
                            immediate: activeTarget,
                            settled: settledTarget ?? activeTarget,
                          ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      controller: _verticalScroll,
                      padding: const EdgeInsets.only(bottom: 72),
                      itemCount: rows.length,
                      itemExtent: _rowHeight,
                      itemBuilder: (context, rowIndex) => _PosterRowWidget(
                        row: rows[rowIndex],
                        rowIndex: rowIndex,
                        autofocusFirst: rowIndex == 0,
                        onCardFocused: (t) => _onCardFocused(t, rowIndex),
                        onOpenDetails: (id, type) =>
                            context.push('/details/$id/$type'),
                      ),
                    ),
                  ),
                ],
              ),
              Positioned(
                right: 28,
                bottom: 10,
                child: IgnorePointer(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: kPrimaryAccent,
                          borderRadius: BorderRadius.circular(8),
                          boxShadow: const [
                            BoxShadow(
                              color: Colors.black54,
                              blurRadius: 8,
                            ),
                          ],
                        ),
                        alignment: Alignment.center,
                        child: const Text(
                          'T',
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w900,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 9),
                      const Text(
                        'TMovies',
                        style: TextStyle(
                          fontSize: 19,
                          fontWeight: FontWeight.w900,
                          letterSpacing: -0.5,
                          color: Colors.white,
                          shadows: [
                            Shadow(
                              color: Colors.black87,
                              blurRadius: 10,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  _HeroFocusTarget? _defaultTarget(
    HomeContent content,
    List<ContinueWatchingData> cw,
  ) {
    if (cw.isNotEmpty) return _ContinueHeroTarget(cw.first);
    if (content.trending.isNotEmpty) {
      return _CatalogHeroTarget(content.trending.first, trendingRank: 1);
    }
    if (content.popularTv.isNotEmpty) {
      return _CatalogHeroTarget(content.popularTv.first);
    }
    if (content.topRatedMovies.isNotEmpty) {
      return _CatalogHeroTarget(content.topRatedMovies.first);
    }
    return null;
  }

  List<_HomeRowSpec> _buildRows(
    HomeContent content,
    List<ContinueWatchingData> continueWatching,
  ) {
    final rows = <_HomeRowSpec>[];
    if (continueWatching.isNotEmpty) {
      rows.add(_HomeRowSpec.continueWatching(
        title: _cwTitle(ref),
        items: continueWatching,
      ));
    }
    if (content.trending.isNotEmpty) {
      rows.add(_HomeRowSpec.catalog(
        title: 'Trending Now',
        items: content.trending,
        isTrending: true,
      ));
    }
    if (content.popularTv.isNotEmpty) {
      rows.add(_HomeRowSpec.catalog(
        title: 'Popular TV Shows',
        items: content.popularTv,
      ));
    }
    if (content.topRatedMovies.isNotEmpty) {
      rows.add(_HomeRowSpec.catalog(
        title: 'Top Rated Movies',
        items: content.topRatedMovies,
      ));
    }
    if (content.scifiTv.isNotEmpty) {
      rows.add(_HomeRowSpec.catalog(
        title: 'Action & Adventure',
        items: content.scifiTv,
      ));
    }
    return rows;
  }

  String _cwTitle(WidgetRef ref) {
    final profiles = ref.watch(profilesProvider).value;
    final activeId = ref.watch(profileIdProvider);
    final name = profiles
        ?.where((p) => p.id == activeId)
        .map((p) => p.name)
        .firstOrNull;
    return (name == null || name.isEmpty)
        ? 'Continue Watching'
        : 'Continue Watching for $name';
  }
}

class _HomeRowSpec {
  const _HomeRowSpec.continueWatching({
    required this.title,
    required List<ContinueWatchingData> items,
  })  : cwItems = items,
        catalogItems = const [],
        isTrending = false;

  const _HomeRowSpec.catalog({
    required this.title,
    required List<TmdbItem> items,
    this.isTrending = false,
  })  : cwItems = const [],
        catalogItems = items;

  final String title;
  final List<ContinueWatchingData> cwItems;
  final List<TmdbItem> catalogItems;
  final bool isTrending;

  int get count => cwItems.isNotEmpty ? cwItems.length : catalogItems.length;
}

class _PosterRowWidget extends StatefulWidget {
  const _PosterRowWidget({
    required this.row,
    required this.rowIndex,
    required this.autofocusFirst,
    required this.onCardFocused,
    required this.onOpenDetails,
  });

  final _HomeRowSpec row;
  final int rowIndex;
  final bool autofocusFirst;
  final ValueChanged<_HeroFocusTarget> onCardFocused;
  final void Function(int id, String type) onOpenDetails;

  @override
  State<_PosterRowWidget> createState() => _PosterRowWidgetState();
}

class _PosterRowWidgetState extends State<_PosterRowWidget> {
  final ScrollController _rowScroll = ScrollController();

  @override
  void dispose() {
    _rowScroll.dispose();
    super.dispose();
  }

  void _pivotToIndex(int index) {
    if (!_rowScroll.hasClients) return;
    final pos = _rowScroll.position;
    final targetX = (index * (TvDims.homePosterW + TvDims.homeRailGap))
        .clamp(0.0, pos.maxScrollExtent);
    if ((pos.pixels - targetX).abs() < 1.0) return;
    _rowScroll.animateTo(
      targetX,
      duration: TvDims.revealAnim,
      curve: Curves.easeOut,
    );
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: TvDims.homeContentLeft),
          child: SizedBox(
            height: 22,
            child: Text(
              row.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TvText.rowTitle,
            ),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: TvDims.homePosterH,
          child: ListView.separated(
            controller: _rowScroll,
            scrollDirection: Axis.horizontal,
            // Large trailing slack lets even the last poster pivot cleanly to
            // the left edge (`x = homeContentLeft`).
            padding: const EdgeInsets.only(
              left: TvDims.homeContentLeft,
              right: 760,
            ),
            itemCount: row.count,
            separatorBuilder: (_, __) =>
                const SizedBox(width: TvDims.homeRailGap),
            itemBuilder: (context, i) {
              if (row.cwItems.isNotEmpty) {
                final cw = row.cwItems[i];
                return TvCleanPosterCard(
                  title: cw.title,
                  posterPath: cw.posterPath,
                  focusId: 'home:cw:${cw.tmdbId}',
                  autofocus: widget.autofocusFirst && i == 0,
                  ensureVisibleOnFocus: false,
                  onFocused: () {
                    _pivotToIndex(i);
                    widget.onCardFocused(_ContinueHeroTarget(cw));
                  },
                  onSelect: () => widget.onOpenDetails(cw.tmdbId, cw.mediaType),
                );
              }
              final item = row.catalogItems[i];
              final rank = row.isTrending ? i + 1 : null;
              return TvCleanPosterCard(
                title: item.displayTitle,
                posterPath: item.posterPath,
                focusId: 'home:row${widget.rowIndex}:${item.id}',
                autofocus: widget.autofocusFirst && i == 0,
                ensureVisibleOnFocus: false,
                onFocused: () {
                  _pivotToIndex(i);
                  widget.onCardFocused(
                    _CatalogHeroTarget(item, trendingRank: rank),
                  );
                },
                onSelect: () =>
                    widget.onOpenDetails(item.id, item.resolvedMediaType),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _DynamicHero extends ConsumerWidget {
  const _DynamicHero({
    required this.immediate,
    required this.settled,
  });

  final _HeroFocusTarget immediate;
  final _HeroFocusTarget settled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isSettledMatch = immediate.tmdbId == settled.tmdbId &&
        immediate.mediaType == settled.mediaType;

    final detailAsync = isSettledMatch
        ? ref.watch(detailsProvider((settled.tmdbId, settled.mediaType)))
        : null;
    final detail = detailAsync?.value;

    final backdropPath = immediate.backdropPath ?? detail?.backdropPath;
    final backdropUrl = backdropPath != null && backdropPath.isNotEmpty
        ? 'https://image.tmdb.org/t/p/w1280$backdropPath'
        : (immediate.posterPath != null && immediate.posterPath!.isNotEmpty
            ? 'https://image.tmdb.org/t/p/w780${immediate.posterPath}'
            : null);

    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          // ── Right-Aligned Widescreen Backdrop ──────────────────────────
          Positioned(
            right: 0,
            top: 0,
            bottom: 0,
            width: 650,
            child: AnimatedSwitcher(
              duration: AppMotion.of(context, const Duration(milliseconds: 220)),
              child: backdropUrl == null
                  ? const SizedBox.shrink(key: ValueKey('empty_bg'))
                  : CachedNetworkImage(
                      key: ValueKey(backdropUrl),
                      imageUrl: backdropUrl,
                      memCacheWidth: tvImagePx(context, 650),
                      fit: BoxFit.cover,
                      alignment: const Alignment(0.2, -0.3),
                      placeholder: (_, __) => const SizedBox.shrink(),
                      errorWidget: (_, __, ___) => const SizedBox.shrink(),
                    ),
            ),
          ),

          // ── Left-to-Right Black Fade ───────────────────────────────────
          const Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      Color(0xFF000000),
                      Color(0xF5000000),
                      Color(0x88000000),
                      Color(0x00000000),
                    ],
                    stops: [0.0, 0.34, 0.52, 0.72],
                  ),
                ),
              ),
            ),
          ),

          // ── Bottom-to-Top Black Fade ───────────────────────────────────
          const Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Color(0xFF000000),
                      Color(0xB8000000),
                      Color(0x00000000),
                    ],
                    stops: [0.0, 0.14, 0.44],
                  ),
                ),
              ),
            ),
          ),

          // ── Left Info Column ───────────────────────────────────────────
          Positioned(
            left: TvDims.homeContentLeft,
            top: 22,
            bottom: 10,
            width: 410,
            child: CrossSlideSwitcher(
              duration: const Duration(milliseconds: 200),
              slideOffset: const Offset(0, 0.03),
              expand: true,
              child: KeyedSubtree(
                key: ValueKey('${immediate.tmdbId}:${immediate.mediaType}'),
                child: switch (immediate) {
                  _ContinueHeroTarget cw => _ContinueHeroInfo(
                      target: cw,
                      showLogo: isSettledMatch,
                    ),
                  _CatalogHeroTarget cat => _CatalogHeroInfo(
                      target: cat,
                      detail: detail,
                      showLogo: isSettledMatch,
                    ),
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ContinueHeroInfo extends StatelessWidget {
  const _ContinueHeroInfo({
    required this.target,
    required this.showLogo,
  });

  final _ContinueHeroTarget target;
  final bool showLogo;

  @override
  Widget build(BuildContext context) {
    final d = target.data;
    final pct = d.durationMs <= 0
        ? 0.0
        : (d.progressMs / d.durationMs).clamp(0.0, 1.0).toDouble();
    final remaining = formatRemainingDuration(d.durationMs - d.progressMs);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Text(
          'CONTINUE WATCHING',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w900,
            letterSpacing: 1.4,
            color: kPrimaryAccent,
          ),
        ),
        const SizedBox(height: 6),
        if (showLogo)
          TvTitleLogo(
            itemId: d.tmdbId,
            mediaType: d.mediaType,
            fallbackTitle: d.title,
            height: 66,
            maxWidth: 340,
          )
        else
          Text(
            d.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TvText.hero.copyWith(fontSize: 34),
          ),
        const SizedBox(height: 12),
        if (d.mediaType == 'tv' && d.season != null && d.episode != null) ...[
          Text(
            'Season ${d.season} Episode ${d.episode}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 10),
        ],
        Row(
          children: [
            Container(
              width: 136,
              height: 3.5,
              decoration: BoxDecoration(
                color: const Color(0xFF525252),
                borderRadius: BorderRadius.circular(2),
              ),
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: pct,
                child: Container(
                  decoration: BoxDecoration(
                    color: kPrimaryAccent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
            if (remaining.isNotEmpty) ...[
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  remaining,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TvText.heroMeta.copyWith(color: const Color(0xFFE0E0E0)),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _CatalogHeroInfo extends StatelessWidget {
  const _CatalogHeroInfo({
    required this.target,
    required this.detail,
    required this.showLogo,
  });

  final _CatalogHeroTarget target;
  final MovieDetailResponse? detail;
  final bool showLogo;

  @override
  Widget build(BuildContext context) {
    final isTv = target.mediaType == 'tv';
    final year = detail?.displayYear ?? target.year;
    final lengthLabel = isTv
        ? (detail?.numberOfSeasons != null
            ? '${detail!.numberOfSeasons} Season${detail!.numberOfSeasons == 1 ? '' : 's'}'
            : 'Series')
        : (detail?.runtimeDisplay.isNotEmpty == true
            ? detail!.runtimeDisplay
            : 'Film');
    final overview =
        (detail?.overview?.isNotEmpty == true ? detail!.overview : target.overview) ??
            '';
    final callout = _calloutText();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (showLogo)
          TvTitleLogo(
            itemId: target.tmdbId,
            mediaType: target.mediaType,
            fallbackTitle: target.title,
            height: 62,
            maxWidth: 340,
          )
        else
          Text(
            target.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TvText.hero.copyWith(fontSize: 34),
          ),
        const SizedBox(height: 10),
        Row(
          children: [
            if (year.isNotEmpty) ...[
              Text(year, style: TvText.heroMeta),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 10),
                child: Text('·', style: TvText.heroMeta),
              ),
            ],
            Text(lengthLabel, style: TvText.heroMeta),
            const SizedBox(width: 14),
            TvMetadataBadges(
              qualityLabel: 'HD',
              audioLabel: '5.1',
              certification: detail?.certification,
            ),
          ],
        ),
        if (overview.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            overview,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TvText.heroSynopsis,
          ),
        ],
        if (callout != null) ...[
          const SizedBox(height: 10),
          Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.workspace_premium_outlined,
                  size: 16,
                  color: Colors.white,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                callout,
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  String? _calloutText() {
    if (target.trendingRank != null && target.trendingRank! <= 10) {
      return '#${target.trendingRank} in Top 10 Today';
    }
    if (target.voteAverage >= 7.5) {
      return 'Top Rated  ·  ★ ${target.voteAverage.toStringAsFixed(1)}';
    }
    return null;
  }
}
