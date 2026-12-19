/// Details — Netflix mobile layout redesign.
library;

import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/media/app_image_cache.dart';
import '../../core/providers.dart';
import '../../data/db/app_db.dart';
import '../../data/models/tmdb_models.dart';
import '../../data/models/download_item.dart';
import '../../services/download_coordinator.dart';
import '../downloads/direct_download_sheet.dart';
import '../torrent/torrent_picker_screen.dart';
import '../../shared/downloaded_phone_icon.dart';
import '../../shared/motion.dart';
import '../player/direct_player_screen.dart';
import 'tv_details_screen.dart';

final detailsProvider =
    FutureProvider.family<MovieDetailResponse, (int, String)>((ref, args) {
  return ref.watch(movieRepoProvider).getDetails(args.$1, args.$2);
});

final creditsProvider =
    FutureProvider.family<CreditsResponse, (int, String)>((ref, args) {
  return ref.watch(movieRepoProvider).getCredits(args.$1, args.$2);
});

/// Recommendations first, falling back to similar items.
final moreLikeThisProvider =
    FutureProvider.family<List<TmdbItem>, (int, String)>((ref, args) async {
  final repo = ref.watch(movieRepoProvider);
  final recs = await repo.getRecommendations(args.$1, args.$2);
  if (recs.results.isNotEmpty) return recs.results.take(15).toList();
  final similar = await repo.getSimilar(args.$1, args.$2);
  return similar.results.where((e) => e.posterPath != null).take(15).toList();
});

/// The movie collection (e.g. "The Dark Knight Collection"), movies only.
final collectionProvider =
    FutureProvider.family<CollectionResponse?, (int, String)>((ref, args) async {
  if (args.$2 != 'movie') return null;
  final details = await ref.watch(detailsProvider(args).future);
  final info = details.belongsToCollection;
  if (info == null) return null;
  try {
    return await ref.watch(movieRepoProvider).getCollection(info.id);
  } catch (_) {
    return null;
  }
});

final seasonDetailsProvider =
    FutureProvider.family<SeasonDetails, (int, int)>((ref, args) {
  return ref.watch(movieRepoProvider).getSeasonDetails(args.$1, args.$2);
});

class DetailsScreen extends ConsumerStatefulWidget {
  const DetailsScreen({super.key, required this.itemId, required this.itemType});

  final int itemId;
  final String itemType;

  @override
  ConsumerState<DetailsScreen> createState() => _DetailsScreenState();
}

class _DetailsScreenState extends ConsumerState<DetailsScreen> {
  int _season = 1;
  int _tab = 0;
  bool _seasonInitialized = false;

  void _playMain(ContinueWatchingData? cw) {
    final season = cw?.season ?? 1;
    final episode = cw?.episode ?? 1;
    context.push(
      '/player/${widget.itemId}/${widget.itemType}?season=$season&episode=$episode',
    );
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(isTvProvider)) {
      return TvDetailsScreen(
        itemId: widget.itemId,
        itemType: widget.itemType,
      );
    }
    final details = ref.watch(detailsProvider((widget.itemId, widget.itemType)));
    final credits = ref.watch(creditsProvider((widget.itemId, widget.itemType)));
    final collection =
        ref.watch(collectionProvider((widget.itemId, widget.itemType)));
    final more = ref.watch(moreLikeThisProvider((widget.itemId, widget.itemType)));
    final inWatchlist = ref.watch(watchlistProvider).value
            ?.any((w) => w.tmdbId == widget.itemId) ??
        false;
    final continueWatching = ref.watch(continueWatchingProvider).value
        ?.where((c) => c.tmdbId == widget.itemId)
        .toList();

    final cw = (continueWatching != null && continueWatching.isNotEmpty)
        ? continueWatching.first
        : null;

    return Scaffold(
      backgroundColor: Colors.black,
      body: details.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Failed to load: $e')),
        data: (d) {
          final isTv = widget.itemType == 'tv';
          if (isTv && !_seasonInitialized) {
            if (cw?.season != null) {
              _season = cw!.season!;
              _seasonInitialized = true;
            } else if (d.seasons != null && d.seasons!.isNotEmpty) {
              final firstPositive =
                  d.seasons!.where((s) => s.seasonNumber > 0).firstOrNull;
              _season = firstPositive?.seasonNumber ?? d.seasons!.first.seasonNumber;
              _seasonInitialized = true;
            }
          }

          final hasEpisodes = isTv && (d.seasons?.isNotEmpty ?? false);
          final hasCollection =
              !isTv && (collection.value?.parts.isNotEmpty ?? false);
          final tabs = detailSectionTabs(
            hasEpisodes: hasEpisodes,
            hasCollection: hasCollection,
          );
          final tabIdx = _tab.clamp(0, tabs.length - 1);
          final activeTab = tabs[tabIdx];

          CrewMember? director;
          for (final c in credits.value?.crew ?? const <CrewMember>[]) {
            if (c.job == 'Director') {
              director = c;
              break;
            }
          }
          final creators = d.createdBy ?? const <Creator>[];

          void openDetailsModal() {
            _showFullDetailsModal(
              cast: credits.value?.cast ?? const <CastMember>[],
              director: director,
              creators: creators,
              isTv: isTv,
              d: d,
              credits: credits.value,
            );
          }

          return CustomScrollView(
            slivers: [
              // Clean top app bar with only back button (matching Netflix)
              SliverAppBar(
                pinned: true,
                backgroundColor: Colors.black,
                elevation: 0,
                scrolledUnderElevation: 0,
                toolbarHeight: 48,
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back, color: Colors.white, size: 26),
                  onPressed: () => context.pop(),
                  tooltip: 'Back',
                ),
              ),

              // 16:9 interactive full-bleed hero backdrop with Play circle & bottom gradient
              SliverToBoxAdapter(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => _playMain(cw),
                  child: AspectRatio(
                    aspectRatio: 16 / 9,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (d.backdropPath != null)
                          CachedNetworkImage(
                            cacheManager: AppImageCacheManager.instance,
                            memCacheWidth: 1080,
                            imageUrl: d.backdropUrl,
                            fit: BoxFit.cover,
                            errorWidget: (_, _, _) => Container(color: const Color(0xFF141414)),
                          )
                        else if (d.posterPath != null)
                          CachedNetworkImage(
                            cacheManager: AppImageCacheManager.instance,
                            memCacheWidth: 1080,
                            imageUrl: d.posterUrl,
                            fit: BoxFit.cover,
                            errorWidget: (_, _, _) => Container(color: const Color(0xFF141414)),
                          )
                        else
                          Container(color: const Color(0xFF141414)),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                              colors: [
                                Colors.transparent,
                                Colors.black.withValues(alpha: 0.55),
                              ],
                              stops: const [0.45, 1.0],
                            ),
                          ),
                        ),
                        Center(
                          child: Container(
                            width: 56,
                            height: 56,
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.48),
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white, width: 1.8),
                            ),
                            child: const Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 34,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // Main metadata & actions
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Title
                      MotionEntrance(
                        duration: AppMotion.fast,
                        child: Text(
                          d.displayTitle,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),

                      // Metadata row: Year · [Cert] · Duration / Seasons · Rating · Captions badge
                      _buildMetadataRow(d, isTv),
                      const SizedBox(height: 14),

                      // Full-width White Play / Resume Button
                      MotionEntrance(
                        delay: const Duration(milliseconds: 50),
                        child: TactileScale(
                          child: SizedBox(
                            width: double.infinity,
                            height: 46,
                            child: FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.white,
                                foregroundColor: Colors.black,
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(4),
                                ),
                              ),
                              onPressed: () => _playMain(cw),
                              icon: const Icon(
                                Icons.play_arrow_rounded,
                                color: Colors.black,
                                size: 28,
                              ),
                              label: Text(
                                cw != null ? 'Resume' : 'Play',
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontSize: 16,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),

                      // Full-width Grey Download / Download S1:E1 Button
                      Builder(
                        builder: (btnCtx) {
                          final downloads = ref.watch(downloadsProvider).value ?? const <DownloadedItem>[];
                          final targetSeason = cw?.season ?? 1;
                          final targetEpisode = cw?.episode ?? 1;
                          final mainDl = downloads.where((dl) {
                            if (isTv) {
                              return dl.tmdbId == widget.itemId &&
                                  dl.season == targetSeason &&
                                  dl.episode == targetEpisode;
                            }
                            return dl.tmdbId == widget.itemId;
                          }).firstOrNull;
                          final isMainDownloaded = mainDl != null && mainDl.isCompleted;
                          final isMainDownloading = mainDl != null && mainDl.isDownloading;

                          return MotionEntrance(
                            delay: const Duration(milliseconds: 75),
                            child: TactileScale(
                              child: SizedBox(
                                width: double.infinity,
                                height: 46,
                                child: FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: const Color(0xFF262626),
                                    foregroundColor: Colors.white,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ),
                                  onPressed: () {
                                    if (isMainDownloaded && mainDl.localFilePath != null) {
                                      Navigator.of(context, rootNavigator: true).push(
                                        MaterialPageRoute<void>(
                                          builder: (_) => DirectPlayerScreen(
                                            itemId: widget.itemId,
                                            itemType: widget.itemType,
                                            title: d.displayTitle,
                                            season: targetSeason,
                                            episode: targetEpisode,
                                            localFilePath: mainDl.localFilePath,
                                          ),
                                        ),
                                      );
                                    } else if (isMainDownloading) {
                                      context.push('/downloads');
                                    } else {
                                      _startDownloadFlow(season: targetSeason, episode: targetEpisode, detail: d);
                                    }
                                  },
                                  icon: isMainDownloaded
                                      ? const DownloadedPhoneIcon(size: 22, color: Colors.white)
                                      : isMainDownloading
                                          ? SizedBox(
                                              width: 18,
                                              height: 18,
                                              child: CircularProgressIndicator(
                                                value: mainDl.progress > 0 ? mainDl.progress : null,
                                                strokeWidth: 2.2,
                                                color: Colors.white,
                                              ),
                                            )
                                          : const Icon(
                                              Icons.file_download_outlined,
                                              color: Colors.white,
                                              size: 24,
                                            ),
                                  label: Text(
                                    isMainDownloaded
                                        ? 'Downloaded'
                                        : isMainDownloading
                                            ? (mainDl.progress > 0
                                                ? 'Downloading ${(mainDl.progress * 100).round()}%'
                                                : 'Downloading...')
                                            : (isTv
                                                ? 'Download S$targetSeason:E$targetEpisode'
                                                : 'Download'),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      const SizedBox(height: 14),

                      // Progress Block (Continue Watching for Series & Movies)
                      if (cw != null && (isTv ? (cw.season != null && cw.episode != null) : true)) ...[
                        _ProgressBlock(cw: cw),
                        const SizedBox(height: 12),
                      ],

                      // Synopsis Text:
                      // If continuing watching an episode, show that episode's synopsis.
                      // If unwatched, show the synopsis of the whole TV show / movie.
                      MotionEntrance(
                        delay: const Duration(milliseconds: 100),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _buildSynopsis(d, cw, isTv),
                            const SizedBox(height: 14),

                            // Compact Inline Credits: Starring & Director / Creator
                            _buildInlineCredits(credits.value, director, creators, isTv, d),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // Action strip: only My List (matching Netflix)
                      _buildActionStrip(inWatchlist, d),
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),

              // Red Top-Indicator Tab Strip (or plain heading when only 1 section)
              if (showsTabStrip(tabs))
                SliverToBoxAdapter(
                  child: _TitleTabs(
                    tabs: tabs,
                    selected: tabIdx,
                    onSelected: (i) => setState(() => _tab = i),
                  ),
                )
              else
                SliverToBoxAdapter(
                  child: _SingleSectionHeader(title: tabs.single),
                ),

              // Tab Content: Episodes
              if (activeTab == 'Episodes' && hasEpisodes) ...[
                SliverToBoxAdapter(
                  child: _SeasonHeaderBar(
                    seasons: d.seasons!,
                    selectedSeason: _season,
                    onSeasonChanged: (s) => setState(() {
                      _seasonInitialized = true;
                      _season = s;
                    }),
                    onOpenDetails: openDetailsModal,
                  ),
                ),
                _EpisodesListSliver(
                  tvId: widget.itemId,
                  season: _season,
                  showTitle: d.displayTitle,
                  continuingSeason: cw?.season,
                  continuingEpisode: cw?.episode,
                  continuingProgress: (cw != null && cw.durationMs > 0)
                      ? (cw.progressMs / cw.durationMs).clamp(0.0, 1.0)
                      : null,
                  onPlay: (s, e) => context
                      .push('/player/${widget.itemId}/tv?season=$s&episode=$e'),
                  onDownloadEpisode: (s, e) =>
                      _startDownloadFlow(season: s, episode: e, detail: d),
                ),
              ],

              // Tab Content: Collection
              if (activeTab == 'Collection' && hasCollection)
                _CollectionSliver(collection: collection),

              // Tab Content: More Like This
              if (activeTab == 'More Like This')
                _MoreLikeThisSliver(more: more),

              const SliverToBoxAdapter(child: SizedBox(height: 36)),
            ],
          );
        },
      ),
    );
  }

  Widget _buildMetadataRow(MovieDetailResponse d, bool isTv) {
    String durationOrSeasons = '';
    if (isTv) {
      final sc = (d.seasons ?? []).where((s) => s.seasonNumber > 0).length;
      final count = sc > 0 ? sc : (d.seasons?.length ?? 1);
      durationOrSeasons = '$count ${count == 1 ? 'Season' : 'Seasons'}';
    } else {
      durationOrSeasons = d.runtimeDisplay;
    }

    final cert = d.certification;
    final hasCert = cert.isNotEmpty && cert != 'NR';

    return Row(
      children: [
        if (d.displayYear.isNotEmpty) ...[
          Text(
            d.displayYear,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(width: 10),
        ],
        if (hasCert) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: const Color(0xFF333336),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Text(
              cert,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 10),
        ],
        if (durationOrSeasons.isNotEmpty) ...[
          Text(
            durationOrSeasons,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(width: 10),
        ],
        if (d.voteAverage > 0) ...[
          const Icon(
            Icons.star_rounded,
            color: Colors.amber,
            size: 15,
          ),
          const SizedBox(width: 3),
          Text(
            d.displayRating,
            style: const TextStyle(
              color: Colors.white70,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 10),
        ],
        const Icon(
          Icons.subtitles_outlined,
          color: Colors.white70,
          size: 18,
        ),
      ],
    );
  }

  Widget _buildSynopsis(MovieDetailResponse d, ContinueWatchingData? cw, bool isTv) {
    // If continuing an episode of a TV show: show that episode's synopsis
    if (isTv && cw != null && cw.season != null && cw.episode != null) {
      if ((cw.episodeOverview ?? '').trim().isNotEmpty) {
        return Text(
          cw.episodeOverview!.trim(),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            height: 1.38,
          ),
        );
      }
      // Resolve from season cache if cw.episodeOverview was empty
      final seasonAsync = ref.watch(seasonDetailsProvider((widget.itemId, cw.season!)));
      return seasonAsync.maybeWhen(
        data: (sd) {
          final ep = sd.episodes.where((e) => e.episodeNumber == cw.episode).firstOrNull;
          final overview = (ep?.overview ?? '').trim().isNotEmpty
              ? ep!.overview!.trim()
              : (d.overview ?? '');
          return Text(
            overview,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              height: 1.38,
            ),
          );
        },
        orElse: () => Text(
          d.overview ?? '',
          style: const TextStyle(
            color: Colors.white,
            fontSize: 14,
            height: 1.38,
          ),
        ),
      );
    }

    // Unwatched TV show or Movie: show the overarching synopsis
    return Text(
      d.overview ?? '',
      style: const TextStyle(
        color: Colors.white,
        fontSize: 14,
        height: 1.38,
      ),
    );
  }

  Widget _buildInlineCredits(
    CreditsResponse? credits,
    CrewMember? director,
    List<Creator> creators,
    bool isTv,
    MovieDetailResponse d,
  ) {
    final castList = credits?.cast ?? const <CastMember>[];
    final starringText = castList.take(3).map((m) => m.name).join(', ');

    void openDetailsModal() {
      _showFullDetailsModal(
        cast: castList,
        director: director,
        creators: creators,
        isTv: isTv,
        d: d,
        credits: credits,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (starringText.isNotEmpty)
          InkWell(
            onTap: openDetailsModal,
            child: RichText(
              text: TextSpan(
                style: const TextStyle(
                  fontSize: 13,
                  color: Colors.white70,
                  height: 1.35,
                ),
                children: [
                  const TextSpan(
                    text: 'Starring: ',
                    style: TextStyle(color: Colors.white60),
                  ),
                  TextSpan(
                    text: starringText,
                    style: const TextStyle(color: Colors.white70),
                  ),
                  if (castList.length > 3)
                    const TextSpan(
                      text: '... more',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (!isTv && director != null) ...[
          const SizedBox(height: 3),
          InkWell(
            onTap: openDetailsModal,
            child: Text(
              'Director: ${director.name}',
              style: const TextStyle(
                color: Colors.white60,
                fontSize: 13,
              ),
            ),
          ),
        ],
        if (isTv && creators.isNotEmpty) ...[
          const SizedBox(height: 3),
          InkWell(
            onTap: openDetailsModal,
            child: Text(
              'Creator: ${creators.map((c) => c.name).join(', ')}',
              style: const TextStyle(
                color: Colors.white60,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ],
    );
  }

  void _showFullDetailsModal({
    required List<CastMember> cast,
    required CrewMember? director,
    required List<Creator> creators,
    required bool isTv,
    required MovieDetailResponse d,
    required CreditsResponse? credits,
  }) {
    // Extract unique writers
    final writers = <String>[];
    if (credits != null) {
      for (final c in credits.crew) {
        final job = c.job.toLowerCase();
        final dept = c.department?.toLowerCase() ?? '';
        if (dept == 'writing' ||
            job.contains('writer') ||
            job.contains('screenplay') ||
            job.contains('teleplay') ||
            job.contains('story')) {
          if (!writers.contains(c.name)) {
            writers.add(c.name);
          }
        }
      }
    }

    final cert = d.certification;
    final descriptors = d.ratingDescriptors;
    final hasCert = cert.isNotEmpty && cert != 'NR';
    final hasDescriptors = descriptors.isNotEmpty;
    final genres = d.genres ?? const <Genre>[];
    final keywords = d.keywords ?? const <String>[];

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.9,
        maxChildSize: 0.95,
        minChildSize: 0.5,
        expand: false,
        builder: (_, scrollController) => Column(
          children: [
            // Top App Bar: Title centered, close button on top right
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
              child: Row(
                children: [
                  const SizedBox(width: 36),
                  Expanded(
                    child: Text(
                      d.displayTitle,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  GestureDetector(
                    onTap: () => Navigator.of(ctx).pop(),
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: const BoxDecoration(
                        color: Color(0xFF333333),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.close,
                        color: Colors.white,
                        size: 18,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            // Scrollable Content
            Expanded(
              child: SingleChildScrollView(
                controller: scrollController,
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    // 1. Cast
                    if (cast.isNotEmpty) ...[
                      const Text(
                        'Cast',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (final m in cast.take(30))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3.5),
                          child: Text(
                            m.name,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Color(0xFFCCCCCC),
                              fontSize: 14.5,
                              height: 1.25,
                            ),
                          ),
                        ),
                      const SizedBox(height: 28),
                    ],

                    // 2. Creator (TV) / Director (Movie)
                    if (isTv && creators.isNotEmpty) ...[
                      Text(
                        creators.length > 1 ? 'Creators' : 'Creator',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (final c in creators)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3.5),
                          child: Text(
                            c.name,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Color(0xFFCCCCCC),
                              fontSize: 14.5,
                            ),
                          ),
                        ),
                      const SizedBox(height: 28),
                    ] else if (!isTv && director != null) ...[
                      const Text(
                        'Director',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3.5),
                        child: Text(
                          director.name,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Color(0xFFCCCCCC),
                            fontSize: 14.5,
                          ),
                        ),
                      ),
                      const SizedBox(height: 28),
                    ],

                    // 3. Writers (only if exists)
                    if (writers.isNotEmpty) ...[
                      Text(
                        writers.length > 1 ? 'Writers' : 'Writer',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (final w in writers)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3.5),
                          child: Text(
                            w,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Color(0xFFCCCCCC),
                              fontSize: 14.5,
                            ),
                          ),
                        ),
                      const SizedBox(height: 28),
                    ],

                    // 4. Maturity Rating (if cert or descriptors exist)
                    if (hasCert || hasDescriptors) ...[
                      const Text(
                        'Maturity Rating',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (hasCert)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF333333),
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: Colors.white24,
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            cert,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      // Age rating information (e.g. violence, language, substances)
                      // Omitted if does not exist
                      if (hasDescriptors) ...[
                        const SizedBox(height: 8),
                        Text(
                          descriptors.map((s) => s.toLowerCase()).join(', '),
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 13.5,
                            height: 1.3,
                          ),
                        ),
                      ],
                      const SizedBox(height: 28),
                    ],

                    // 5. Genres
                    if (genres.isNotEmpty) ...[
                      const Text(
                        'Genres',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (final g in genres)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3.5),
                          child: Text(
                            g.name,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Color(0xFFCCCCCC),
                              fontSize: 14.5,
                            ),
                          ),
                        ),
                      const SizedBox(height: 28),
                    ],

                    // 6. This show is / This movie is (Keywords / Mood tags)
                    if (keywords.isNotEmpty) ...[
                      Text(
                        isTv ? 'This show is' : 'This movie is',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 12),
                      for (final kw in keywords)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3.5),
                          child: Text(
                            kw,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Color(0xFFCCCCCC),
                              fontSize: 14.5,
                            ),
                          ),
                        ),
                      const SizedBox(height: 28),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildActionStrip(bool inWatchlist, MovieDetailResponse d) {
    return Align(
      alignment: Alignment.centerLeft,
      child: TactileScale(
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () async {
            final repo = ref.read(movieRepoProvider);
            final profileId = ref.read(profileIdProvider);
            final ownerId = ref.read(ownerIdProvider);
            if (inWatchlist) {
              await repo.removeFromWatchlist(widget.itemId, profileId, ownerId);
            } else {
              await repo.addToWatchlist(
                tmdbId: widget.itemId,
                profileId: profileId,
                ownerId: ownerId,
                mediaType: widget.itemType,
                title: d.displayTitle,
                posterPath: d.posterPath,
                voteAverage: d.voteAverage,
                releaseYear: d.displayYear,
              );
            }
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  inWatchlist ? Icons.check : Icons.add,
                  color: Colors.white,
                  size: 26,
                ),
                const SizedBox(height: 6),
                const Text(
                  'My List',
                  style: TextStyle(
                    color: Colors.white70,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _startDownloadFlow({
    required int season,
    required int episode,
    MovieDetailResponse? detail,
  }) {
    final coordinator = ref.read(downloadCoordinatorProvider);
    final existing = coordinator.existingFor(
      tmdbId: widget.itemId,
      mediaType: widget.itemType,
      season: widget.itemType == 'tv' ? season : null,
      episode: widget.itemType == 'tv' ? episode : null,
    );
    if (existing != null) {
      _showExistingDownload(existing);
      return;
    }

    final settings = ref.read(playbackSettingsProvider);
    final torrentBlocked = ref.read(torrentEngineBlockedProvider);
    final showTorrent =
        (settings.torrentReadyForDownloads || kTorrentDemo) && !torrentBlocked;
    final showDirect = ref
            .read(sourceConfigProvider)
            .asData
            ?.value
            .vidvaultEnabled ??
        true;

    if (!showDirect && !showTorrent) {
      showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          title: const Text(
            'Downloads unavailable',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          content: const Text(
            'Offline downloads are disabled right now. Try again later.',
            style: TextStyle(color: Colors.white70, fontSize: 13),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('OK', style: TextStyle(color: Colors.white60)),
            ),
          ],
        ),
      );
      return;
    }

    // No torrent engine / user disabled torrenting: direct is the main source.
    if (!showTorrent) {
      unawaited(_openVidVaultDownload(
        season: season,
        episode: episode,
        detail: detail,
      ));
      return;
    }

    // Direct disabled by remote config but torrents are available.
    if (!showDirect) {
      _openTorrentDownload(
        season: season,
        episode: episode,
        detail: detail,
      );
      return;
    }

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Text(
                'Download from',
                style: TextStyle(
                  color: Colors.white,
                  fontFamily: 'SFProDisplay',
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.bolt, color: kPrimaryAccent),
              title: const Text(
                'Direct download',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'VidVault · 360p / 720p / 1080p',
                style: TextStyle(color: kTextMuted, fontSize: 11.5),
              ),
              trailing: const Icon(Icons.chevron_right, color: kTextMuted),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                unawaited(_openVidVaultDownload(
                  season: season,
                  episode: episode,
                  detail: detail,
                ));
              },
            ),
            ListTile(
              leading: const Icon(
                Icons.download_for_offline_outlined,
                color: Colors.white70,
              ),
              title: const Text(
                'Torrent',
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
              ),
              subtitle: const Text(
                'P2P releases · resumable',
                style: TextStyle(color: kTextMuted, fontSize: 11.5),
              ),
              trailing: const Icon(Icons.chevron_right, color: kTextMuted),
              onTap: () {
                Navigator.of(sheetCtx).pop();
                _openTorrentDownload(
                  season: season,
                  episode: episode,
                  detail: detail,
                );
              },
            ),
            const SizedBox(height: 10),
          ],
        ),
      ),
    );
  }

  void _openTorrentDownload({
    required int season,
    required int episode,
    MovieDetailResponse? detail,
  }) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => TorrentPickerScreen(
          itemId: widget.itemId,
          itemType: widget.itemType,
          season: season,
          episode: episode,
          title: detail?.displayTitle ?? detail?.title,
          posterPath: detail?.posterPath,
          episodeTitle: null,
          isDownloadMode: true,
        ),
      ),
    );
  }

  Future<void> _openVidVaultDownload({
    required int season,
    required int episode,
    MovieDetailResponse? detail,
  }) async {
    final started = await showDirectDownloadSheet(
      context: context,
      itemId: widget.itemId,
      itemType: widget.itemType,
      title: detail?.displayTitle ?? detail?.title,
      posterPath: detail?.posterPath,
      season: season,
      episode: episode,
    );
    if (started == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Download started'),
          action: SnackBarAction(
            label: 'View',
            textColor: kPrimaryAccent,
            onPressed: () => context.push('/downloads'),
          ),
          duration: const Duration(seconds: 4),
        ),
      );
    }
  }

  void _showExistingDownload(DownloadedItem item) {
    final coordinator = ref.read(downloadCoordinatorProvider);
    final canPlay = item.isCompleted && item.localFilePath != null;

    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text(
          'Already downloaded',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        content: Text(
          '${DownloadCoordinator.sourceLabel(item)}'
          '${item.quality == null ? '' : ' · ${item.quality}'} already exists on '
          'this device. Delete it to download a different version.',
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: Colors.white60),
            ),
          ),
          if (item.isPaused || item.isFailed)
            TextButton(
              onPressed: () {
                Navigator.of(ctx).pop();
                unawaited(coordinator.resume(item));
              },
              child: Text(
                item.isFailed ? 'Retry' : 'Resume',
                style: const TextStyle(color: Colors.white),
              ),
            ),
          TextButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              unawaited(coordinator.delete(item));
            },
            child: const Text(
              'Delete',
              style: TextStyle(
                color: Colors.redAccent,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          if (canPlay)
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
              onPressed: () {
                Navigator.of(ctx).pop();
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => DirectPlayerScreen(
                      itemId: item.tmdbId,
                      itemType: item.mediaType,
                      title: item.title,
                      season: item.season ?? 1,
                      episode: item.episode ?? 1,
                      localFilePath: item.localFilePath,
                    ),
                  ),
                );
              },
              child: const Text('Play'),
            ),
        ],
      ),
    );
  }
}

/// Helper for collection row: parts sorted oldest-first.
List<TmdbItem> sortedCollectionParts(List<TmdbItem> parts) =>
    [...parts]..sort((a, b) =>
        (a.releaseDate ?? '9999').compareTo(b.releaseDate ?? '9999'));

bool showsTabStrip(List<String> tabs) => tabs.length > 1;

/// The sections a title page offers, in order.
List<String> detailSectionTabs({
  required bool hasEpisodes,
  required bool hasCollection,
}) =>
    <String>[
      if (hasEpisodes) 'Episodes',
      if (hasCollection) 'Collection',
      'More Like This',
    ];

/// Red top-indicator tab strip matching the reference screenshots.
class _TitleTabs extends StatelessWidget {
  const _TitleTabs({
    required this.tabs,
    required this.selected,
    required this.onSelected,
  });

  final List<String> tabs;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Color(0xFF262626), width: 1)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: [
          for (var i = 0; i < tabs.length; i++)
            GestureDetector(
              onTap: () => onSelected(i),
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: EdgeInsets.only(right: i == tabs.length - 1 ? 0 : 28),
                child: IntrinsicWidth(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Top indicator bar (3.5dp red on active tab)
                      Container(
                        height: 3.5,
                        color: i == selected ? kPrimaryAccent : Colors.transparent,
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 10, bottom: 12),
                        child: Text(
                          tabs[i],
                          style: TextStyle(
                            fontSize: 15.5,
                            fontWeight: FontWeight.w700,
                            color: i == selected ? Colors.white : Colors.white54,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// S1:E2 "Episode title" + progress bar + "42m remaining" (or movie progress bar + "1h 42m remaining").
class _ProgressBlock extends StatelessWidget {
  const _ProgressBlock({required this.cw});

  final ContinueWatchingData cw;

  @override
  Widget build(BuildContext context) {
    if (cw.durationMs <= 0) return const SizedBox.shrink();
    final progress = (cw.progressMs / cw.durationMs).clamp(0.0, 1.0);
    final remainingMinutes =
        ((cw.durationMs - cw.progressMs).clamp(0, cw.durationMs) / 60000)
            .floor();
    final label = (cw.season != null && cw.episode != null)
        ? 'S${cw.season}:E${cw.episode}'
            '${(cw.episodeTitle ?? '').isEmpty ? '' : ' "${cw.episodeTitle}"'}'
        : null;

    final String remainingStr;
    if (remainingMinutes >= 60) {
      final hours = remainingMinutes ~/ 60;
      final mins = remainingMinutes % 60;
      remainingStr = mins > 0 ? '${hours}h ${mins}m' : '${hours}h';
    } else {
      remainingStr = '${remainingMinutes}m';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label != null) ...[
          Text(
            label,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
          const SizedBox(height: 6),
        ],
        Row(
          children: [
            Expanded(
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 2.5,
                backgroundColor: Colors.white24,
                valueColor: const AlwaysStoppedAnimation(kPrimaryAccent),
              ),
            ),
            const SizedBox(width: 14),
            if (remainingMinutes > 0)
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    remainingStr,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.white70,
                    ),
                  ),
                  const Text(
                    'remaining',
                    style: TextStyle(fontSize: 10, color: Colors.white60),
                  ),
                ],
              )
            else if (progress > 0.95)
              const Text(
                'Almost finished',
                style: TextStyle(fontSize: 10, color: Colors.white60),
              ),
          ],
        ),
      ],
    );
  }
}

class _SingleSectionHeader extends StatelessWidget {
  const _SingleSectionHeader({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Color(0xFF262626), width: 1)),
      ),
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 4),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }
}

const _gridDelegate3Col = SliverGridDelegateWithFixedCrossAxisCount(
  crossAxisCount: 3,
  crossAxisSpacing: 8,
  mainAxisSpacing: 8,
  childAspectRatio: 2 / 3,
);

class _PosterGridTile extends StatelessWidget {
  const _PosterGridTile({
    required this.item,
    required this.mediaType,
    this.fallbackIcon,
  });

  final TmdbItem item;
  final String mediaType;
  final IconData? fallbackIcon;

  @override
  Widget build(BuildContext context) {
    return TactileScale(
      child: GestureDetector(
        onTap: () => context.push('/details/${item.id}/$mediaType'),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: item.posterPath == null
              ? Container(
                  color: kBackgroundCard,
                  child: fallbackIcon != null
                      ? Icon(fallbackIcon, color: kTextVeryMuted)
                      : null,
                )
              : CachedNetworkImage(
                  cacheManager: AppImageCacheManager.instance,
                  memCacheWidth: 360,
                  imageUrl: item.posterUrl,
                  fit: BoxFit.cover,
                  placeholder: (_, _) => Container(color: kBackgroundCard),
                  errorWidget: (_, _, _) => Container(color: kBackgroundCard),
                ),
        ),
      ),
    );
  }
}

class _CollectionSliver extends StatelessWidget {
  const _CollectionSliver({required this.collection});

  final AsyncValue<CollectionResponse?> collection;

  @override
  Widget build(BuildContext context) {
    return collection.maybeWhen(
      data: (coll) {
        if (coll == null || coll.parts.isEmpty) {
          return const SliverToBoxAdapter(child: SizedBox.shrink());
        }
        final parts = sortedCollectionParts(coll.parts);
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          sliver: SliverGrid(
            gridDelegate: _gridDelegate3Col,
            delegate: SliverChildBuilderDelegate(
              (_, i) => _PosterGridTile(item: parts[i], mediaType: 'movie'),
              childCount: parts.length,
            ),
          ),
        );
      },
      orElse: () => const SliverToBoxAdapter(child: SizedBox.shrink()),
    );
  }
}

class _MoreLikeThisSliver extends StatelessWidget {
  const _MoreLikeThisSliver({required this.more});

  final AsyncValue<List<TmdbItem>> more;

  @override
  Widget build(BuildContext context) {
    return more.when(
      loading: () => SliverPadding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        sliver: SliverGrid(
          gridDelegate: _gridDelegate3Col,
          delegate: SliverChildBuilderDelegate(
            (_, _) => Container(
              decoration: BoxDecoration(
                color: const Color(0xFF1A1A1A),
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            childCount: 6,
          ),
        ),
      ),
      error: (_, _) => const SliverToBoxAdapter(child: SizedBox.shrink()),
      data: (items) {
        if (items.isEmpty) {
          return const SliverToBoxAdapter(child: SizedBox.shrink());
        }
        return SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          sliver: SliverGrid(
            gridDelegate: _gridDelegate3Col,
            delegate: SliverChildBuilderDelegate(
              (_, i) {
                final it = items[i];
                return _PosterGridTile(
                  item: it,
                  mediaType: it.resolvedMediaType,
                  fallbackIcon: Icons.movie_outlined,
                );
              },
              childCount: items.length,
            ),
          ),
        );
      },
    );
  }
}

class _SeasonHeaderBar extends StatelessWidget {
  const _SeasonHeaderBar({
    required this.seasons,
    required this.selectedSeason,
    required this.onSeasonChanged,
    required this.onOpenDetails,
  });

  final List<Season> seasons;
  final int selectedSeason;
  final ValueChanged<int> onSeasonChanged;
  final VoidCallback onOpenDetails;

  @override
  Widget build(BuildContext context) {
    final validSeasons = seasons.where((s) => s.seasonNumber > 0).toList();
    final list = validSeasons.isNotEmpty ? validSeasons : seasons;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 14, 4, 10),
      child: Row(
        children: [
          PopupMenuButton<int>(
            color: const Color(0xFF262629),
            initialValue: selectedSeason,
            onSelected: onSeasonChanged,
            itemBuilder: (_) => [
              for (final s in list)
                PopupMenuItem<int>(
                  value: s.seasonNumber,
                  child: Row(
                    children: [
                      SizedBox(
                        width: 24,
                        child: s.seasonNumber == selectedSeason
                            ? const Icon(Icons.check, color: Colors.white, size: 18)
                            : null,
                      ),
                      Text(
                        'Season ${s.seasonNumber}',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: s.seasonNumber == selectedSeason
                              ? FontWeight.w700
                              : FontWeight.w400,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: BoxDecoration(
                color: const Color(0xFF262626),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Season $selectedSeason',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 6),
                  const Icon(Icons.arrow_drop_down, color: Colors.white, size: 20),
                ],
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            icon: const Icon(Icons.info_outline, color: Colors.white70, size: 22),
            onPressed: onOpenDetails,
            tooltip: 'Maturity & Details',
          ),
        ],
      ),
    );
  }
}

class _EpisodesListSliver extends ConsumerWidget {
  const _EpisodesListSliver({
    required this.tvId,
    required this.season,
    required this.showTitle,
    required this.onPlay,
    required this.onDownloadEpisode,
    this.continuingSeason,
    this.continuingEpisode,
    this.continuingProgress,
  });

  final int tvId;
  final int season;
  final String showTitle;
  final int? continuingSeason;
  final int? continuingEpisode;
  final double? continuingProgress;
  final void Function(int season, int episode) onPlay;
  final void Function(int season, int episode) onDownloadEpisode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final seasonAsync = ref.watch(seasonDetailsProvider((tvId, season)));

    return seasonAsync.when(
      loading: () => const SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: CircularProgressIndicator(color: Colors.white)),
        ),
      ),
      error: (e, _) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Center(
            child: Text(
              'Failed to load episodes: $e',
              style: const TextStyle(color: Colors.white70),
            ),
          ),
        ),
      ),
      data: (s) {
        final downloads =
            ref.watch(downloadsProvider).value ?? const <DownloadedItem>[];
        final profileId = ref.watch(profileIdProvider);
        final epProgressMap = ref.watch(episodeProgressMapProvider((
              profileId: profileId,
              tmdbId: tvId,
              season: season,
            ))).value ??
            const <int, double>{};

        return SliverList.builder(
          itemCount: s.episodes.length,
          itemBuilder: (itemCtx, index) {
            final ep = s.episodes[index];
            final dl = downloads
                .where(
                  (d) =>
                      d.tmdbId == tvId &&
                      d.season == season &&
                      d.episode == ep.episodeNumber,
                )
                .firstOrNull;

            double? progress;
            if (continuingSeason == season &&
                continuingEpisode == ep.episodeNumber) {
              progress = continuingProgress;
            }
            progress ??= epProgressMap[ep.episodeNumber];

            return _EpisodeItem(
              episode: ep,
              isContinuing: continuingSeason == season &&
                  continuingEpisode == ep.episodeNumber,
              progress: progress,
              downloadItem: dl,
              onTap: () {
                if (dl != null && dl.isCompleted && dl.localFilePath != null) {
                  Navigator.of(context, rootNavigator: true).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DirectPlayerScreen(
                        itemId: tvId,
                        itemType: 'tv',
                        title: showTitle,
                        season: season,
                        episode: ep.episodeNumber,
                        localFilePath: dl.localFilePath,
                      ),
                    ),
                  );
                } else {
                  onPlay(season, ep.episodeNumber);
                }
              },
              onDownload: () => onDownloadEpisode(season, ep.episodeNumber),
              onManageDownload: dl != null && dl.isCompleted
                  ? (item) => _showDownloadedSheet(context, ref, item, ep)
                  : null,
            );
          },
        );
      },
    );
  }
}

void _showDownloadedSheet(
  BuildContext context,
  WidgetRef ref,
  DownloadedItem item,
  Episode ep,
) {
  showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF1E1E1E),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
    ),
    builder: (sheetCtx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 10),
            child: Row(
              children: [
                const DownloadedPhoneIcon(size: 24, color: Colors.white),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'S${item.season}:E${item.episode} "${ep.name ?? ''}"',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 15,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        item.fileSizeLabel ?? 'Downloaded to device',
                        style: const TextStyle(color: Colors.white60, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const Divider(color: Colors.white12),
          ListTile(
            leading: const Icon(Icons.play_circle_fill, color: Colors.white, size: 26),
            title: const Text('Play Offline', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            onTap: () {
              Navigator.of(sheetCtx).pop();
              Navigator.of(context, rootNavigator: true).push(
                MaterialPageRoute<void>(
                  builder: (_) => DirectPlayerScreen(
                    itemId: item.tmdbId,
                    itemType: item.mediaType,
                    title: item.title,
                    season: item.season ?? 1,
                    episode: item.episode ?? 1,
                    localFilePath: item.localFilePath,
                  ),
                ),
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 24),
            title: const Text('Delete Download', style: TextStyle(color: Colors.redAccent)),
            onTap: () {
              Navigator.of(sheetCtx).pop();
              unawaited(ref.read(downloadCoordinatorProvider).delete(item));
            },
          ),
        ],
      ),
    ),
  );
}

/// Episode row matching `seriesepisode.webp`:
/// Row 1: 16:9 thumbnail + title & duration + download button.
/// Row 2: full-width synopsis below thumbnail.
class _EpisodeItem extends StatelessWidget {
  const _EpisodeItem({
    required this.episode,
    required this.isContinuing,
    required this.onTap,
    required this.onDownload,
    this.progress,
    this.downloadItem,
    this.onManageDownload,
  });

  final Episode episode;
  final bool isContinuing;
  final double? progress;
  final VoidCallback onTap;
  final VoidCallback onDownload;
  final DownloadedItem? downloadItem;
  final void Function(DownloadedItem item)? onManageDownload;

  @override
  Widget build(BuildContext context) {
    final title = episode.name?.trim().isNotEmpty == true
        ? '${episode.episodeNumber}. ${episode.name!.trim()}'
        : '${episode.episodeNumber}. Episode ${episode.episodeNumber}';
    final runtime = episode.runtime != null && episode.runtime! > 0
        ? '${episode.runtime}m'
        : '';

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // 16:9 Thumbnail
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: SizedBox(
                    width: 132,
                    height: 74,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (episode.stillPath != null)
                          CachedNetworkImage(
                            cacheManager: AppImageCacheManager.instance,
                            memCacheWidth: 400,
                            imageUrl: episode.stillUrl,
                            fit: BoxFit.cover,
                            errorWidget: (_, _, _) => Container(color: const Color(0xFF1C1C1E)),
                          )
                        else
                          Container(color: const Color(0xFF1C1C1E)),
                        Container(color: Colors.black26),
                        Center(
                          child: Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: Colors.black45,
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white, width: 1.5),
                            ),
                            child: const Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                          ),
                        ),
                        if (progress != null && progress! > 0)
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: SizedBox(
                              height: 3.5,
                              child: LinearProgressIndicator(
                                value: progress!.clamp(0.0, 1.0),
                                backgroundColor: const Color(0xFF333333),
                                valueColor: const AlwaysStoppedAnimation<Color>(kPrimaryAccent),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 14),

                // Title & Duration
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (runtime.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          runtime,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),

                // Per-episode download button (Netflix style: phone checkmark if downloaded)
                if (downloadItem != null && downloadItem!.isCompleted)
                  IconButton(
                    icon: const DownloadedPhoneIcon(size: 24, color: Colors.white),
                    onPressed: () {
                      if (onManageDownload != null) {
                        onManageDownload!(downloadItem!);
                      } else {
                        onDownload();
                      }
                    },
                    tooltip: 'Downloaded to device',
                  )
                else if (downloadItem != null && downloadItem!.isDownloading)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(
                        value: downloadItem!.progress > 0 ? downloadItem!.progress : null,
                        strokeWidth: 2.2,
                        valueColor: const AlwaysStoppedAnimation<Color>(kPrimaryAccent),
                        backgroundColor: Colors.white24,
                      ),
                    ),
                  )
                else
                  IconButton(
                    icon: const Icon(Icons.file_download_outlined, color: Colors.white, size: 26),
                    onPressed: onDownload,
                    tooltip: 'Download',
                  ),
              ],
            ),
            if ((episode.overview ?? '').trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                episode.overview!.trim(),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12.5,
                  height: 1.35,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
