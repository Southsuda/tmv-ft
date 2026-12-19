/// Home — port of `ui/screens/home/HomeScreen.kt` + `HomeViewModel`.
/// Header (logo + search), hero carousel (trending top 5), Continue Watching
/// with a play shortcut, and the four TMDB rows with "View All" → Discover.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/providers.dart';
import '../../data/models/tmdb_models.dart';
import '../../shared/widgets.dart';
import 'tv_home_screen.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // TV: same providers, different shell/layout (see tv_home_screen.dart).
    // The phone never mounts it, so nothing below changes for the phone build.
    if (ref.watch(isTvProvider)) return const TvHomeScreen();

    final home = ref.watch(homeContentProvider);
    final continueWatching = ref.watch(continueWatchingProvider);
    final watchlist = ref.watch(watchlistProvider).value ?? const [];
    final listIds = watchlist.map((w) => w.tmdbId).toSet();

    return Scaffold(
      body: Stack(
        children: [
          RefreshIndicator(
            color: kPrimaryAccent,
            onRefresh: () async => ref.invalidate(homeContentProvider),
            child: home.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (e, _) => ListView(
                children: [
                  const SizedBox(height: 160),
                  const Icon(Icons.cloud_off, size: 40, color: Colors.white24),
                  const SizedBox(height: 12),
                  Center(
                      child: Text('Failed to load: $e',
                          textAlign: TextAlign.center)),
                  const SizedBox(height: 12),
                  Center(
                    child: FilledButton(
                      onPressed: () => ref.invalidate(homeContentProvider),
                      child: const Text('Retry'),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Builder(builder: (ctx) {
                    final downloads = ref.watch(downloadsProvider).value ?? const [];
                    final completed = downloads
                        .where((d) =>
                            d.isCompleted &&
                            d.localFilePath != null &&
                            File(d.localFilePath!).existsSync())
                        .toList();
                    return Center(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: const BorderSide(color: Colors.white24),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 20, vertical: 12),
                        ),
                        icon: const Icon(Icons.download_done_rounded,
                            color: kPrimaryAccent),
                        label: Text(
                          completed.isNotEmpty
                              ? 'Watch Downloads (${completed.length})'
                              : 'Go to Downloads',
                        ),
                        onPressed: () => context.push('/downloads'),
                      ),
                    );
                  }),
                ],
              ),
              data: (content) => CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: SizedBox(
                      height: MediaQuery.paddingOf(context).top + 54,
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: Billboard(
                      items: content.heroItems,
                      listIds: listIds,
                      onOpenDetails: (item) =>
                          _openDetails(context, item.id, item.resolvedMediaType),
                      onPlay: (item) =>
                          _openPlayer(context, item.id, item.resolvedMediaType),
                      onToggleList: (item) =>
                          _toggleList(ref, item, listIds.contains(item.id)),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: ContinueWatchingRow(
                      title: _cwTitle(ref),
                      items: continueWatching.value ?? const [],
                      onItemClick: (id, type) => _openDetails(context, id, type),
                      onPlay: (id, type, season, episode) => _openPlayer(
                        context,
                        id,
                        type,
                        season: season ?? 1,
                        episode: episode ?? 1,
                      ),
                      onRemove: (id) => ref
                          .read(movieRepoProvider)
                          .removeFromContinueWatching(
                            id,
                            ref.read(profileIdProvider),
                            ref.read(ownerIdProvider),
                          ),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: Top10Row(
                      title: 'Top 10 Today',
                      items: content.trending,
                      onItemClick: (id, type) => _openDetails(context, id, type),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: LandscapeRow(
                      title: 'Popular TV Shows',
                      items: content.popularTv,
                      onItemClick: (id, type) => _openDetails(context, id, type),
                      onViewAll: () =>
                          _openDiscover(context, type: 'tv', sort: 'popularity.desc'),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: MovieRow(
                      title: 'Top Rated Movies',
                      items: content.topRatedMovies,
                      showCaptions: false,
                      onItemClick: (id, type) => _openDetails(context, id, type),
                      onViewAll: () => _openDiscover(context,
                          type: 'movie', sort: 'vote_average.desc'),
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: MovieRow(
                      title: 'Action & Adventure',
                      items: content.scifiTv,
                      showCaptions: false,
                      onItemClick: (id, type) => _openDetails(context, id, type),
                      onViewAll: () => _openDiscover(context,
                          type: 'tv', sort: 'popularity.desc', genre: '10759'),
                    ),
                  ),
                  const SliverToBoxAdapter(child: SizedBox(height: 96)),
                ],
              ),
            ),
          ),
          const Positioned(top: 0, left: 0, right: 0, child: _HomeHeader()),
        ],
      ),
    );
  }

  /// Row heading in the form "Continue Watching for {name}" — the name comes
  /// from the profile list so the row reads per-user, as in the reference.
  /// Falls back to the bare title before profiles have loaded.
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

  /// Adds/removes [item] from My List (the billboard's second button).
  Future<void> _toggleList(
      WidgetRef ref, TmdbItem item, bool alreadyListed) async {
    final repo = ref.read(movieRepoProvider);
    final profileId = ref.read(profileIdProvider);
    final ownerId = ref.read(ownerIdProvider);
    if (alreadyListed) {
      await repo.removeFromWatchlist(item.id, profileId, ownerId);
      return;
    }
    final date = item.releaseDate ?? item.firstAirDate ?? '';
    await repo.addToWatchlist(
      tmdbId: item.id,
      profileId: profileId,
      ownerId: ownerId,
      mediaType: item.resolvedMediaType,
      title: item.displayTitle,
      posterPath: item.posterPath,
      voteAverage: item.voteAverage,
      releaseYear: date.length >= 4 ? date.substring(0, 4) : '',
    );
  }

  void _openDetails(BuildContext context, int id, String type) =>
      context.push('/details/$id/$type');

  void _openPlayer(BuildContext context, int id, String type,
          {int season = 1, int episode = 1}) =>
      context.push('/player/$id/$type?season=$season&episode=$episode');

  void _openDiscover(BuildContext context,
      {required String type, String? sort, String? genre}) {
    final q = <String>['type=$type'];
    if (sort != null) q.add('sort=$sort');
    if (genre != null) q.add('genre=$genre');
    context.push('/discover?${q.join('&')}');
  }
}

/// Floating header — brand mark + "TMovies" on the left, Downloads shortcut right.
class _HomeHeader extends StatelessWidget {
  const _HomeHeader();

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xD9000000),
            Color(0x73000000),
            Colors.transparent,
          ],
          stops: [0.0, 0.65, 1.0],
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: kPrimaryAccent,
                  borderRadius: BorderRadius.circular(7),
                ),
                alignment: Alignment.center,
                child: const Text('T',
                    style: TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w900,
                        color: Colors.white)),
              ),
              const SizedBox(width: 10),
              const Text('TMovies',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.3,
                      color: Colors.white)),
              const Spacer(),
              IconButton(
                onPressed: () => context.push('/downloads'),
                tooltip: 'Downloads',
                icon: const Icon(
                  Icons.file_download_outlined,
                  color: Colors.white,
                  size: 25,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
