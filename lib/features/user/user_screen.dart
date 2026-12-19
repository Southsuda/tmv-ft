/// "My Profile" — Netflix's profile surface: one large avatar tile with the
/// name under it, a horizontal switcher of the other profiles, the watchlist
/// strip, and flat hairline rows for settings and the account.
///
/// Netflix keeps this page on `#000`, secondary text at `#B3B3B3`, 4–6 dp
/// corners and no card backgrounds; the red is reserved for "See All" and the
/// sign-in affordance, so the account rows read as one continuous list.
library;

import 'dart:io';
import 'package:cached_network_image/cached_network_image.dart';
import '../player/direct_player_screen.dart';
import '../../shared/downloaded_phone_icon.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/config.dart';
import '../../core/providers.dart';
import '../../core/settings_service.dart';
import '../../data/db/app_db.dart';
import '../../data/sync/sync_payloads.dart';
import 'tv_user_screen.dart';

const _kHairline = Color(0xFF2A2A2A);

class UserScreen extends ConsumerWidget {
  const UserScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A television gets its own two-column surface: the phone layout puts the
    // settings row below the fold at 960x540 dp, and its "App Settings" row
    // would open the phone settings screen.
    if (ref.watch(isTvProvider)) return const TvUserScreen();

    final auth = ref.watch(authStateProvider).value;
    final currentProfileId = ref.watch(profileIdProvider);
    final profiles = ref.watch(profilesProvider).value ?? const [];
    final watchlist = ref.watch(watchlistProvider).value ?? const [];
    final downloads = ref.watch(downloadsProvider).value ?? const [];

    final activeProfile = profiles.firstWhere(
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

    Future<void> select(String id) async {
      await ref.read(settingsServiceProvider).setCurrentProfileId(id);
      ref.read(profileIdProvider.notifier).set(id);
    }

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: SafeArea(
        bottom: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 110),
          children: [
            _Header(
              profile: activeProfile,
              email: auth?.email,
              signedIn: auth?.isSignedIn ?? false,
            ),
            const _Hairline(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
              child: Row(
                children: [
                  const Text(
                    'Profiles',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: kTextMuted,
                        letterSpacing: 0.2),
                  ),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => context.push('/profiles'),
                    child: const Text(
                      'Manage',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Color(0xFFB3B3B3)),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 104,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                children: [
                  for (final p in profiles)
                    _MiniProfile(
                      profile: p,
                      active: p.id == activeProfile.id,
                      onTap: () => select(p.id),
                    ),
                  _AddMiniProfile(onTap: () => context.push('/profiles')),
                ],
              ),
            ),
            const SizedBox(height: 18),
            const _Hairline(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
              child: Row(
                children: [
                  const Text(
                    'My Watchlist',
                    style: TextStyle(
                        fontFamily: 'SFProDisplay',
                        fontSize: 17,
                        fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 8),
                  if (watchlist.isNotEmpty)
                    Text('${watchlist.length}',
                        style: const TextStyle(
                            fontSize: 12, color: kTextVeryMuted)),
                  const Spacer(),
                  GestureDetector(
                    onTap: () => context.push('/watchlist'),
                    child: const Text(
                      'See All',
                      style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: kPrimaryAccent),
                    ),
                  ),
                ],
              ),
            ),
            if (watchlist.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 4, 20, 22),
                child: Text(
                  'Nothing saved yet. Add a title from Home or Search.',
                  style: TextStyle(fontSize: 13, color: kTextVeryMuted),
                ),
              )
            else
              SizedBox(
                height: 126,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: watchlist.length,
                  itemBuilder: (context, i) {
                    final item = watchlist[i];
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: GestureDetector(
                        onTap: () => context
                            .push('/details/${item.tmdbId}/${item.mediaType}'),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: CachedNetworkImage(
                            imageUrl: AppConfig.poster(item.posterPath),
                            width: 84,
                            height: 126,
                            fit: BoxFit.cover,
                            placeholder: (_, _) =>
                                Container(color: kBackgroundCard),
                            errorWidget: (_, _, _) => Container(
                              width: 84,
                              height: 126,
                              color: kBackgroundCard,
                              child: const Icon(Icons.movie,
                                  color: kTextVeryMuted),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            const SizedBox(height: 22),
            const _Hairline(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
              child: Row(
                children: [
                  const Text(
                    'Downloaded',
                    style: TextStyle(
                        fontFamily: 'SFProDisplay',
                        fontSize: 17,
                        fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(width: 8),
                  if (downloads.isNotEmpty)
                    Text('${downloads.length}',
                        style: const TextStyle(
                            fontSize: 12, color: kTextVeryMuted)),
                  const Spacer(),
                  if (downloads.isNotEmpty)
                    GestureDetector(
                      onTap: () => context.push('/downloads'),
                      child: const Text(
                        'See All',
                        style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: kPrimaryAccent),
                      ),
                    ),
                ],
              ),
            ),
            if (downloads.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 4, 20, 22),
                child: Text(
                  'No downloaded content yet. Content you download will appear here.',
                  style: TextStyle(fontSize: 13, color: kTextVeryMuted),
                ),
              )
            else
              SizedBox(
                height: 126,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: downloads.length,
                  itemBuilder: (context, i) {
                    final item = downloads[i];
                    return Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: GestureDetector(
                        onTap: () {
                          if (item.isCompleted &&
                              item.localFilePath != null &&
                              File(item.localFilePath!).existsSync()) {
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
                          } else {
                            context.push('/details/${item.tmdbId}/${item.mediaType}');
                          }
                        },
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: Stack(
                            children: [
                              CachedNetworkImage(
                                imageUrl: AppConfig.poster(item.posterPath),
                                width: 84,
                                height: 126,
                                fit: BoxFit.cover,
                                placeholder: (_, _) =>
                                    Container(color: kBackgroundCard),
                                errorWidget: (_, _, _) => Container(
                                  width: 84,
                                  height: 126,
                                  color: kBackgroundCard,
                                  child: const Icon(Icons.download_done,
                                      color: kTextVeryMuted),
                                ),
                              ),
                              if (item.isDownloading)
                                Positioned(
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  child: LinearProgressIndicator(
                                    value: item.progress,
                                    minHeight: 4,
                                    backgroundColor: Colors.black54,
                                    valueColor: const AlwaysStoppedAnimation<Color>(kPrimaryAccent),
                                  ),
                                )
                              else if (item.isCompleted)
                                Positioned(
                                  right: 4,
                                  bottom: 4,
                                  child: Container(
                                    padding: const EdgeInsets.all(3),
                                    decoration: BoxDecoration(
                                      color: Colors.black.withOpacity(0.75),
                                      shape: BoxShape.circle,
                                    ),
                                    child: const DownloadedPhoneIcon(
                                      size: 14,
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
            const SizedBox(height: 22),
            const _Hairline(),
            _FlatRow(
              icon: Icons.settings_outlined,
              label: 'App Settings',
              detail: 'Playback, servers, subtitles',
              onTap: () => context.push('/settings'),
            ),
            if (auth?.isSignedIn ?? false)
              _FlatRow(
                icon: Icons.logout,
                label: 'Sign Out',
                detail: auth?.email ?? '',
                onTap: () => ref.read(authServiceProvider)?.signOut(),
              )
            else
              _FlatRow(
                icon: Icons.login,
                label: 'Sign In',
                detail: 'Sync watchlist and progress',
                accent: true,
                onTap: () => context.push('/auth'),
              ),
            const _Hairline(),
          ],
        ),
      ),
    );
  }
}

/// Large avatar + name, the way Netflix opens a profile page.
class _Header extends StatelessWidget {
  const _Header({
    required this.profile,
    required this.email,
    required this.signedIn,
  });

  final Profile profile;
  final String? email;
  final bool signedIn;

  @override
  Widget build(BuildContext context) {
    final initial =
        profile.name.isEmpty ? '?' : profile.name[0].toUpperCase();
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
      child: Row(
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: Color(profile.avatarColor),
              borderRadius: BorderRadius.circular(kRadiusCard),
            ),
            alignment: Alignment.center,
            child: Text(
              initial,
              style: const TextStyle(
                fontFamily: 'SFProDisplay',
                fontSize: 34,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  profile.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontFamily: 'SFProDisplay',
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  signedIn ? (email ?? 'Signed in') : 'Local profile',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: kTextVeryMuted),
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: () => context.push('/profiles'),
            child: const Padding(
              padding: EdgeInsets.all(6),
              child: Icon(Icons.chevron_right, color: Color(0xFFB3B3B3)),
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniProfile extends StatelessWidget {
  const _MiniProfile({
    required this.profile,
    required this.active,
    required this.onTap,
  });

  final Profile profile;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final initial =
        profile.name.isEmpty ? '?' : profile.name[0].toUpperCase();
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 64,
        margin: const EdgeInsets.only(right: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: Color(profile.avatarColor),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: active ? Colors.white : Colors.transparent,
                  width: 2,
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                initial,
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w700,
                  color: Colors.white,
                ),
              ),
            ),
            const SizedBox(height: 7),
            Text(
              profile.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: active ? Colors.white : kTextMuted,
                fontWeight: active ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AddMiniProfile extends StatelessWidget {
  const _AddMiniProfile({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: 64,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: Colors.white24, width: 1.2),
              ),
              alignment: Alignment.center,
              child: const Icon(Icons.add, size: 26, color: kTextMuted),
            ),
            const SizedBox(height: 7),
            const Text('Add',
                style: TextStyle(fontSize: 11, color: kTextMuted)),
          ],
        ),
      ),
    );
  }
}

class _FlatRow extends StatelessWidget {
  const _FlatRow({
    required this.icon,
    required this.label,
    required this.detail,
    required this.onTap,
    this.accent = false,
  });

  final IconData icon;
  final String label;
  final String detail;
  final VoidCallback onTap;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 16, 16),
        child: Row(
          children: [
            Icon(icon, size: 20, color: accent ? kPrimaryAccent : kTextMuted),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                      color: accent ? kPrimaryAccent : Colors.white,
                    ),
                  ),
                  if (detail.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style:
                          const TextStyle(fontSize: 12, color: kTextVeryMuted),
                    ),
                  ],
                ],
              ),
            ),
            const Icon(Icons.chevron_right,
                size: 20, color: kTextVeryMuted),
          ],
        ),
      ),
    );
  }
}

class _Hairline extends StatelessWidget {
  const _Hairline();

  @override
  Widget build(BuildContext context) =>
      const Divider(height: 1, thickness: 0.6, color: _kHairline);
}
