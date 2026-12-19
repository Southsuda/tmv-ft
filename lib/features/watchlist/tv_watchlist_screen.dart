/// Watchlist, at 10 feet: a focusable grid with the same rules as the phone.
///
/// OK opens details; MENU (or the ✕ that appears while a card is focused)
/// removes — the D-pad replacement for the phone's swipe/long-press. The 95 %
/// hide rule is a continue-watching concern and does not apply here.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/providers.dart';
import '../../data/db/app_db.dart';
import '../../shared/logger.dart';
import '../../shared/tv_widgets.dart';

class TvWatchlistScreen extends ConsumerWidget {
  const TvWatchlistScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(watchlistProvider);

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: rows.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
            child: Text('Failed to load your list: $e', style: TvText.muted)),
        data: (list) {
          if (list.isEmpty) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.bookmark_border,
                      size: 56, color: kTextVeryMuted),
                  const SizedBox(height: 16),
                  Text('Your list is empty', style: TvText.section),
                  const SizedBox(height: 8),
                  Text('Add titles from any Details page.',
                      style: TvText.caption),
                ],
              ),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('My List', style: TvText.section),
                  const Spacer(),
                  Text('${list.length} title${list.length == 1 ? '' : 's'}',
                      style: TvText.caption),
                ],
              ),
              const SizedBox(height: 16),
              Expanded(
                child: GridView.builder(
                  padding: const EdgeInsets.only(bottom: 24),
                  gridDelegate:
                      const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 6,
                    mainAxisSpacing: 18,
                    crossAxisSpacing: 16,
                    childAspectRatio: 0.58,
                  ),
                  itemCount: list.length,
                  itemBuilder: (context, i) {
                    final row = list[i];
                    return _WatchlistCard(
                      row: row,
                      autofocus: i == 0,
                      onOpen: () => context
                          .push('/details/${row.tmdbId}/${row.mediaType}'),
                      onRemove: () async {
                        final confirm = await showTvDialog<bool>(
                          context,
                          title: 'Remove from My List?',
                          message: row.title,
                          actions: const [
                            TvDialogAction(
                                label: 'Keep', value: false, autofocus: true),
                            TvDialogAction(
                                label: 'Remove', value: true, primary: true),
                          ],
                        );
                        if (confirm != true) return;
                        await ref.read(movieRepoProvider).removeFromWatchlist(
                              row.tmdbId,
                              ref.read(profileIdProvider),
                              ref.read(ownerIdProvider),
                            );
                        log('tv watchlist removed: ${row.tmdbId}');
                      },
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _WatchlistCard extends StatefulWidget {
  const _WatchlistCard({
    required this.row,
    required this.onOpen,
    required this.onRemove,
    this.autofocus = false,
  });

  final WatchlistItem row;
  final VoidCallback onOpen;
  final VoidCallback onRemove;
  final bool autofocus;

  @override
  State<_WatchlistCard> createState() => _WatchlistCardState();
}

class _WatchlistCardState extends State<_WatchlistCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    return TvFocusable(
      focusId: 'watchlist:${row.tmdbId}',
      autofocus: widget.autofocus,
      focusColor: TvDims.focusBorderColor,
      scale: 1.0,
      borderRadius: BorderRadius.circular(4),
      onSelect: widget.onOpen,
      onFocusChange: (f) => setState(() => _focused = f),
      child: Column(
        mainAxisSize: MainAxisSize.max,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: SizedBox(
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (row.posterPath == null || row.posterPath!.isEmpty)
                      Container(color: kBackgroundCard)
                    else
                      Image.network(
                        'https://image.tmdb.org/t/p/w342${row.posterPath}',
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            Container(color: kBackgroundCard),
                      ),
                    if (_focused)
                      Positioned(
                        right: 4,
                        top: 4,
                        child: TvFocusable(
                          focusId: 'watchlist-remove:${row.tmdbId}',
                          onSelect: widget.onRemove,
                          focusColor: TvDims.focusBorderColor,
                          scale: 1.0,
                          borderRadius: BorderRadius.circular(kRadiusPill),
                          child: Container(
                            width: 44,
                            height: 44,
                            decoration: const BoxDecoration(
                              color: Color(0xCC000000),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(Icons.close,
                                size: 20, color: Colors.white),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: TvDims.captionBlock - 6,
            child: Text(
              row.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TvText.caption.copyWith(color: kTextMain),
            ),
          ),
        ],
      ),
    );
  }
}
