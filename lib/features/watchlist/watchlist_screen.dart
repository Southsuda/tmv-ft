/// Watchlist — port of `ui/screens/watchlist/WatchlistScreen.kt`.
/// Drift-backed (so it survives a restart), poster grid with rating/year and an
/// explicit remove button.
library;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import '../../core/media/app_image_cache.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/config.dart';
import 'tv_watchlist_screen.dart';
import '../../core/providers.dart';

class WatchlistScreen extends ConsumerWidget {
  const WatchlistScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(isTvProvider)) return const TvWatchlistScreen();
    final watchlist = ref.watch(watchlistProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('My Watchlist')),
      body: watchlist.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Failed to load: $e')),
        data: (items) {
          if (items.isEmpty) return const _EmptyState();
          return GridView.builder(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 110),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 200,
              childAspectRatio: 2 / 3,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
            ),
            itemCount: items.length,
            itemBuilder: (_, i) {
              final it = items[i];
              return Stack(
                children: [
                  GestureDetector(
                    onTap: () => context.push('/details/${it.tmdbId}/${it.mediaType}'),
                    child: Container(
                      clipBehavior: Clip.antiAlias,
                      decoration:
                          BoxDecoration(borderRadius: BorderRadius.circular(12)),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (it.posterPath != null)
                            CachedNetworkImage(
                              imageUrl: AppConfig.poster(it.posterPath),
                              fit: BoxFit.cover,
                              placeholder: (_, __) =>
                                  Container(color: kBackgroundCard),
                            )
                          else
                            Container(color: kBackgroundCard),
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                begin: Alignment.center,
                                end: Alignment.bottomCenter,
                                colors: [Colors.transparent, Color(0xD9000000)],
                              ),
                            ),
                          ),
                          Positioned(
                            left: 10,
                            right: 10,
                            bottom: 10,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(it.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.bold)),
                                Row(
                                  children: [
                                    Text(it.voteAverage.toStringAsFixed(1),
                                        style: const TextStyle(
                                            fontSize: 11,
                                            fontWeight: FontWeight.bold,
                                            color: kGreenMatch)),
                                    const SizedBox(width: 8),
                                    Text(it.releaseYear,
                                        style: const TextStyle(
                                            fontSize: 11, color: kTextMuted)),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: GestureDetector(
                      onTap: () => ref
                          .read(movieRepoProvider)
                          .removeFromWatchlist(
                            it.tmdbId,
                            ref.read(profileIdProvider),
                            ref.read(ownerIdProvider),
                          ),
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: const Icon(Icons.bookmark_remove,
                            size: 18, color: kPrimaryAccent),
                      ),
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) => const Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('📚', style: TextStyle(fontSize: 48)),
            SizedBox(height: 12),
            Text('Your watchlist is empty',
                style: TextStyle(fontSize: 16, color: kTextMuted)),
            SizedBox(height: 6),
            Text('Start adding movies and shows you want to watch!',
                style: TextStyle(fontSize: 13, color: kTextVeryMuted)),
          ],
        ),
      );
}
