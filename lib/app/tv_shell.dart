/// The TV shell: a full-bleed Stack with a floating minimalist left icon rail
/// that expands into a gradient scrim overlay on focus, matching the Netflix TV
/// sidebar reference (`sidebar.jpg`).
///
/// Zero `BackdropFilter` blurs (avoids double GPU upload/composite on Android TV).
/// Home renders full-bleed underneath the collapsed icon column so peeking
/// cards dim gracefully; secondary shell tabs receive clean left inset padding.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/providers.dart';
import '../core/tv_back.dart';
import '../core/tv_platform.dart';
import '../data/db/app_db.dart';
import '../data/sync/sync_payloads.dart';
import '../shared/logger.dart';
import '../shared/tv_widgets.dart';
import 'theme.dart';
import 'tv_theme.dart';

class _TvRailItem {
  const _TvRailItem({
    required this.id,
    required this.icon,
    required this.label,
    this.path,
    this.isUtility = false,
  });

  final String id;
  final IconData icon;
  final String label;
  final String? path;
  final bool isUtility;
}

class TvShell extends ConsumerStatefulWidget {
  const TvShell({super.key, required this.location, required this.child});

  /// Full URI string (path + query), e.g. `/home` or `/tv/discover?type=tv`.
  final String location;
  final Widget child;

  @override
  ConsumerState<TvShell> createState() => TvShellState();
}

class TvShellState extends ConsumerState<TvShell> {
  static const _profileId = '__profile__';
  static const _exitId = '__exit__';

  static const _mainItems = <_TvRailItem>[
    _TvRailItem(id: '/search', path: '/search', icon: Icons.search_rounded, label: 'Search'),
    _TvRailItem(id: '/home', path: '/home', icon: Icons.home_rounded, label: 'Home'),
    _TvRailItem(
      id: '/tv/discover?type=tv',
      path: '/tv/discover?type=tv',
      icon: Icons.tv_rounded,
      label: 'Shows',
    ),
    _TvRailItem(
      id: '/tv/discover?type=movie',
      path: '/tv/discover?type=movie',
      icon: Icons.movie_creation_outlined,
      label: 'Movies',
    ),
    _TvRailItem(id: '/livetv', path: '/livetv', icon: Icons.live_tv_rounded, label: 'Live TV'),
    _TvRailItem(
      id: '/sports',
      path: '/sports',
      icon: Icons.sports_soccer_rounded,
      label: 'Sports',
    ),
    _TvRailItem(id: '/watchlist', path: '/watchlist', icon: Icons.add_rounded, label: 'My List'),
  ];

  static const _utilityItems = <_TvRailItem>[
    _TvRailItem(
      id: '/tv/settings',
      path: '/tv/settings',
      icon: Icons.settings_outlined,
      label: 'Settings',
      isUtility: true,
    ),
    _TvRailItem(
      id: '/user',
      path: '/user',
      icon: Icons.person_outline_rounded,
      label: 'Account',
      isUtility: true,
    ),
    _TvRailItem(
      id: _exitId,
      icon: Icons.exit_to_app_rounded,
      label: 'Exit App',
      isUtility: true,
    ),
  ];

  bool _railFocused = false;
  final Map<String, FocusNode> _railNodes = {};
  FocusNode? _contentNode;

  FocusNode _railNode(String id) =>
      _railNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'rail:$id'));

  List<String> get _orderedRailIds => [
        _profileId,
        for (final i in _mainItems) i.id,
        for (final i in _utilityItems) i.id,
      ];

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_recordContentFocus);
  }

  void _recordContentFocus() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary == null) return;
    if (_railNodes.containsValue(primary)) return;
    _contentNode = primary;
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_recordContentFocus);
    for (final n in _railNodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  Uri get _parsedLocation => Uri.tryParse(widget.location) ?? Uri(path: '/home');

  bool get _isHome => _parsedLocation.path == '/home';

  bool _isActive(_TvRailItem item) {
    final path = item.path;
    if (path == null) return false;
    final loc = _parsedLocation;
    final target = Uri.tryParse(path);
    if (target == null) return false;
    if (target.path == '/tv/discover') {
      if (loc.path != '/tv/discover' && loc.path != '/discover') return false;
      final wantedType = target.queryParameters['type'];
      final currentType = loc.queryParameters['type'] ?? 'movie';
      return wantedType == currentType;
    }
    return loc.path == target.path || loc.path.startsWith('${target.path}/');
  }

  /// LEFT in the content: let Flutter try, and latch to the rail when it can't.
  void _contentLeft() {
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null && primary.focusInDirection(TraversalDirection.left)) {
      return;
    }
    _contentNode = primary;
    final active = _mainItems.firstWhere(
      _isActive,
      orElse: () => _mainItems[1], // Home
    );
    setState(() => _railFocused = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _railNode(active.id).requestFocus();
    });
    log('tv latch: content -> rail (${active.label})');
  }

  /// UP/DOWN inside the rail walk profile → main nav → bottom utilities.
  void _railMove(int delta) {
    final ids = _orderedRailIds;
    final current = FocusManager.instance.primaryFocus;
    var index = ids.indexWhere((id) => _railNode(id) == current);
    if (index < 0) index = 1; // Home
    final next = (index + delta).clamp(0, ids.length - 1);
    if (next == index) return;
    _railNode(ids[next]).requestFocus();
    if (!_railFocused) {
      setState(() => _railFocused = true);
    }
  }

  void _collapseToContent() {
    if (_railFocused) {
      setState(() => _railFocused = false);
    }
    _focusContent();
  }

  void _handleRailSelect(_TvRailItem item) {
    if (item.id == _exitId) {
      _confirmExit();
      return;
    }
    final path = item.path;
    if (path == null) return;
    setState(() => _railFocused = false);
    if (!_isActive(item)) {
      _contentNode = null;
      context.go(path);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusContent();
      });
    }
  }

  void _handleProfileSelect() {
    setState(() => _railFocused = false);
    context.push('/profiles');
  }

  /// RIGHT in the rail: hand focus back to content, navigating if the user
  /// stopped on a different main/utility route.
  void _railRight() {
    final current = FocusManager.instance.primaryFocus;
    final allNav = [..._mainItems, ..._utilityItems];
    final match = allNav.where((i) => _railNode(i.id) == current).firstOrNull;
    setState(() => _railFocused = false);
    if (match != null && match.path != null && !_isActive(match)) {
      _contentNode = null;
      context.go(match.path!);
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusContent();
    });
  }

  void _focusContent() {
    final remembered = _contentNode;
    if (remembered != null &&
        remembered.context != null &&
        remembered.canRequestFocus) {
      remembered.requestFocus();
      log('tv latch: rail -> content (remembered)');
      return;
    }
    final primary = FocusManager.instance.primaryFocus;
    if (primary != null && primary.focusInDirection(TraversalDirection.right)) {
      return;
    }
    log('tv latch: rail -> content (fallback)');
  }

  Future<void> _confirmExit() async {
    final leave = await showTvDialog<bool>(
      context,
      title: 'Leave TMovies?',
      message: 'Are you sure you want to exit?',
      actions: const [
        TvDialogAction(label: 'Stay', value: false, autofocus: true),
        TvDialogAction(label: 'Exit', value: true, primary: true),
      ],
    );
    if (leave == true) {
      log('tv back: exiting app');
      await SystemNavigator.pop();
    } else if (mounted) {
      _focusContent();
    }
  }

  Future<void> _handleSystemBack() async {
    if (_railFocused) {
      _collapseToContent();
      return;
    }
    final router = GoRouter.of(context);
    final action = resolveTvBack(
      canPop: router.canPop(),
      atHome: _isHome,
    );
    log('tv back: ${action.wire} (at ${widget.location}, canPop=${router.canPop()})');

    switch (action) {
      case TvBackAction.popRoute:
        router.pop();
        return;
      case TvBackAction.goHome:
        router.go('/home');
        return;
      case TvBackAction.confirmExit:
        await _confirmExit();
        return;
      case TvBackAction.closeOverlay:
      case TvBackAction.dismissDialog:
        return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final profiles = ref.watch(profilesProvider).value ?? const <Profile>[];
    final currentId = ref.watch(profileIdProvider);
    final activeProfile = profiles.firstWhere(
      (p) => p.id == currentId,
      orElse: () => profiles.isNotEmpty
          ? profiles.first
          : Profile(
              id: currentId,
              ownerId: 'guest',
              name: 'Profile',
              avatarColor: kWebProfileColors['color-1']!,
            ),
    );

    return TvFormFactorScope(
      formFactor: FormFactor.tv,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          await _handleSystemBack();
        },
        child: FocusTraversalGroup(
          policy: ReadingOrderTraversalPolicy(),
          child: Scaffold(
            backgroundColor: kBackgroundDark,
            body: Stack(
              fit: StackFit.expand,
              children: [
                // ── Content Layer ─────────────────────────────────────────
                CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.arrowLeft):
                        _contentLeft,
                  },
                  child: _isHome
                      ? widget.child
                      : Padding(
                          padding: const EdgeInsets.fromLTRB(68, 22, 36, 12),
                          child: widget.child,
                        ),
                ),

                // ── Subtle collapsed-edge vignette on Home ───────────────
                if (_isHome && !_railFocused)
                  Positioned(
                    left: 0,
                    top: 0,
                    bottom: 0,
                    width: 68,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            colors: [
                              Colors.black.withValues(alpha: 0.78),
                              Colors.black.withValues(alpha: 0.0),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                // ── Expanded Gradient Scrim Overlay ──────────────────────
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: TvDims.railScrimW,
                  child: IgnorePointer(
                    ignoring: !_railFocused,
                    child: AnimatedOpacity(
                      duration: TvDims.revealAnim,
                      curve: Curves.easeOut,
                      opacity: _railFocused ? 1.0 : 0.0,
                      child: const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            colors: [
                              Color(0xF5000000),
                              Color(0xDE000000),
                              Color(0x88000000),
                              Color(0x00000000),
                            ],
                            stops: [0.0, 0.38, 0.72, 1.0],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),

                // ── Floating Left Rail ───────────────────────────────────
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: _railFocused
                      ? TvDims.railExpandedW
                      : TvDims.railCollapsedW,
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.arrowRight):
                          _railRight,
                      const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                          _railMove(-1),
                      const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                          _railMove(1),
                      const SingleActivator(LogicalKeyboardKey.escape):
                          _collapseToContent,
                    },
                    child: Padding(
                      padding: const EdgeInsets.only(top: 22, bottom: 20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Top: Profile switcher (revealed when expanded)
                          AnimatedOpacity(
                            duration: TvDims.revealAnim,
                            opacity: _railFocused ? 1.0 : 0.0,
                            child: IgnorePointer(
                              ignoring: !_railFocused,
                              child: _ProfileSwitchRow(
                                profile: activeProfile,
                                node: _railNode(_profileId),
                                expanded: _railFocused,
                                allowFocus: _railFocused,
                                onFocusChange: _onRailFocusChange,
                                onSelect: _handleProfileSelect,
                              ),
                            ),
                          ),
                          const Spacer(),
                          // Middle: Primary Navigation Icons + Labels
                          for (final item in _mainItems)
                            _RailRow(
                              item: item,
                              node: _railNode(item.id),
                              active: _isActive(item),
                              expanded: _railFocused,
                              allowFocus: true,
                              onFocusChange: _onRailFocusChange,
                              onSelect: () => _handleRailSelect(item),
                            ),
                          const Spacer(),
                          // Bottom: Utility Links (revealed when expanded)
                          AnimatedOpacity(
                            duration: TvDims.revealAnim,
                            opacity: _railFocused ? 1.0 : 0.0,
                            child: IgnorePointer(
                              ignoring: !_railFocused,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (final item in _utilityItems)
                                    _RailRow(
                                      item: item,
                                      node: _railNode(item.id),
                                      active: _isActive(item),
                                      expanded: _railFocused,
                                      allowFocus: _railFocused,
                                      onFocusChange: _onRailFocusChange,
                                      onSelect: () => _handleRailSelect(item),
                                    ),
                                ],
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
          ),
        ),
      ),
    );
  }

  void _onRailFocusChange(bool _) {
    final hasFocus = _railNodes.values.any((n) => n.hasFocus);
    if (_railFocused != hasFocus && mounted) {
      setState(() => _railFocused = hasFocus);
    }
  }
}

class _ProfileSwitchRow extends StatelessWidget {
  const _ProfileSwitchRow({
    required this.profile,
    required this.node,
    required this.expanded,
    required this.allowFocus,
    required this.onFocusChange,
    required this.onSelect,
  });

  final Profile profile;
  final FocusNode node;
  final bool expanded;
  final bool allowFocus;
  final ValueChanged<bool> onFocusChange;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final initial =
        profile.name.trim().isEmpty ? '?' : profile.name.trim()[0].toUpperCase();
    return TvFocusable(
      focusNode: node,
      focusId: 'rail:profile',
      allowFocus: allowFocus,
      showRing: false,
      scale: 1.0,
      onFocusChange: onFocusChange,
      onSelect: onSelect,
      child: ListenableBuilder(
        listenable: node,
        builder: (context, _) {
          final focused = node.hasFocus;
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: Color(profile.avatarColor),
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(
                      color: focused ? Colors.white : Colors.transparent,
                      width: 2,
                    ),
                  ),
                  child: Text(
                    initial,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ),
                if (expanded) ...[
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          profile.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight:
                                focused ? FontWeight.w700 : FontWeight.w600,
                            color: focused
                                ? Colors.white
                                : const Color(0xFFE0E0E0),
                          ),
                        ),
                        const Text(
                          'Switch Profiles',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: Color(0xFFA8A8A8),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

class _RailRow extends StatelessWidget {
  const _RailRow({
    required this.item,
    required this.node,
    required this.active,
    required this.expanded,
    required this.allowFocus,
    required this.onFocusChange,
    required this.onSelect,
  });

  final _TvRailItem item;
  final FocusNode node;
  final bool active;
  final bool expanded;
  final bool allowFocus;
  final ValueChanged<bool> onFocusChange;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: node,
      focusId: 'rail:${item.label}',
      allowFocus: allowFocus,
      showRing: false,
      scale: 1.0,
      onFocusChange: onFocusChange,
      onSelect: onSelect,
      child: ListenableBuilder(
        listenable: node,
        builder: (context, _) {
          final focused = node.hasFocus;
          final verticalPad = item.isUtility ? 5.0 : 8.5;
          return Padding(
            padding: EdgeInsets.symmetric(vertical: verticalPad),
            child: SizedBox(
              height: item.isUtility ? 24 : 30,
              child: Row(
                children: [
                  SizedBox(
                    width: TvDims.railCollapsedW,
                    child: item.isUtility
                        ? const SizedBox.shrink()
                        : Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                item.icon,
                                size: 21,
                                color: (focused || active)
                                    ? Colors.white
                                    : const Color(0xFF9E9E9E),
                              ),
                              const SizedBox(height: 3),
                              AnimatedContainer(
                                duration: TvDims.revealAnim,
                                width: active ? 18 : 0,
                                height: 2.5,
                                decoration: BoxDecoration(
                                  color: kPrimaryAccent,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            ],
                          ),
                  ),
                  if (expanded)
                    Expanded(
                      child: AnimatedOpacity(
                        duration: TvDims.revealAnim,
                        opacity: expanded ? 1.0 : 0.0,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 16),
                          child: Text(
                            item.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: item.isUtility ? 13 : 16,
                              fontWeight: focused
                                  ? FontWeight.w800
                                  : (active ? FontWeight.w600 : FontWeight.w500),
                              color: focused
                                  ? Colors.white
                                  : (active
                                      ? const Color(0xFFEAEAEA)
                                      : const Color(0xFFB3B3B3)),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
