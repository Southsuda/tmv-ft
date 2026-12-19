import 'dart:math' as math;
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../../../data/models/tmdb_models.dart';

/// Landscape episode selector overlay matching `media_1794066168060_5dce8ea3.webp`
/// in pure crisp white (`#FFFFFF`).
///
/// Features:
/// - Top bar with Back arrow (`←`) on the left and `Season X ▾` selector on the right
/// - Horizontal scrolling list of episode cards, each with:
///   - 16:9 episode still thumbnail + centered circular play icon
///   - Episode number and title (`1. Pilot`)
///   - Runtime (`44m`)
///   - Multi-line synopsis (`overview`)
/// - Pauses the video on entry and resumes playback if dismissed without
///   switching episodes.
class PlayerEpisodesSheet extends StatefulWidget {
  const PlayerEpisodesSheet({
    super.key,
    required this.seasons,
    required this.initialSeason,
    required this.currentEpisode,
    required this.loadSeasonDetails,
  });

  final List<Season> seasons;
  final int initialSeason;
  final int currentEpisode;
  final Future<SeasonDetails?> Function(int seasonNumber) loadSeasonDetails;

  /// Shows the full-screen landscape episode selector.
  /// Calls [onPause] immediately upon opening. If the user backs out without
  /// selecting a different episode, calls [onResume] to continue playback.
  static Future<({int season, int episode})?> show(
    BuildContext context, {
    required List<Season> seasons,
    required int currentSeason,
    required int currentEpisode,
    required Future<SeasonDetails?> Function(int seasonNumber) loadSeasonDetails,
    required VoidCallback onPause,
    required VoidCallback onResume,
  }) async {
    onPause();
    ({int season, int episode})? picked;
    try {
      picked = await showGeneralDialog<({int season, int episode})>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Episodes',
        barrierColor: const Color(0xF2000000),
        transitionDuration: const Duration(milliseconds: 180),
        pageBuilder: (ctx, anim, secAnim) => FadeTransition(
          opacity: anim,
          child: PlayerEpisodesSheet(
            seasons: seasons,
            initialSeason: currentSeason,
            currentEpisode: currentEpisode,
            loadSeasonDetails: loadSeasonDetails,
          ),
        ),
      );
      return picked;
    } finally {
      if (picked == null ||
          (picked.season == currentSeason &&
              picked.episode == currentEpisode)) {
        onResume();
      }
    }
  }

  @override
  State<PlayerEpisodesSheet> createState() => _PlayerEpisodesSheetState();
}

class _PlayerEpisodesSheetState extends State<PlayerEpisodesSheet> {
  late int _selectedSeason;
  SeasonDetails? _details;
  bool _loading = true;
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _selectedSeason = widget.initialSeason;
    _fetchSeason(_selectedSeason, initialLoad: true);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _fetchSeason(int seasonNumber, {bool initialLoad = false}) async {
    setState(() {
      _selectedSeason = seasonNumber;
      _loading = true;
    });
    final sd = await widget.loadSeasonDetails(seasonNumber);
    if (!mounted) return;
    setState(() {
      _details = sd;
      _loading = false;
    });
    if (initialLoad &&
        sd != null &&
        seasonNumber == widget.initialSeason &&
        widget.currentEpisode > 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scrollController.hasClients) return;
        final idx = sd.episodes.indexWhere(
          (e) => e.episodeNumber == widget.currentEpisode,
        );
        if (idx > 0) {
          final targetOffset = (idx * 252.0).clamp(
            0.0,
            _scrollController.position.maxScrollExtent,
          );
          _scrollController.jumpTo(targetOffset);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final cutout = math.max(mq.padding.left, mq.padding.right);
    final topInset = mq.padding.top;
    final bottomInset = mq.padding.bottom;

    final validSeasons = widget.seasons
        .where((s) => s.seasonNumber > 0)
        .toList();
    final seasonsList = validSeasons.isNotEmpty ? validSeasons : widget.seasons;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Padding(
        padding: EdgeInsets.fromLTRB(
          24 + cutout,
          14 + topInset,
          24 + cutout,
          16 + bottomInset,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Top Header: Back button on left, Season dropdown button on right
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(
                    Icons.arrow_back,
                    color: Colors.white,
                    size: 26,
                  ),
                  tooltip: 'Back',
                ),
                if (seasonsList.isNotEmpty)
                  PopupMenuButton<int>(
                    color: const Color(0xFF262629),
                    initialValue: _selectedSeason,
                    onSelected: (s) => _fetchSeason(s),
                    itemBuilder: (_) => [
                      for (final s in seasonsList)
                        PopupMenuItem<int>(
                          value: s.seasonNumber,
                          child: Row(
                            children: [
                              SizedBox(
                                width: 24,
                                child: s.seasonNumber == _selectedSeason
                                    ? const Icon(
                                        Icons.check,
                                        color: Colors.white,
                                        size: 18,
                                      )
                                    : null,
                              ),
                              Text(
                                'Season ${s.seasonNumber}',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: s.seasonNumber == _selectedSeason
                                      ? FontWeight.w700
                                      : FontWeight.w400,
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF3A3A3C),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Season $_selectedSeason',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 8),
                          const Icon(
                            Icons.arrow_drop_down,
                            color: Colors.white,
                            size: 22,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),

            // Horizontal Episode Cards List
            Expanded(
              child: _loading
                  ? const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    )
                  : (_details == null || _details!.episodes.isEmpty)
                      ? const Center(
                          child: Text(
                            'No episodes found for this season.',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 15,
                            ),
                          ),
                        )
                      : ListView.separated(
                          controller: _scrollController,
                          scrollDirection: Axis.horizontal,
                          itemCount: _details!.episodes.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(width: 18),
                          itemBuilder: (context, index) {
                            final ep = _details!.episodes[index];
                            final isCurrent =
                                _selectedSeason == widget.initialSeason &&
                                    ep.episodeNumber == widget.currentEpisode;
                            return _EpisodeCard(
                              episode: ep,
                              isCurrent: isCurrent,
                              onTap: () {
                                Navigator.of(context).pop((
                                  season: _selectedSeason,
                                  episode: ep.episodeNumber,
                                ));
                              },
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EpisodeCard extends StatelessWidget {
  const _EpisodeCard({
    required this.episode,
    required this.isCurrent,
    required this.onTap,
  });

  final Episode episode;
  final bool isCurrent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final epTitle = (episode.name ?? '').trim().isNotEmpty
        ? '${episode.episodeNumber}. ${episode.name!.trim()}'
        : 'Episode ${episode.episodeNumber}';
    final runtimeLabel =
        episode.runtime != null && episode.runtime! > 0
            ? '${episode.runtime}m'
            : '';

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 234,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 16:9 Thumbnail with Play button overlay
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: isCurrent
                      ? Border.all(color: Colors.white, width: 2)
                      : null,
                  color: const Color(0xFF1C1C1E),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (episode.stillPath != null &&
                        episode.stillPath!.isNotEmpty)
                      CachedNetworkImage(
                        imageUrl: episode.stillUrl,
                        fit: BoxFit.cover,
                        errorWidget: (_, _, _) => const Center(
                          child: Icon(
                            Icons.movie_outlined,
                            color: Colors.white38,
                            size: 36,
                          ),
                        ),
                      )
                    else
                      const Center(
                        child: Icon(
                          Icons.movie_outlined,
                          color: Colors.white38,
                          size: 36,
                        ),
                      ),
                    Container(color: Colors.black26),
                    if (!isCurrent)
                      Center(
                        child: Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: Colors.black45,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Colors.white,
                              width: 2,
                            ),
                          ),
                          child: const Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white,
                            size: 28,
                          ),
                        ),
                      )
                    else
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: Container(
                          height: 3,
                          color: const Color(0xFFE50914),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 10),

            // Episode Number & Title
            Text(
              epTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
              ),
            ),

            // Runtime (e.g. 44m)
            if (runtimeLabel.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                runtimeLabel,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
            const SizedBox(height: 6),

            // Synopsis / Overview
            Expanded(
              child: Text(
                (episode.overview ?? '').trim(),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  height: 1.35,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
