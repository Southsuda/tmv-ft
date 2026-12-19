/// Routing — mirrors `ui/navigation/NavGraph.kt` route names.
/// P1 adds the Search tab and the `discover?type&sort&genre` route that Home's
/// "View All" uses. Live TV is the `/livetv` route.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'dart:async';

import 'theme.dart';
import 'tv_shell.dart';
import 'widgets/bar_collapse.dart';
import '../app/widgets/glass_bottom_bar.dart';
import '../core/config.dart';
import '../core/providers.dart';
import '../data/db/app_db.dart';
import '../data/sync/sync_payloads.dart';
import '../data/torrent/torrent_memory.dart';
import '../services/app_update_service.dart';
import '../features/auth/auth_screen.dart';
import '../features/details/details_screen.dart';
import '../features/discover/discover_screen.dart';
import '../features/home/home_screen.dart';
import '../features/livetv/livetv_screens.dart';
import '../features/player/player_screen.dart';
import '../features/player/direct_player_screen.dart';
import '../features/profiles/profiles_screen.dart';
import '../features/search/search_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/settings/tv_settings_screen.dart';
import '../features/sports/sports_screen.dart';
import '../features/torrent/torrent_picker_screen.dart';
import '../features/user/user_screen.dart';
import '../features/watchlist/watchlist_screen.dart';
import '../features/downloads/downloads_screen.dart';
import '../shared/motion.dart';

final rootNavigatorKey = GlobalKey<NavigatorState>();

final appRouter = GoRouter(
  navigatorKey: rootNavigatorKey,
  // Netflix-style launch: pick a profile first. Debug START_ROUTE values skip
  // the gate so deep links behave as before.
  initialLocation: AppConfig.startRoute == '/home'
      ? '/gate'
      : AppConfig.startRoute,
  routes: [
    GoRoute(
      path: '/gate',
      parentNavigatorKey: rootNavigatorKey,
      pageBuilder: (_, state) => cinematicZoomPage(
        key: state.pageKey,
        child: const ProfilesScreen(gate: true),
      ),
    ),
    ShellRoute(
      builder: (context, state, child) =>
          _ShellSelector(location: state.uri.toString(), child: child),
      routes: [
        GoRoute(
          path: '/home',
          pageBuilder: (_, state) => tabTransitionPage(
            key: state.pageKey,
            child: const HomeScreen(),
          ),
        ),
        GoRoute(
          path: '/livetv',
          pageBuilder: (_, state) => tabTransitionPage(
            key: state.pageKey,
            child: const LiveTvScreen(),
          ),
        ),
        GoRoute(
          path: '/sports',
          pageBuilder: (_, state) => tabTransitionPage(
            key: state.pageKey,
            child: const SportsScreen(),
          ),
        ),
        GoRoute(
          path: '/user',
          pageBuilder: (_, state) => tabTransitionPage(
            key: state.pageKey,
            child: const UserScreen(),
          ),
        ),
        // TV-only Discover that keeps the rail on screen. The phone's
        // `/discover` below stays exactly as it was (full-screen with its own
        // header), because the phone build must not change behaviour.
        GoRoute(
          path: '/tv/discover',
          pageBuilder: (_, state) {
            final type =
                state.uri.queryParameters['type'] ?? _dOrNull(AppConfig.discoverType);
            final sort =
                state.uri.queryParameters['sort'] ?? _dOrNull(AppConfig.discoverSort);
            final genre =
                state.uri.queryParameters['genre'] ?? _dOrNull(AppConfig.discoverGenre);
            return tabTransitionPage(
              key: state.pageKey,
              child: DiscoverScreen(
                key: ValueKey('tv_discover_${type}_${sort}_$genre'),
                type: type,
                sort: sort,
                genre: genre,
              ),
            );
          },
        ),
        GoRoute(
          path: '/search',
          pageBuilder: (_, state) => tabTransitionPage(
            key: state.pageKey,
            child: SearchScreen(
              initialQuery:
                  state.uri.queryParameters['q'] ??
                  (AppConfig.searchQuery.isEmpty ? null : AppConfig.searchQuery),
            ),
          ),
        ),
        GoRoute(
          path: '/watchlist',
          pageBuilder: (_, state) => tabTransitionPage(
            key: state.pageKey,
            child: const WatchlistScreen(),
          ),
        ),
        // TV settings live inside the shell so the rail stays on screen. The
        // phone keeps `/settings` (full-screen, its own AppBar).
        GoRoute(
          path: '/tv/settings',
          pageBuilder: (_, state) => tabTransitionPage(
            key: state.pageKey,
            child: const TvSettingsScreen(),
          ),
        ),
      ],
    ),
    GoRoute(
      path: '/downloads',
      parentNavigatorKey: rootNavigatorKey,
      pageBuilder: (_, state) => cinematicZoomPage(
        key: state.pageKey,
        child: const DownloadsScreen(),
      ),
    ),
    GoRoute(
      path: '/discover',
      parentNavigatorKey: rootNavigatorKey,
      pageBuilder: (_, state) => cinematicZoomPage(
        key: state.pageKey,
        child: DiscoverScreen(
          type:
              state.uri.queryParameters['type'] ??
              _dOrNull(AppConfig.discoverType),
          sort:
              state.uri.queryParameters['sort'] ??
              _dOrNull(AppConfig.discoverSort),
          genre:
              state.uri.queryParameters['genre'] ??
              _dOrNull(AppConfig.discoverGenre),
        ),
      ),
    ),
    GoRoute(
      path: '/settings',
      parentNavigatorKey: rootNavigatorKey,
      pageBuilder: (_, state) => cinematicZoomPage(
        key: state.pageKey,
        child: const SettingsScreen(),
      ),
    ),
    GoRoute(
      path: '/profiles',
      parentNavigatorKey: rootNavigatorKey,
      pageBuilder: (_, state) => cinematicZoomPage(
        key: state.pageKey,
        child: const ProfilesScreen(),
      ),
    ),
    GoRoute(
      path: '/auth',
      parentNavigatorKey: rootNavigatorKey,
      pageBuilder: (_, state) => cinematicZoomPage(
        key: state.pageKey,
        child: const AuthScreen(),
      ),
    ),
    GoRoute(
      path: '/details/:id/:type',
      parentNavigatorKey: rootNavigatorKey,
      pageBuilder: (context, state) => cinematicZoomPage(
        key: state.pageKey,
        child: DetailsScreen(
          itemId: int.parse(state.pathParameters['id']!),
          itemType: state.pathParameters['type']!,
        ),
      ),
    ),
    GoRoute(
      path: '/player/:id/:type',
      parentNavigatorKey: rootNavigatorKey,
      pageBuilder: (context, state) => playerCurtainPage(
        key: state.pageKey,
        child: _PlayerDispatcher(
          itemId: int.parse(state.pathParameters['id']!),
          itemType: state.pathParameters['type']!,
          season: int.tryParse(state.uri.queryParameters['season'] ?? '') ?? 1,
          episode: int.tryParse(state.uri.queryParameters['episode'] ?? '') ?? 1,
          autoResume: state.uri.queryParameters['autoResume'] == 'true',
          startOver: state.uri.queryParameters['startOver'] == 'true',
        ),
      ),
    ),
  ],
);

/// Picks the player for the current source kind.
///
/// Needed because `Auto` is now the default source and it is a *direct* source:
/// it resolves to a raw range-served MKV, which `PlayerScreen` (the WebView
/// player) cannot load — and its URL builder deliberately throws rather than
/// emit a plausible-but-dead URL. Watching the settings here keeps the routing
/// decision in one place instead of at every call site.
class _PlayerDispatcher extends ConsumerStatefulWidget {
  const _PlayerDispatcher({
    required this.itemId,
    required this.itemType,
    required this.season,
    required this.episode,
    this.autoResume = false,
    this.startOver = false,
  });

  final int itemId;
  final String itemType;
  final int season;
  final int episode;
  final bool autoResume;
  final bool startOver;

  @override
  ConsumerState<_PlayerDispatcher> createState() => _PlayerDispatcherState();
}

class _PlayerDispatcherState extends ConsumerState<_PlayerDispatcher> {
  /// Read once: the answer decides which screen Play opens, so it must be known
  /// before the first build rather than arriving a frame later and swapping the
  /// screen out from under the user.
  TorrentMemory? _memory;

  @override
  void initState() {
    super.initState();
    unawaited(
      TorrentMemory.create().then((m) {
        if (!mounted) return;
        setState(() => _memory = m);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(playbackSettingsProvider);

    // Torrent source: Play opens the picker. If this exact title/episode was
    // played from a torrent before, the picker starts in resume mode and goes
    // straight back into that swarm — the user asked for exactly that.
    // A device whose ABI has no TorrServer binary must not land in a picker that
    // can never spawn the engine — it falls through to the normal player, and
    // the picker's own screen explains why if it is reached another way.
    if ((settings.torrentReadyForPlayer || kTorrentDemo) &&
        !ref.watch(torrentEngineBlockedProvider)) {
      if (_memory == null) {
        return const Scaffold(
          backgroundColor: kBackgroundDark,
          body: Center(
            child: SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        );
      }
      return TorrentPickerScreen(
        itemId: widget.itemId,
        itemType: widget.itemType,
        season: widget.season,
        episode: widget.episode,
        resume: _memory!.lastFor(
          itemType: widget.itemType,
          itemId: widget.itemId,
          season: widget.season,
          episode: widget.episode,
        ),
      );
    }

    if (ref.watch(isTvProvider)) {
      return DirectPlayerScreen(
        itemId: widget.itemId,
        itemType: widget.itemType,
        season: widget.season,
        episode: widget.episode,
        autoResume: widget.autoResume,
        startOver: widget.startOver,
      );
    }

    return PlayerScreen.route(
      itemId: widget.itemId,
      itemType: widget.itemType,
      season: widget.season,
      episode: widget.episode,
      settings: settings,
    );
  }
}

String? _dOrNull(String v) => v.isEmpty ? null : v;

/// Chooses the shell for the form factor. One widget rather than a router fork:
/// the routes, the redirects and every screen stay shared.
class _ShellSelector extends ConsumerStatefulWidget {
  const _ShellSelector({required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  ConsumerState<_ShellSelector> createState() => _ShellSelectorState();
}

class _ShellSelectorState extends ConsumerState<_ShellSelector> {
  static bool _updateChecked = false;

  @override
  void initState() {
    super.initState();
    if (!_updateChecked) {
      _updateChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        final info = await AppUpdateService().checkUpdate();
        if (mounted && info != null && info.hasUpdate) {
          await AppUpdateService.showUpdateDialog(context, info);
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(isTvProvider)) {
      return TvShell(location: widget.location, child: widget.child);
    }
    // Orientation is owned by `core/screen_orientation.dart`; a second writer
    // here re-locked portrait while a player route was still animating in.
    return _BottomNavScaffold(location: widget.location, child: widget.child);
  }
}

class _BottomNavScaffold extends ConsumerStatefulWidget {
  const _BottomNavScaffold({required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  ConsumerState<_BottomNavScaffold> createState() => _BottomNavScaffoldState();
}

class _BottomNavScaffoldState extends ConsumerState<_BottomNavScaffold>
    with SingleTickerProviderStateMixin {
  static const _tabs = ['/home', '/livetv', '/sports', '/user'];

  late final BarCollapseController _collapse = BarCollapseController(
    vsync: this,
  );

  @override
  void dispose() {
    _collapse.dispose();
    super.dispose();
  }

  int get _index {
    for (var i = 0; i < _tabs.length; i++) {
      if (widget.location.startsWith(_tabs[i])) return i;
    }
    return -1;
  }

  bool get _isSearch => widget.location.startsWith('/search');

  /// Port of `GlassScrollHide`: only first-level vertical scrollers count (the
  /// horizontal artwork rails must not collapse the bar), the drag has to have
  /// travel before it flips (the controller enforces 24 dp), and reaching the
  /// top of a list brings the pill back.
  bool _onScroll(ScrollNotification n) {
    if (n.depth != 0) return false;
    final m = n.metrics;
    if (m.axis != Axis.vertical) return false;
    if (n is ScrollUpdateNotification && n.dragDetails != null) {
      final d = n.scrollDelta ?? 0;
      // Finger up (scrollDelta > 0) scrolls the list away → collapse.
      if (d != 0) _collapse.nudge(-d);
    }
    if (m.extentBefore <= 0 && _collapse.isCollapsed) _collapse.expandNow();
    return false;
  }

  void _go(String path) {
    _collapse.expandNow();
    context.go(path);
  }

  @override
  Widget build(BuildContext context) {
    final profiles = ref.watch(profilesProvider).value ?? const <Profile>[];
    final currentId = ref.watch(profileIdProvider);
    Profile? active;
    for (final p in profiles) {
      if (p.id == currentId) {
        active = p;
        break;
      }
    }
    if (active == null && profiles.isNotEmpty) active = profiles.first;

    return Scaffold(
      extendBody: true,
      body: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: widget.child,
      ),
      bottomNavigationBar: GlassBottomBar(
        haptics: ref.watch(playbackSettingsProvider).navHaptics,
        selectedIndex: _index,
        isSearchSelected: _isSearch,
        collapse: _collapse.value,
        onTabSelected: (i) => _go(_tabs[i]),
        onSearchTap: () => _go('/search'),
        items: [
          const GlassNavItem(
            icon: Icons.home_outlined,
            selectedIcon: Icons.home_rounded,
            label: 'Home',
          ),
          const GlassNavItem(
            icon: Icons.live_tv_outlined,
            selectedIcon: Icons.live_tv_rounded,
            label: 'Live TV',
          ),
          const GlassNavItem(
            icon: Icons.sports_soccer_outlined,
            selectedIcon: Icons.sports_soccer_rounded,
            label: 'Sports',
          ),
          GlassNavItem(
            icon: Icons.person_outline_rounded,
            selectedIcon: Icons.person_rounded,
            label: 'User',
            avatar: _ProfileAvatar(
              color: Color(
                active?.avatarColor ?? kWebProfileColors['color-1']!,
              ),
              initial: (active?.name.isNotEmpty ?? false)
                  ? active!.name.substring(0, 1).toUpperCase()
                  : 'P',
            ),
          ),
        ],
      ),
    );
  }
}

/// The active profile as it appears in the nav bar: the same coloured tile and
/// initial as the profile picker, at 24 dp with a hairline ring.
class _ProfileAvatar extends StatelessWidget {
  const _ProfileAvatar({required this.color, required this.initial});

  final Color color;
  final String initial;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.55),
          width: 1.2,
        ),
      ),
      alignment: Alignment.center,
      child: Text(
        initial,
        style: const TextStyle(
          fontSize: 11,
          height: 1.0,
          fontWeight: FontWeight.w700,
          color: Colors.white,
        ),
      ),
    );
  }
}
