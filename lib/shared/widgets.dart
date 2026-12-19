/// Shared widgets — ports of `ui/components/MovieCard.kt`, `MovieRow.kt`,
/// `HeroCarousel.kt` and the continue-watching row from `HomeScreen.kt`.
library;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../core/media/app_image_cache.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/theme.dart';
import '../core/config.dart';
import '../core/providers.dart';
import '../data/db/app_db.dart';
import '../data/models/tmdb_models.dart';
import 'motion.dart';

class MovieCard extends StatelessWidget {
  const MovieCard({
    super.key,
    required this.item,
    required this.onClick,
    this.width = 120,
    this.showTitle = true,
  });

  final TmdbItem item;
  final void Function(int id, String type) onClick;
  final double width;
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    return TactileScale(
      child: InkWell(
        onTap: () => onClick(item.id, item.resolvedMediaType),
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: width,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: AspectRatio(
                  aspectRatio: 2 / 3,
                  child: item.posterPath == null
                      ? Container(
                          color: kBackgroundCard,
                          child: const Icon(Icons.movie_outlined,
                              color: kTextVeryMuted, size: 32),
                        )
                      : CachedNetworkImage(
                          cacheManager: AppImageCacheManager.instance,
                          memCacheWidth: 360,
                          imageUrl: item.posterUrl,
                          fit: BoxFit.cover,
                          placeholder: (_, __) => Container(color: kBackgroundCard),
                          errorWidget: (_, __, ___) => Container(
                            color: kBackgroundCard,
                            child: const Icon(Icons.broken_image_outlined,
                                color: kTextVeryMuted),
                          ),
                        ),
                ),
              ),
              if (showTitle) ...[
                const SizedBox(height: 6),
                Text(
                  item.displayTitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: kTextMuted, height: 1.25),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class MovieRow extends StatelessWidget {
  const MovieRow({
    super.key,
    required this.title,
    required this.items,
    required this.onItemClick,
    this.onViewAll,
    this.height = 200,
    this.showCaptions = true,
    this.cardWidth = 104,
  });

  final String title;
  final List<TmdbItem> items;
  final void Function(int id, String type) onItemClick;

  /// Home rows carry a "View All" affordance that opens Discover with the
  /// row's own type/sort/genre (Kotlin `onViewAllClick`).
  final VoidCallback? onViewAll;
  final double height;
  final bool showCaptions;
  final double cardWidth;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final rowHeight = showCaptions ? height : (cardWidth * 1.5);
    final posterWidth = showCaptions ? (height - 40) / 1.5 : cardWidth;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 4, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: kTextMain),
                ),
              ),
              if (onViewAll != null)
                TextButton(
                  onPressed: onViewAll,
                  style: TextButton.styleFrom(
                    foregroundColor: kTextMuted,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Row(
                    children: [
                      Text('View All', style: TextStyle(fontSize: 12)),
                      Icon(Icons.chevron_right, size: 16),
                    ],
                  ),
                ),
            ],
          ),
        ),
        SizedBox(
          height: rowHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: items.length,
            separatorBuilder: (_, __) => SizedBox(width: showCaptions ? 10 : 6),
            itemBuilder: (_, i) => MovieCard(
              item: items[i],
              onClick: onItemClick,
              width: posterWidth,
              showTitle: showCaptions,
            ),
          ),
        ),
      ],
    );
  }
}

class HeroCarousel extends StatefulWidget {
  const HeroCarousel({super.key, required this.items, required this.onItemClick});

  final List<TmdbItem> items;
  final void Function(int id, String type) onItemClick;

  @override
  State<HeroCarousel> createState() => _HeroCarouselState();
}

/// Netflix "Top 10" rail: oversized outlined numerals with the poster tucked
/// against them. Measured from the reference — 2:3 poster, numeral ~130 sp in
/// the same footprint, so a row of ten still fits a phone.
class Top10Row extends StatelessWidget {
  const Top10Row({
    super.key,
    required this.title,
    required this.items,
    required this.onItemClick,
  });

  final String title;
  final List<TmdbItem> items;
  final void Function(int id, String type) onItemClick;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final ten = items.take(10).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 12, 6),
          child: Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: kTextMain)),
        ),
        SizedBox(
          height: 186,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: ten.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (_, i) {
              final item = ten[i];
              return TactileScale(
                child: GestureDetector(
                  onTap: () => onItemClick(item.id, item.resolvedMediaType),
                  child: SizedBox(
                    width: 160,
                    child: Stack(
                      // The numeral deliberately spills past the poster's left
                      // edge, so the stack must not clip it.
                      clipBehavior: Clip.none,
                      children: [
                        Positioned(
                          left: -12,
                          bottom: 4,
                          child: Text(
                            '${i + 1}',
                            style: TextStyle(
                              fontSize: i == 9 ? 150 : 172,
                              height: 1,
                              fontWeight: FontWeight.w900,
                              letterSpacing: i == 9 ? -16 : -8,
                              foreground: Paint()
                                ..style = PaintingStyle.stroke
                                ..strokeWidth = 3
                                ..color = Colors.white54,
                            ),
                          ),
                        ),
                        Positioned(
                          right: 0,
                          top: 0,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(kRadiusCard),
                            child: SizedBox(
                              width: 124,
                              height: 186,
                              child: item.posterPath == null
                                  ? Container(
                                      color: kBackgroundCard,
                                      child: const Icon(Icons.movie_outlined,
                                          color: kTextVeryMuted))
                                  : CachedNetworkImage(
                                      cacheManager: AppImageCacheManager.instance,
                                      memCacheWidth: 360,
                                      imageUrl: item.posterUrl,
                                      fit: BoxFit.cover,
                                      placeholder: (_, __) =>
                                          Container(color: kBackgroundCard),
                                      errorWidget: (_, __, ___) =>
                                          Container(color: kBackgroundCard),
                                    ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Per-title logo art for landscape cards.
///
/// Netflix labels a still with the title's wordmark rather than type. TMDB
/// carries those as transparent PNGs on `/{type}/{id}/images`; this renders the
/// one [titleLogoProvider] selected, or nothing at all when the title has no
/// usable logo — an empty box would look like a failed image.
class TitleLogo extends ConsumerWidget {
  const TitleLogo({
    super.key,
    required this.id,
    required this.type,
    this.height = 30,
    this.maxWidth = 132,
    this.alignment = Alignment.bottomLeft,
    this.fallback,
  });

  final int id;
  final String type;
  final double height;
  final double maxWidth;
  final Alignment alignment;

  /// Shown while the lookup is in flight and when the title has no usable
  /// logo — the billboard passes its typographic title here.
  final Widget? fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final path = ref.watch(titleLogoProvider((type: type, id: id))).value;
    if (path == null || path.isEmpty) {
      return fallback ?? const SizedBox.shrink();
    }
    return SizedBox(
      width: maxWidth,
      height: height,
      child: CachedNetworkImage(
        cacheManager: AppImageCacheManager.instance,
        memCacheWidth: 600,
        imageUrl: AppConfig.logo(path),
        fit: BoxFit.contain,
        alignment: alignment,
        fadeInDuration: const Duration(milliseconds: 180),
        placeholder: (_, _) => const SizedBox.shrink(),
        errorWidget: (_, _, _) => const SizedBox.shrink(),
      ),
    );
  }
}

/// 16:9 rail — used where the artwork is landscape (TV key art), so the row
/// reads differently from the poster rows instead of repeating them.
class LandscapeRow extends StatelessWidget {
  const LandscapeRow({
    super.key,
    required this.title,
    required this.items,
    required this.onItemClick,
    this.onViewAll,
  });

  final String title;
  final List<TmdbItem> items;
  final void Function(int id, String type) onItemClick;
  final VoidCallback? onViewAll;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 16, 4, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                        color: kTextMain)),
              ),
              if (onViewAll != null)
                TextButton(
                  onPressed: onViewAll,
                  style: TextButton.styleFrom(
                    foregroundColor: kTextMuted,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Row(children: [
                    Text('View All', style: TextStyle(fontSize: 12)),
                    Icon(Icons.chevron_right, size: 16),
                  ]),
                ),
            ],
          ),
        ),
        SizedBox(
          height: 140,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final item = items[i];
              return TactileScale(
                child: GestureDetector(
                  onTap: () => onItemClick(item.id, item.resolvedMediaType),
                  child: SizedBox(
                    width: 196,
                    child: ClipRRect(
                    borderRadius: BorderRadius.circular(kRadiusCard),
                    child: item.backdropPath == null
                        ? Container(
                            color: kBackgroundCard,
                            alignment: Alignment.center,
                            child: Text(item.displayTitle,
                                maxLines: 2,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                    fontSize: 12, color: kTextMuted)))
                        : Stack(
                            fit: StackFit.expand,
                            children: [
                              CachedNetworkImage(
                                cacheManager: AppImageCacheManager.instance,
                                memCacheWidth: 720,
                                imageUrl: item.backdropUrl,
                                fit: BoxFit.cover,
                                placeholder: (_, _) =>
                                    Container(color: kBackgroundCard),
                                errorWidget: (_, _, _) =>
                                    Container(color: kBackgroundCard),
                              ),
                              // Scrim: logo art is white-on-transparent and
                              // needs something behind it on a bright still.
                              Positioned.fill(
                                child: IgnorePointer(
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.center,
                                        end: Alignment.bottomCenter,
                                        colors: [
                                          Colors.transparent,
                                          Colors.black
                                              .withValues(alpha: 0.72),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                left: 10,
                                right: 10,
                                bottom: 9,
                                child: Align(
                                  alignment: Alignment.bottomLeft,
                                  child: TitleLogo(
                                    type: item.resolvedMediaType,
                                    id: item.id,
                                    height: 30,
                                    maxWidth: 132,
                                  ),
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Home billboard — the reference's 2:3 *card* (323×483 dp, 20 dp margins,
/// radius 12), not a full-bleed hero: artwork, a transparent→near-black
/// gradient over the lower third, title, meta line, then Play and My List.
/// Swipes between the hero items.
class Billboard extends StatefulWidget {
  const Billboard({
    super.key,
    required this.items,
    required this.onPlay,
    required this.onOpenDetails,
    required this.listIds,
    required this.onToggleList,
  });

  final List<TmdbItem> items;
  final void Function(TmdbItem item) onPlay;
  final void Function(TmdbItem item) onOpenDetails;

  /// tmdb ids already in the watchlist, so the button can show `In My List`.
  final Set<int> listIds;
  final void Function(TmdbItem item) onToggleList;

  @override
  State<Billboard> createState() => _BillboardState();
}

class _BillboardState extends State<Billboard> {
  final _controller = PageController(viewportFraction: 0.9);
  int _page = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    return Column(
      children: [
        SizedBox(
          height: 483,
          child: PageView.builder(
            controller: _controller,
            itemCount: widget.items.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (_, i) => _card(widget.items[i]),
          ),
        ),
        if (widget.items.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < widget.items.length; i++)
                  Container(
                    width: i == _page ? 14 : 5,
                    height: 5,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    decoration: BoxDecoration(
                      color: i == _page ? Colors.white : Colors.white30,
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _card(TmdbItem item) {
    final inList = widget.listIds.contains(item.id);
    final year = (item.releaseDate ?? item.firstAirDate ?? '');
    final isTv = item.resolvedMediaType == 'tv';
    final meta = <String>[
      if (isTv) 'Series' else 'Film',
      if (year.length >= 4) year.substring(0, 4),
      if (item.voteAverage > 0) '★ ${item.voteAverage.toStringAsFixed(1)}',
    ].join('  •  ');

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: GestureDetector(
        onTap: () => widget.onOpenDetails(item),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: Stack(
            fit: StackFit.expand,
            children: [
              _BillboardArtwork(item: item),
              // Lower-third scrim so centered logo and buttons read cleanly.
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Color(0x88000000),
                      Color(0xF0000000),
                    ],
                    stops: [0.36, 0.62, 1.0],
                  ),
                ),
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.20),
                    width: 1.0,
                  ),
                ),
              ),
              Positioned(
                left: 16,
                right: 16,
                bottom: 12,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 64,
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: TitleLogo(
                          type: item.resolvedMediaType,
                          id: item.id,
                          height: 64,
                          maxWidth: 270,
                          alignment: Alignment.bottomCenter,
                          fallback: Text(
                            item.displayTitle,
                            maxLines: 2,
                            textAlign: TextAlign.center,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontFamily: 'SFProDisplay',
                              fontSize: 26,
                              height: 1.1,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      meta,
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: Color(0xFFD6D6D6),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TactileScale(
                      child: SizedBox(
                        height: 42,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: Colors.black,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(6)),
                          ),
                          onPressed: () => widget.onPlay(item),
                          icon: const Icon(Icons.play_arrow_rounded,
                              color: Colors.black, size: 24),
                          label: Text(
                            isTv ? 'Play Show' : 'Play Movie',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TactileScale(
                      child: SizedBox(
                        height: 42,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xD92B2B2B),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(6)),
                          ),
                          onPressed: () => widget.onToggleList(item),
                          icon: Icon(inList ? Icons.check : Icons.add,
                              size: 22, color: Colors.white),
                          label: Text(
                            inList ? 'In My List' : 'My List',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 15,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BillboardArtwork extends ConsumerWidget {
  const _BillboardArtwork({required this.item});

  final TmdbItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cleanPath = ref
        .watch(cleanPosterProvider((type: item.resolvedMediaType, id: item.id)))
        .value;
    final String? imageUrl;
    if (cleanPath != null && cleanPath.isNotEmpty) {
      imageUrl = AppConfig.poster(cleanPath);
    } else if (item.backdropPath != null) {
      imageUrl = item.backdropUrl;
    } else if (item.posterPath != null) {
      imageUrl = item.posterUrl;
    } else {
      imageUrl = null;
    }

    if (imageUrl == null) {
      return Container(color: kBackgroundCard);
    }
    return CachedNetworkImage(
      cacheManager: AppImageCacheManager.instance,
      memCacheWidth: 1080,
      imageUrl: imageUrl,
      fit: BoxFit.cover,
      placeholder: (_, __) => Container(color: kBackgroundCard),
      errorWidget: (_, __, ___) => Container(color: kBackgroundCard),
    );
  }
}

class _HeroCarouselState extends State<HeroCarousel> {
  final _controller = PageController(viewportFraction: 0.92);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 420,
      child: PageView.builder(
        controller: _controller,
        itemCount: widget.items.length,
        itemBuilder: (context, i) {
          final item = widget.items[i];
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: GestureDetector(
              onTap: () => widget.onItemClick(item.id, item.resolvedMediaType),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (item.backdropPath != null)
                      CachedNetworkImage(
                        cacheManager: AppImageCacheManager.instance,
                        memCacheWidth: 1080,
                        imageUrl: item.backdropUrl,
                        fit: BoxFit.cover,
                        placeholder: (_, __) => Container(color: kBackgroundCard),
                      ),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Color(0xE6000000)],
                          stops: [0.45, 1],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 18,
                      right: 18,
                      bottom: 20,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            item.displayTitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                fontSize: 22,
                                fontWeight: FontWeight.w700,
                                color: Colors.white),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              const Icon(Icons.star_rounded,
                                  color: Color(0xFFF5C518), size: 16),
                              const SizedBox(width: 4),
                              Text(item.displayRating,
                                  style: const TextStyle(color: kTextMuted, fontSize: 12)),
                              const SizedBox(width: 12),
                              if (item.displayYear.isNotEmpty)
                                Text(item.displayYear,
                                    style: const TextStyle(
                                        color: kTextMuted, fontSize: 12)),
                              const SizedBox(width: 12),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 2),
                                decoration: BoxDecoration(
                                  color: kPrimaryAccent,
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Text(
                                  item.resolvedMediaType == 'movie' ? 'MOVIE' : 'TV',
                                  style: const TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// Continue-watching row — Netflix-style card: poster with a dark footer
/// attached beneath it, one continuous panel.
///
/// Behaviour (per the reference):
///   * tap poster / centre play  -> resume playback
///   * tap circled i             -> title details
///   * tap x                     -> remove from the row
///
/// Geometry measured from `docs/netflix-reference/continuewatching.png`:
/// 102 dp wide, 142 dp poster, 52 dp footer, progress bar at the footer's top.
class ContinueWatchingRow extends StatelessWidget {
  const ContinueWatchingRow({
    super.key,
    required this.items,
    required this.onItemClick,
    required this.onPlay,
    required this.onRemove,
    this.title = 'Continue Watching',
  });

  final List<ContinueWatchingData> items;
  final String title;
  final void Function(int id, String type) onItemClick;
  final void Function(int id, String type, int? season, int? episode) onPlay;
  final void Function(int id) onRemove;

  static const _cardWidth = 104.0;
  static const _posterHeight = 148.0;
  static const _footerHeight = 48.0;
  static const _radius = 8.0;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 18, 12, 6),
          child: Text(title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: kTextMain)),
        ),
        SizedBox(
          height: _posterHeight + _footerHeight,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(width: 6),
            itemBuilder: (ctx, i) => _card(ctx, items[i]),
          ),
        ),
      ],
    );
  }

  Widget _card(BuildContext context, ContinueWatchingData it) {
    final progress = it.durationMs > 0
        ? (it.progressMs / it.durationMs).clamp(0.0, 1.0)
        : 0.0;
    return TactileScale(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(_radius),
        child: SizedBox(
          width: _cardWidth,
          child: Column(
            children: [
              GestureDetector(
                onTap: () =>
                    onPlay(it.tmdbId, it.mediaType, it.season, it.episode),
                child: SizedBox(
                  width: _cardWidth,
                  height: _posterHeight,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (it.posterPath != null)
                        CachedNetworkImage(
                          imageUrl: AppConfig.poster(it.posterPath),
                          fit: BoxFit.cover,
                          placeholder: (_, __) =>
                              Container(color: kBackgroundCard),
                          errorWidget: (_, __, ___) =>
                              Container(color: kBackgroundCard),
                        )
                      else
                        Container(color: kBackgroundCard),
                      // Centre play badge: dark fill, crisp white ring.
                      Center(
                        child: Container(
                          width: 48,
                          height: 48,
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.55),
                            shape: BoxShape.circle,
                            border:
                                Border.all(color: Colors.white, width: 1.5),
                          ),
                          child: const Icon(Icons.play_arrow_rounded,
                              color: Colors.white, size: 28),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Container(
                height: _footerHeight,
                color: const Color(0xFF1A1A1A),
                child: Column(
                  children: [
                    // Progress track welded to the top of the footer.
                    LinearProgressIndicator(
                      value: progress,
                      minHeight: 4,
                      backgroundColor: Colors.white24,
                      valueColor:
                          const AlwaysStoppedAnimation(kPrimaryAccent),
                    ),
                    Expanded(
                      child: Row(
                        children: [
                          Expanded(
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                onTap: () =>
                                    onItemClick(it.tmdbId, it.mediaType),
                                child: const SizedBox.expand(
                                  child: Center(
                                    child: Icon(Icons.info_outline,
                                        size: 23, color: Colors.white),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Container(
                              width: 1, height: 20, color: Colors.white24),
                          Expanded(
                            child: Material(
                              color: Colors.transparent,
                              child: InkWell(
                                onTap: () => _showMoreSheet(context, it),
                                child: const SizedBox.expand(
                                  child: Center(
                                    child: Icon(Icons.more_vert,
                                        size: 22, color: Colors.white),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showMoreSheet(BuildContext context, ContinueWatchingData it) {
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      backgroundColor: const Color(0xFF1C1C1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (sheetCtx) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
              child: Text(
                it.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.info_outline, color: Colors.white),
              title: const Text('Details & Info',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                onItemClick(it.tmdbId, it.mediaType);
              },
            ),
            ListTile(
              leading:
                  const Icon(Icons.close_rounded, color: Colors.white70),
              title: const Text('Remove from Continue Watching',
                  style: TextStyle(color: Colors.white)),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                onRemove(it.tmdbId);
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
