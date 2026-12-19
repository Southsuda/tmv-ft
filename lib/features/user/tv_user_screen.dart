/// The User tab at 10 feet: who you are on the left, who else / what you saved
/// on the right.
///
/// The phone screen is a vertical scroll (header, profile strip, watchlist,
/// settings link) which at 960x540 dp would put "App Settings" below the fold
/// behind three rails. TV gets the same information as two columns, with the
/// actions as focusable rows instead of tappable text, and it routes to the
/// **TV** surfaces (`/tv/settings`, not the phone settings screen).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/providers.dart';
import '../../core/settings_service.dart';
import '../../data/db/app_db.dart';
import '../../data/models/tmdb_models.dart';
import '../../data/sync/sync_payloads.dart';
import '../../shared/logger.dart';
import '../../shared/tv_widgets.dart';

class TvUserScreen extends ConsumerWidget {
  const TvUserScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authStateProvider).value;
    final currentProfileId = ref.watch(profileIdProvider);
    final profiles = ref.watch(profilesProvider).value ?? const <Profile>[];
    final watchlist = ref.watch(watchlistProvider).value ?? const <WatchlistItem>[];

    final active = profiles.firstWhere(
      (p) => p.id == currentProfileId,
      orElse: () => profiles.isNotEmpty
          ? profiles.first
          : Profile(
              id: currentProfileId,
              ownerId: 'guest',
              name: 'Default',
              avatarColor: kWebProfileColors['color-1']!,
            ),
    );

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Who ──────────────────────────────────────────────────────────
          SizedBox(
            width: 300,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _Avatar(profile: active, size: 64),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(active.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TvText.section.copyWith(fontSize: 26)),
                          const SizedBox(height: 2),
                          Text(
                            auth?.isSignedIn == true
                                ? (auth?.email ?? 'Signed in')
                                : 'Guest — nothing synced',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TvText.caption,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                TvListRow(
                  title: 'Switch profile',
                  subtitle: '${profiles.length} on this TV',
                  focusId: 'user:switch',
                  autofocus: true,
                  trailing: const Icon(Icons.chevron_right, color: kTextMuted),
                  onSelect: () => context.push('/profiles'),
                ),
                TvListRow(
                  title: 'App settings',
                  subtitle: 'Playback, sources, subtitles',
                  focusId: 'user:settings',
                  trailing: const Icon(Icons.chevron_right, color: kTextMuted),
                  onSelect: () => context.push('/tv/settings'),
                ),
                TvListRow(
                  title: auth?.isSignedIn == true ? 'Sign out' : 'Sign in with a code',
                  subtitle: auth?.isSignedIn == true
                      ? 'This TV keeps your progress until you do'
                      : 'Approve it from your phone',
                  focusId: 'user:auth',
                  trailing: const Icon(Icons.chevron_right, color: kTextMuted),
                  onSelect: () async {
                    if (auth?.isSignedIn == true) {
                      await ref.read(authServiceProvider)?.signOut();
                      log('tv user: signed out');
                    } else {
                      context.push('/tv/settings');
                    }
                  },
                ),
              ],
            ),
          ),
          const SizedBox(width: 28),
          // ── Others and what is saved ─────────────────────────────────────
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Profiles', style: TvText.section),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 14,
                    runSpacing: 14,
                    children: [
                      for (final p in profiles)
                        TvFocusable(
                          focusId: 'user:profile:${p.id}',
                          borderRadius: BorderRadius.circular(12),
                          onSelect: () async {
                            await ref
                                .read(settingsServiceProvider)
                                .setCurrentProfileId(p.id);
                            ref.read(profileIdProvider.notifier).set(p.id);
                            log('tv user: profile -> ${p.name}');
                          },
                          child: SizedBox(
                            width: 92,
                            child: Column(
                              children: [
                                _Avatar(profile: p, size: 76),
                                const SizedBox(height: 6),
                                Text(p.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TvText.caption.copyWith(
                                      color: p.id == active.id
                                          ? kPrimaryAccent
                                          : kTextMuted,
                                    )),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 26),
                  Row(
                    children: [
                      Text('My Watchlist', style: TvText.section),
                      const SizedBox(width: 10),
                      if (watchlist.isNotEmpty)
                        Text('${watchlist.length}', style: TvText.caption),
                      const Spacer(),
                      TvFocusable(
                        focusId: 'user:watchlist-all',
                        onSelect: () => context.push('/watchlist'),
                        child: Padding(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                          child: Text('See all',
                              style: TvText.caption
                                  .copyWith(color: kPrimaryAccent)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (watchlist.isEmpty)
                    Text('Nothing saved yet — add a title from any Details page.',
                        style: TvText.muted)
                  else
                    SizedBox(
                      height: TvDims.posterH + TvDims.captionBlock + 10,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: watchlist.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 14),
                        itemBuilder: (context, i) {
                          final row = watchlist[i];
                          final item = TmdbItem(
                            id: row.tmdbId,
                            title: row.mediaType == 'movie' ? row.title : null,
                            name: row.mediaType == 'movie' ? null : row.title,
                            posterPath: row.posterPath,
                            mediaType: row.mediaType,
                          );
                          return TvPosterCard(
                            item: item,
                            focusId: 'user:wl:${row.tmdbId}',
                            onSelect: (_) => context
                                .push('/details/${row.tmdbId}/${row.mediaType}'),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.profile, required this.size});

  final Profile profile;
  final double size;

  @override
  Widget build(BuildContext context) {
    final color = Color(profile.avatarColor);
    final initial =
        profile.name.trim().isEmpty ? '?' : profile.name.trim()[0].toUpperCase();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Text(
        initial,
        style: TextStyle(
          fontFamily: 'SFProDisplay',
          fontSize: size * 0.42,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }
}
