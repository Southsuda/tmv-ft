/// Details, at 10 feet — redesigned to match `movieabout.jpg`,
/// `tvshowabout_top.jpg`, `tvshowabout_bottom.jpg`, `tvshowselector.jpg`, and
/// `morelikethis.jpg`.
///
/// Uses the same Riverpod providers (`detailsProvider`, `creditsProvider`,
/// `moreLikeThisProvider`, `collectionProvider`, `seasonDetailsProvider`) with
/// zero changes to phone behavior.
library;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/play_sources.dart';
import '../../core/providers.dart';
import '../../core/settings_service.dart';
import '../../data/db/app_db.dart';
import '../../data/models/tmdb_models.dart';
import '../../shared/logger.dart';
import '../../shared/motion.dart';
import '../../shared/tv_widgets.dart';
import 'details_screen.dart'
    show
        collectionProvider,
        creditsProvider,
        detailsProvider,
        moreLikeThisProvider,
        seasonDetailsProvider;
import 'tv_credits_overlay.dart';
import 'tv_episodes_selector.dart';
import 'tv_more_like_this_view.dart';

enum _DetailsView { overview, episodes, moreLikeThis, credits }

class TvDetailsScreen extends ConsumerStatefulWidget {
  const TvDetailsScreen({
    super.key,
    required this.itemId,
    required this.itemType,
  });

  final int itemId;
  final String itemType;

  @override
  ConsumerState<TvDetailsScreen> createState() => _TvDetailsScreenState();
}

class _TvDetailsScreenState extends ConsumerState<TvDetailsScreen> {
  _DetailsView _view = _DetailsView.overview;
  bool _initialFocusDone = false;
  final FocusNode _playNode = FocusNode(debugLabel: 'details:play');
  final FocusNode _episodesNode = FocusNode(debugLabel: 'details:episodes');
  final FocusNode _moreNode = FocusNode(debugLabel: 'details:more');
  final FocusNode _creditsNode = FocusNode(debugLabel: 'details:credits');

  @override
  void dispose() {
    _playNode.dispose();
    _episodesNode.dispose();
    _moreNode.dispose();
    _creditsNode.dispose();
    super.dispose();
  }

  void _openView(_DetailsView view) {
    setState(() {
      _initialFocusDone = true;
      _view = view;
    });
  }

  void _returnToOverview(FocusNode restoreTarget) {
    setState(() => _view = _DetailsView.overview);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && restoreTarget.canRequestFocus) {
        restoreTarget.requestFocus();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final args = (widget.itemId, widget.itemType);
    final detailsAsync = ref.watch(detailsProvider(args));
    final credits = ref.watch(creditsProvider(args)).value;
    final collection = ref.watch(collectionProvider(args)).value;
    final more = ref.watch(moreLikeThisProvider(args)).value ?? const <TmdbItem>[];
    final inList = ref
            .watch(watchlistProvider)
            .value
            ?.any((w) => w.tmdbId == widget.itemId) ??
        false;
    final cw = ref
        .watch(continueWatchingProvider)
        .value
        ?.where((c) => c.tmdbId == widget.itemId)
        .firstOrNull;
    final settings = ref.watch(playbackSettingsProvider);
    final isSeries = widget.itemType == 'tv';

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: detailsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('Failed to load details', style: TvText.section),
              const SizedBox(height: 8),
              Text('$e', style: TvText.caption),
              const SizedBox(height: 16),
              TvButton(
                label: 'Back',
                autofocus: true,
                onSelect: () => context.pop(),
              ),
            ],
          ),
        ),
        data: (d) {
          final hasEpisodes = isSeries && (d.seasons?.isNotEmpty ?? false);
          final targetSeason = cw?.season ?? _defaultSeason(d.seasons);
          final targetEpisode = cw?.episode ?? 1;

          return CrossSlideSwitcher(
            duration: const Duration(milliseconds: 180),
            slideOffset: const Offset(0.025, 0),
            expand: true,
            child: KeyedSubtree(
              key: ValueKey(_view),
              child: switch (_view) {
                _DetailsView.episodes => TvEpisodesSelector(
                    itemId: widget.itemId,
                    detail: d,
                    initialSeason: targetSeason,
                    initialEpisode: targetEpisode,
                    onPlayEpisode: (s, e) => _play(season: s, episode: e),
                    onBack: () => _returnToOverview(_episodesNode),
                  ),
                _DetailsView.moreLikeThis => TvMoreLikeThisView(
                    itemId: widget.itemId,
                    itemType: widget.itemType,
                    detail: d,
                    recommendations: more,
                    collection: collection,
                    onSelectItem: (it) =>
                        context.push('/details/${it.id}/${it.resolvedMediaType}'),
                    onBack: () => _returnToOverview(_moreNode),
                  ),
                _DetailsView.credits => TvCreditsOverlay(
                    itemId: widget.itemId,
                    itemType: widget.itemType,
                    detail: d,
                    credits: credits,
                    onBack: () => _returnToOverview(_creditsNode),
                  ),
                _DetailsView.overview => _OverviewBody(
                    itemId: widget.itemId,
                    itemType: widget.itemType,
                    detail: d,
                    credits: credits,
                    collection: collection,
                    cw: cw,
                    inList: inList,
                    hasEpisodes: hasEpisodes,
                    targetSeason: targetSeason,
                    targetEpisode: targetEpisode,
                    preferredSource: settings.preferredSource,
                    autofocusPlay: !_initialFocusDone,
                    playNode: _playNode,
                    episodesNode: _episodesNode,
                    moreNode: _moreNode,
                    creditsNode: _creditsNode,
                    onPlay: () => _play(
                      season: targetSeason,
                      episode: targetEpisode,
                      autoResume: cw != null,
                    ),
                    onPlayFromBeginning: () => _play(
                      season: 1,
                      episode: 1,
                      startOver: true,
                    ),
                    onOpenEpisodes: () => _openView(_DetailsView.episodes),
                    onOpenMore: () => _openView(_DetailsView.moreLikeThis),
                    onOpenSource: _pickSourceDialog,
                    onToggleList: () => _toggleList(d, inList),
                    onOpenCredits: () => _openView(_DetailsView.credits),
                    onRemoveCw: _removeFromCw,
                    onOpenCollectionItem: (it) =>
                        context.push('/details/${it.id}/${it.resolvedMediaType}'),
                  ),
              },
            ),
          );
        },
      ),
    );
  }

  int _defaultSeason(List<Season>? seasons) {
    if (seasons == null || seasons.isEmpty) return 1;
    final firstRegular = seasons.where((s) => s.seasonNumber > 0).firstOrNull;
    return firstRegular?.seasonNumber ?? seasons.first.seasonNumber;
  }

  Future<void> _toggleList(MovieDetailResponse d, bool inList) async {
    final repo = ref.read(movieRepoProvider);
    final profileId = ref.read(profileIdProvider);
    final ownerId = ref.read(ownerIdProvider);
    if (inList) {
      await repo.removeFromWatchlist(widget.itemId, profileId, ownerId);
      log('tv details: removed ${widget.itemId} from list');
      return;
    }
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
    log('tv details: added ${widget.itemId} to list');
  }

  Future<void> _removeFromCw() async {
    await ref.read(movieRepoProvider).removeFromContinueWatching(
          widget.itemId,
          ref.read(profileIdProvider),
          ref.read(ownerIdProvider),
        );
    log('tv details: removed ${widget.itemId} from continue watching');
  }

  Future<void> _pickSourceDialog() async {
    final settings = ref.read(playbackSettingsProvider);
    final sources = PlaySource.values.where((s) => s.enabled).toList();
    final picked = await showTvChoiceDialog<String>(
      context,
      title: 'Stream Source',
      choices: [
        for (final s in sources)
          TvChoice(
            label: s.label,
            subtitle:
                s.kind == SourceKind.direct ? 'Native stream' : 'Web embed',
            value: s.label,
            selected:
                s.label.toLowerCase() == settings.preferredSource.toLowerCase(),
          ),
      ],
    );
    if (picked == null || !mounted) return;
    await ref.read(settingsServiceProvider).setPreferredSource(picked);
    ref.read(playbackSettingsProvider.notifier).set(
          ref.read(settingsServiceProvider).playback,
        );
  }

  void _play({
    int season = 1,
    int episode = 1,
    bool autoResume = false,
    bool startOver = false,
  }) {
    log('tv details play: ${widget.itemId}/${widget.itemType} s=$season e=$episode autoResume=$autoResume startOver=$startOver');
    final query = <String>[
      'season=$season',
      'episode=$episode',
      if (autoResume) 'autoResume=true',
      if (startOver) 'startOver=true',
    ].join('&');
    context.push('/player/${widget.itemId}/${widget.itemType}?$query');
  }
}

class _OverviewBody extends ConsumerWidget {
  const _OverviewBody({
    required this.itemId,
    required this.itemType,
    required this.detail,
    required this.credits,
    required this.collection,
    required this.cw,
    required this.inList,
    required this.hasEpisodes,
    required this.targetSeason,
    required this.targetEpisode,
    required this.preferredSource,
    required this.autofocusPlay,
    required this.playNode,
    required this.episodesNode,
    required this.moreNode,
    required this.creditsNode,
    required this.onPlay,
    required this.onPlayFromBeginning,
    required this.onOpenEpisodes,
    required this.onOpenMore,
    required this.onOpenSource,
    required this.onToggleList,
    required this.onOpenCredits,
    required this.onRemoveCw,
    required this.onOpenCollectionItem,
  });

  final int itemId;
  final String itemType;
  final MovieDetailResponse detail;
  final CreditsResponse? credits;
  final CollectionResponse? collection;
  final ContinueWatchingData? cw;
  final bool inList;
  final bool hasEpisodes;
  final int targetSeason;
  final int targetEpisode;
  final String preferredSource;
  final bool autofocusPlay;
  final FocusNode playNode;
  final FocusNode episodesNode;
  final FocusNode moreNode;
  final FocusNode creditsNode;
  final VoidCallback onPlay;
  final VoidCallback onPlayFromBeginning;
  final VoidCallback onOpenEpisodes;
  final VoidCallback onOpenMore;
  final VoidCallback onOpenSource;
  final VoidCallback onToggleList;
  final VoidCallback onOpenCredits;
  final VoidCallback onRemoveCw;
  final void Function(TmdbItem item) onOpenCollectionItem;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isSeries = itemType == 'tv';
    final isResuming = cw != null && cw!.progressMs > 30000;
    final seasonData = isSeries
        ? ref.watch(seasonDetailsProvider((itemId, targetSeason))).value
        : null;
    final activeEp = seasonData?.episodes
        .where((e) => e.episodeNumber == targetEpisode)
        .firstOrNull;

    final backdropPath = (activeEp?.stillPath?.isNotEmpty == true && isResuming)
        ? activeEp!.stillPath
        : detail.backdropPath;
    final backdropUrl = backdropPath != null && backdropPath.isNotEmpty
        ? 'https://image.tmdb.org/t/p/w1280$backdropPath'
        : null;

    final lengthLabel = isSeries
        ? '${detail.numberOfSeasons ?? (detail.seasons?.length ?? 0)} '
            'Season${(detail.numberOfSeasons ?? 1) == 1 ? '' : 's'}'
        : (detail.runtimeDisplay.isNotEmpty ? detail.runtimeDisplay : 'Film');

    final cert = detail.certification;
    final descriptors = detail.ratingDescriptors.isNotEmpty
        ? detail.ratingDescriptors.take(5).join(', ')
        : (detail.genres?.take(3).map((g) => g.name).join(', ') ?? '');

    final episodeTitle = isSeries
        ? (cw?.episodeTitle?.isNotEmpty == true
            ? cw!.episodeTitle
            : activeEp?.name)
        : null;
    final synopsis = (isSeries &&
            (cw?.episodeOverview?.isNotEmpty == true ||
                activeEp?.overview?.isNotEmpty == true))
        ? (cw?.episodeOverview?.isNotEmpty == true
            ? cw!.episodeOverview!
            : activeEp!.overview!)
        : (detail.overview ?? '');

    final castList =
        credits?.cast.take(3).map((c) => c.name).toList() ?? const <String>[];
    final directors = credits?.crew
            .where((c) => c.job.toLowerCase() == 'director')
            .map((c) => c.name)
            .toSet()
            .take(2)
            .toList() ??
        const <String>[];
    final creators = detail.createdBy?.take(2).map((c) => c.name).toList() ??
        const <String>[];

    final playLabel = isSeries
        ? (isResuming
            ? 'Resume Season $targetSeason: Episode $targetEpisode'
            : 'Play Season $targetSeason: Episode $targetEpisode')
        : (isResuming ? 'Resume' : 'Play');

    final remaining = isResuming
        ? formatRemainingDuration(cw!.durationMs - cw!.progressMs)
        : '';

    final collectionParts = collection?.parts ?? const <TmdbItem>[];

    return Stack(
      fit: StackFit.expand,
      children: [
        // ── Full-Bleed Right Backdrop ────────────────────────────────────
        if (backdropUrl != null)
          Positioned(
            right: 0,
            top: 0,
            width: 650,
            height: 440,
            child: CachedNetworkImage(
              imageUrl: backdropUrl,
              memCacheWidth: tvImagePx(context, 650),
              fit: BoxFit.cover,
              alignment: const Alignment(0.2, -0.3),
              placeholder: (_, __) => const SizedBox.shrink(),
              errorWidget: (_, __, ___) => const SizedBox.shrink(),
            ),
          ),

        // ── Left + Bottom Black Gradients ────────────────────────────────
        const Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    Color(0xFF000000),
                    Color(0xFA000000),
                    Color(0x99000000),
                    Color(0x00000000),
                  ],
                  stops: [0.0, 0.34, 0.56, 0.78],
                ),
              ),
            ),
          ),
        ),
        const Positioned.fill(
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Color(0xFF000000),
                    Color(0xD8000000),
                    Color(0x00000000),
                  ],
                  stops: [0.0, 0.24, 0.58],
                ),
              ),
            ),
          ),
        ),

        // ── Foreground Scrollable Content ────────────────────────────────
        SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(48, 28, 48, 36),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 440,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TvTitleLogo(
                      itemId: itemId,
                      mediaType: itemType,
                      fallbackTitle: detail.displayTitle,
                      height: 62,
                      maxWidth: 360,
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        if (detail.displayYear.isNotEmpty) ...[
                          Text(detail.displayYear, style: TvText.heroMeta),
                          const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 10),
                            child: Text('·', style: TvText.heroMeta),
                          ),
                        ],
                        Text(lengthLabel, style: TvText.heroMeta),
                        const SizedBox(width: 14),
                        const TvMetadataBadges(
                          qualityLabel: 'HD',
                          audioLabel: '5.1',
                          hasSubtitles: true,
                        ),
                      ],
                    ),
                    if ((cert.isNotEmpty && cert != 'NR') ||
                        descriptors.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (cert.isNotEmpty && cert != 'NR') ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: const Color(0xFF4D4D4D),
                                borderRadius: BorderRadius.circular(3),
                              ),
                              child: Text(
                                cert,
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                          ],
                          if (descriptors.isNotEmpty)
                            Expanded(
                              child: Text(
                                descriptors,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 12.5,
                                  color: Color(0xFFD0D0D0),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (!isSeries && detail.voteAverage >= 7.5) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Container(
                            width: 24,
                            height: 24,
                            decoration: BoxDecoration(
                              color: kPrimaryAccent,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Icon(
                              Icons.thumb_up_rounded,
                              size: 14,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            'Most Liked  ·  ★ ${detail.displayRating}',
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (episodeTitle != null && episodeTitle.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Text(
                        episodeTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ],
                    if (isResuming && remaining.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Container(
                            width: 110,
                            height: 3.5,
                            decoration: BoxDecoration(
                              color: const Color(0xFF525252),
                              borderRadius: BorderRadius.circular(2),
                            ),
                            alignment: Alignment.centerLeft,
                            child: FractionallySizedBox(
                              widthFactor: cw!.durationMs > 0
                                  ? (cw!.progressMs / cw!.durationMs)
                                      .clamp(0.0, 1.0)
                                  : 0.0,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: kPrimaryAccent,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            remaining,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFFD9D9D9),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (synopsis.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Text(
                        synopsis,
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: TvText.heroSynopsis,
                      ),
                    ],
                    if (castList.isNotEmpty ||
                        directors.isNotEmpty ||
                        creators.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      if (castList.isNotEmpty)
                        Text(
                          'Cast: ${castList.join(', ')}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: Color(0xFFC2C2C2),
                          ),
                        ),
                      if (!isSeries && directors.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            'Director: ${directors.join(', ')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFFC2C2C2),
                            ),
                          ),
                        ),
                      if (isSeries && creators.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            'Creator: ${creators.join(', ')}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFFC2C2C2),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 18),

              // ── Vertical Action Menu ───────────────────────────────────
              TvActionMenuItem(
                focusNode: playNode,
                focusId: 'details:play',
                label: playLabel,
                icon: Icons.play_arrow_rounded,
                autofocus: autofocusPlay,
                onSelect: onPlay,
              ),
              if (isResuming)
                TvActionMenuItem(
                  focusId: 'details:replay',
                  label: isSeries
                      ? 'Play from S1: E1'
                      : 'Play from Beginning',
                  icon: Icons.replay_rounded,
                  onSelect: onPlayFromBeginning,
                ),
              if (hasEpisodes)
                TvActionMenuItem(
                  focusNode: episodesNode,
                  focusId: 'details:episodes',
                  label: 'More Episodes',
                  icon: Icons.layers_outlined,
                  onSelect: onOpenEpisodes,
                ),
              TvActionMenuItem(
                focusNode: moreNode,
                focusId: 'details:more',
                label: 'More Like This',
                icon: Icons.grid_view_rounded,
                onSelect: onOpenMore,
              ),
              TvActionMenuItem(
                focusId: 'details:source',
                label: 'Source & Subtitles',
                subtitle: preferredSource,
                icon: Icons.subtitles_outlined,
                onSelect: onOpenSource,
              ),
              TvActionMenuItem(
                focusId: 'details:list',
                label: inList ? 'In My List' : 'Add to My List',
                icon: inList ? Icons.check_rounded : Icons.add_rounded,
                onSelect: onToggleList,
              ),
              TvActionMenuItem(
                focusNode: creditsNode,
                focusId: 'details:credits',
                label: 'Credits & More Info',
                icon: Icons.info_outline_rounded,
                onSelect: onOpenCredits,
              ),
              if (cw != null)
                TvActionMenuItem(
                  focusId: 'details:remove-cw',
                  label: 'Remove from Continue Watching',
                  icon: Icons.close_rounded,
                  onSelect: onRemoveCw,
                ),

              // ── Optional Collection Peek ───────────────────────────────
              if (collectionParts.isNotEmpty) ...[
                const SizedBox(height: 24),
                Row(
                  children: [
                    const Icon(
                      Icons.collections_bookmark_outlined,
                      size: 18,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      collection!.name,
                      style: const TextStyle(
                        fontFamily: 'SFProDisplay',
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SizedBox(
                  height: 112,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: collectionParts.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 12),
                    itemBuilder: (context, i) {
                      final part = collectionParts[i];
                      final img = part.backdropPath ?? part.posterPath;
                      return SizedBox(
                        width: 196,
                        height: 110,
                        child: TvFocusable(
                          focusId: 'details:col:${part.id}',
                          focusColor: TvDims.focusBorderColor,
                          scale: 1.0,
                          borderRadius: BorderRadius.circular(3),
                          onSelect: () => onOpenCollectionItem(part),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                if (img == null)
                                  Container(color: kBackgroundCard)
                                else
                                  CachedNetworkImage(
                                    imageUrl:
                                        'https://image.tmdb.org/t/p/w500$img',
                                    memCacheWidth: tvImagePx(context, 196),
                                    fit: BoxFit.cover,
                                    placeholder: (_, __) =>
                                        Container(color: kBackgroundCard),
                                    errorWidget: (_, __, ___) =>
                                        Container(color: kBackgroundCard),
                                  ),
                                const DecoratedBox(
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        Colors.transparent,
                                        Color(0xCC000000),
                                      ],
                                      stops: [0.45, 1.0],
                                    ),
                                  ),
                                ),
                                Positioned(
                                  left: 8,
                                  right: 8,
                                  bottom: 6,
                                  child: Text(
                                    part.displayTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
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
            ],
          ),
        ),
      ],
    );
  }
}
