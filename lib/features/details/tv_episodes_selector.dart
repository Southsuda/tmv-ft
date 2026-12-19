/// 2-pane Episodes Selector matching `tvshowselector.jpg`:
/// Left pane = compact Title Logo + metadata + outlined season selector.
/// Right pane = Season header + maturity descriptors + 16:9 episode stills
/// (`S1: E1` badge, 3 dp white focus ring) + episode title, synopsis & runtime.
library;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/providers.dart';
import '../../data/models/tmdb_models.dart';
import '../../shared/tv_widgets.dart';
import 'details_screen.dart' show seasonDetailsProvider;

class TvEpisodesSelector extends ConsumerStatefulWidget {
  const TvEpisodesSelector({
    super.key,
    required this.itemId,
    required this.detail,
    required this.initialSeason,
    this.initialEpisode = 1,
    required this.onPlayEpisode,
    required this.onBack,
  });

  final int itemId;
  final MovieDetailResponse detail;
  final int initialSeason;
  final int initialEpisode;
  final void Function(int season, int episode) onPlayEpisode;
  final VoidCallback onBack;

  @override
  ConsumerState<TvEpisodesSelector> createState() => _TvEpisodesSelectorState();
}

class _TvEpisodesSelectorState extends ConsumerState<TvEpisodesSelector> {
  late int _selectedSeason;
  final Map<int, FocusNode> _seasonNodes = {};
  final Map<int, FocusNode> _episodeNodes = {};
  bool _initialEpisodeFocused = false;

  late final List<Season> _orderedSeasons = _sortSeasons(
    widget.detail.seasons ?? const [],
  );

  List<Season> _sortSeasons(List<Season> raw) {
    final regular = raw.where((s) => s.seasonNumber > 0).toList()
      ..sort((a, b) => a.seasonNumber.compareTo(b.seasonNumber));
    final specials = raw.where((s) => s.seasonNumber <= 0).toList();
    return [...regular, ...specials];
  }

  FocusNode _seasonNode(int seasonNum) => _seasonNodes.putIfAbsent(
        seasonNum,
        () => FocusNode(debugLabel: 'ep_season:$seasonNum'),
      );

  FocusNode _episodeNode(int epNum) => _episodeNodes.putIfAbsent(
        epNum,
        () => FocusNode(debugLabel: 'ep_card:$epNum'),
      );

  @override
  void initState() {
    super.initState();
    final hasInitial =
        _orderedSeasons.any((s) => s.seasonNumber == widget.initialSeason);
    _selectedSeason = hasInitial
        ? widget.initialSeason
        : (_orderedSeasons.isNotEmpty ? _orderedSeasons.first.seasonNumber : 1);
  }

  @override
  void dispose() {
    for (final n in _seasonNodes.values) {
      n.dispose();
    }
    for (final n in _episodeNodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  void _focusSeasonPane() {
    _seasonNode(_selectedSeason).requestFocus();
  }

  void _focusEpisodePane(List<Episode> episodes) {
    if (episodes.isEmpty) return;
    final targetEp = _selectedSeason == widget.initialSeason
        ? episodes
            .where((e) => e.episodeNumber == widget.initialEpisode)
            .firstOrNull
        : null;
    final epNum = (targetEp ?? episodes.first).episodeNumber;
    _episodeNode(epNum).requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.detail;
    final seasonAsync =
        ref.watch(seasonDetailsProvider((widget.itemId, _selectedSeason)));
    final profileId = ref.watch(profileIdProvider);
    final progressMap = ref
            .watch(episodeProgressMapProvider((
              profileId: profileId,
              tmdbId: widget.itemId,
              season: _selectedSeason,
            )))
            .value ??
        const <int, double>{};

    final activeSeasonObj = _orderedSeasons
        .where((s) => s.seasonNumber == _selectedSeason)
        .firstOrNull;
    final seasonTitle = activeSeasonObj?.name?.isNotEmpty == true
        ? activeSeasonObj!.name!
        : 'Season $_selectedSeason';
    final totalSeasons = d.numberOfSeasons ?? _orderedSeasons.length;
    final descriptors = d.ratingDescriptors.take(4).join(', ');
    final cert = d.certification;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) widget.onBack();
      },
      child: Scaffold(
        backgroundColor: kBackgroundDark,
        body: Padding(
          padding: const EdgeInsets.fromLTRB(48, 28, 48, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Left Pane: Logo + Seasons ────────────────────────────────
              SizedBox(
                width: 268,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TvTitleLogo(
                      itemId: widget.itemId,
                      mediaType: 'tv',
                      fallbackTitle: d.displayTitle,
                      height: 44,
                      maxWidth: 240,
                      fallbackStyle: TvText.section.copyWith(fontSize: 26),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      [
                        if (d.displayYear.isNotEmpty) d.displayYear,
                        '$totalSeasons Season${totalSeasons == 1 ? '' : 's'}',
                      ].join('   ·   '),
                      style: TvText.heroMeta,
                    ),
                    const SizedBox(height: 24),
                    Expanded(
                      child: CallbackShortcuts(
                        bindings: {
                          const SingleActivator(LogicalKeyboardKey.arrowRight):
                              () {
                            final eps = seasonAsync.value?.episodes ?? const [];
                            _focusEpisodePane(eps);
                          },
                        },
                        child: ListView.separated(
                          padding: const EdgeInsets.only(bottom: 24),
                          itemCount: _orderedSeasons.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 4),
                          itemBuilder: (context, i) {
                            final s = _orderedSeasons[i];
                            final selected = s.seasonNumber == _selectedSeason;
                            final label = s.name?.isNotEmpty == true
                                ? s.name!
                                : (s.seasonNumber == 0
                                    ? 'Specials'
                                    : 'Season ${s.seasonNumber}');
                            return _SeasonRow(
                              focusNode: _seasonNode(s.seasonNumber),
                              label: label,
                              episodeCount: s.episodeCount,
                              selected: selected,
                              autofocus:
                                  selected && !_initialEpisodeFocused,
                              onFocused: () {
                                if (_selectedSeason != s.seasonNumber) {
                                  setState(
                                      () => _selectedSeason = s.seasonNumber);
                                }
                              },
                              onSelect: () {
                                if (_selectedSeason != s.seasonNumber) {
                                  setState(
                                      () => _selectedSeason = s.seasonNumber);
                                }
                                final eps =
                                    seasonAsync.value?.episodes ?? const [];
                                _focusEpisodePane(eps);
                              },
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 28),

              // ── Right Pane: Season Header + Episode List ─────────────────
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        SizedBox(
                          width: TvDims.thumbW,
                          child: Center(
                            child: Text(
                              seasonTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontFamily: 'SFProDisplay',
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 18),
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
                          const SizedBox(width: 10),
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
                    const SizedBox(height: 14),
                    Expanded(
                      child: seasonAsync.when(
                        loading: () =>
                            const Center(child: CircularProgressIndicator()),
                        error: (e, _) => Center(
                          child: Text('Failed to load episodes: $e',
                              style: TvText.muted),
                        ),
                        data: (sd) {
                          if (sd.episodes.isEmpty) {
                            return Center(
                              child: Text('No episodes listed',
                                  style: TvText.muted),
                            );
                          }
                          if (!_initialEpisodeFocused) {
                            _initialEpisodeFocused = true;
                            WidgetsBinding.instance.addPostFrameCallback((_) {
                              if (mounted) _focusEpisodePane(sd.episodes);
                            });
                          }
                          return CallbackShortcuts(
                            bindings: {
                              const SingleActivator(
                                      LogicalKeyboardKey.arrowLeft):
                                  _focusSeasonPane,
                            },
                            child: ListView.separated(
                              padding: const EdgeInsets.only(bottom: 32),
                              itemCount: sd.episodes.length,
                              separatorBuilder: (_, __) =>
                                  const SizedBox(height: 16),
                              itemBuilder: (context, i) {
                                final ep = sd.episodes[i];
                                final pct =
                                    progressMap[ep.episodeNumber] ?? 0.0;
                                return _EpisodeRow(
                                  seasonNumber: _selectedSeason,
                                  episode: ep,
                                  fallbackBackdrop: d.backdropPath,
                                  progress: pct,
                                  focusNode: _episodeNode(ep.episodeNumber),
                                  onSelect: () => widget.onPlayEpisode(
                                      _selectedSeason, ep.episodeNumber),
                                );
                              },
                            ),
                          );
                        },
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

class _SeasonRow extends StatelessWidget {
  const _SeasonRow({
    required this.focusNode,
    required this.label,
    required this.episodeCount,
    required this.selected,
    required this.autofocus,
    required this.onFocused,
    required this.onSelect,
  });

  final FocusNode focusNode;
  final String label;
  final int episodeCount;
  final bool selected;
  final bool autofocus;
  final VoidCallback onFocused;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: focusNode,
      focusId: 'selector:season:$label',
      autofocus: autofocus,
      showRing: false,
      scale: 1.0,
      onFocusChange: (f) {
        if (f) onFocused();
      },
      onSelect: onSelect,
      child: ListenableBuilder(
        listenable: focusNode,
        builder: (context, _) {
          final focused = focusNode.hasFocus;
          return AnimatedContainer(
            duration: TvDims.focusAnim,
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: focused ? const Color(0xFF1E1E1E) : Colors.transparent,
              borderRadius: BorderRadius.circular(3),
              border: Border.all(
                color: focused
                    ? Colors.white
                    : (selected ? Colors.white54 : Colors.transparent),
                width: focused ? 1.8 : 1.2,
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: (focused || selected)
                          ? FontWeight.w700
                          : FontWeight.w500,
                      color: (focused || selected)
                          ? Colors.white
                          : const Color(0xFFAAAAAA),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '$episodeCount episode${episodeCount == 1 ? '' : 's'}',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: (focused || selected)
                        ? const Color(0xFFD9D9D9)
                        : const Color(0xFF888888),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _EpisodeRow extends StatelessWidget {
  const _EpisodeRow({
    required this.seasonNumber,
    required this.episode,
    required this.fallbackBackdrop,
    required this.progress,
    required this.focusNode,
    required this.onSelect,
  });

  final int seasonNumber;
  final Episode episode;
  final String? fallbackBackdrop;
  final double progress;
  final FocusNode focusNode;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final imgPath = (episode.stillPath != null && episode.stillPath!.isNotEmpty)
        ? episode.stillPath
        : fallbackBackdrop;
    final imgUrl = imgPath != null && imgPath.isNotEmpty
        ? 'https://image.tmdb.org/t/p/w500$imgPath'
        : null;
    final epTitle = episode.name?.isNotEmpty == true
        ? episode.name!
        : 'Episode ${episode.episodeNumber}';

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: TvDims.thumbW,
          height: TvDims.thumbH,
          child: Builder(
            builder: (cardContext) => TvFocusable(
              focusNode: focusNode,
              focusId: 'selector:ep:${episode.episodeNumber}',
              focusColor: TvDims.focusBorderColor,
              scale: 1.0,
              borderRadius: BorderRadius.circular(3),
              onSelect: onSelect,
              onFocusChange: (f) {
                if (!f) return;
                Scrollable.ensureVisible(
                  cardContext,
                  duration: TvDims.revealAnim,
                  curve: Curves.easeOut,
                  alignment: 0.25,
                );
              },
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (imgUrl == null)
                      Container(color: kBackgroundCard)
                    else
                      CachedNetworkImage(
                        imageUrl: imgUrl,
                        memCacheWidth: tvImagePx(context, TvDims.thumbW),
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
                          colors: [Colors.transparent, Color(0xCC000000)],
                          stops: [0.55, 1.0],
                        ),
                      ),
                    ),
                    Positioned(
                      left: 10,
                      bottom: 8,
                      child: Text(
                        'S$seasonNumber: E${episode.episodeNumber}',
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                          shadows: [
                            Shadow(color: Colors.black87, blurRadius: 6),
                          ],
                        ),
                      ),
                    ),
                    if (progress > 0.01)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                          height: 3,
                          color: Colors.white24,
                          alignment: Alignment.centerLeft,
                          child: FractionallySizedBox(
                            widthFactor: progress.clamp(0.0, 1.0),
                            child: Container(color: kPrimaryAccent),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 18),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  epTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TvText.episodeTitle,
                ),
                if ((episode.overview ?? '').isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    episode.overview!,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      color: Color(0xFFD0D0D0),
                      height: 1.32,
                    ),
                  ),
                ],
                if (episode.runtime != null && episode.runtime! > 0) ...[
                  const SizedBox(height: 6),
                  Text(
                    '(${episode.runtime}m)',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Color(0xFF9E9E9E),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
