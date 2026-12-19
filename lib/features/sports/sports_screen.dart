import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/providers.dart';
import '../../models/sports/sports_models.dart';
import 'sports_controller.dart';
import 'sports_player_screen.dart';
import 'tv_sports_screen.dart';

class SportsScreen extends ConsumerStatefulWidget {
  const SportsScreen({super.key});

  static const Map<String, String> _sportEmojis = {
    'all': '🏆',
    'football': '🏈',
    'soccer': '⚽',
    'basketball': '🏀',
    'american-football': '🏈',
    'american football': '🏈',
    'tennis': '🎾',
    'cricket': '🏏',
    'racing': '🏎️',
    'motor-sports': '🏎️',
    'motorsport': '🏎️',
    'hockey': '🏒',
    'ice-hockey': '🏒',
    'baseball': '⚾',
    'combat': '🥊',
    'fighting': '🥊',
    'mma': '🥊',
    'boxing': '🥊',
    'wrestling': '🤼',
    'rugby': '🏉',
    'darts': '🎯',
    'golf': '⛳',
    'table-tennis': '🏓',
    'volleyball': '🏐',
    'handball': '🤾',
    'other': '📺',
  };

  static String emojiFor(String cat) {
    final lower = cat.toLowerCase().trim();
    return _sportEmojis[lower] ?? '🏅';
  }

  static String labelFor(String cat) {
    final lower = cat.toLowerCase().trim();
    if (lower == 'all') return 'All Sports';
    if (lower == 'football') return 'American Football';
    return lower
        .split(RegExp(r'[-_\s]+'))
        .where((w) => w.isNotEmpty)
        .map((w) => w[0].toUpperCase() + w.substring(1))
        .join(' ');
  }

  @override
  ConsumerState<SportsScreen> createState() => _SportsScreenState();
}

class _SportsScreenState extends ConsumerState<SportsScreen> {
  bool _searching = false;
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _openUnifiedPlayer(UnifiedSportEvent event) {
    final ctrl = ref.read(sportsControllerProvider.notifier);
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => SportsPlayerScreen(
          title: event.title,
          streamUrl: '',
          unifiedEvent: event,
          resolveProvider: ctrl.resolveProviderFeeds,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(isTvProvider)) return const TvSportsScreen();

    final state = ref.watch(sportsControllerProvider);
    final ctrl = ref.read(sportsControllerProvider.notifier);
    final filtered = state.filteredUnifiedEvents;
    final showRails =
        state.activeCategory == 'all' && state.searchQuery.trim().isEmpty;
    final hero = showRails ? state.heroEvent : null;
    final grouped = state.groupedBySport;

    return Scaffold(
      backgroundColor: kBackgroundDark,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 16,
        title: _searching
            ? TextField(
                controller: _searchController,
                autofocus: true,
                style: const TextStyle(color: Colors.white, fontSize: 15),
                decoration: const InputDecoration(
                  hintText: 'Search teams, leagues, sports…',
                  hintStyle: TextStyle(color: kTextMuted, fontSize: 14),
                  border: InputBorder.none,
                ),
                onChanged: ctrl.setSearchQuery,
              )
            : Row(
                children: [
                  const Text(
                    'Live Sports',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 21),
                  ),
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: kPrimaryAccent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: kPrimaryAccent.withValues(alpha: 0.45),
                      ),
                    ),
                    child: Text(
                      '${state.liveCount} LIVE',
                      style: const TextStyle(
                        color: kPrimaryAccent,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                  ),
                ],
              ),
        actions: [
          IconButton(
            icon: Icon(_searching ? Icons.close : Icons.search),
            tooltip: _searching ? 'Close search' : 'Search',
            onPressed: () {
              setState(() {
                _searching = !_searching;
                if (!_searching) {
                  _searchController.clear();
                  ctrl.setSearchQuery('');
                }
              });
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
            onPressed: () => ctrl.loadEvents(),
          ),
        ],
      ),
      body: Column(
        children: [
          // Filter Row: Status Pills + Horizontal Sport Category Pills
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              children: [
                for (final status in SportsFilterStatus.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: _FilterPill(
                      label: '${status.emoji} ${status.label}',
                      active: state.filterStatus == status,
                      onTap: () => ctrl.selectFilterStatus(status),
                    ),
                  ),
                if (state.categories.length > 1) ...[
                  Container(
                    width: 1,
                    margin: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 6,
                    ),
                    color: Colors.white12,
                  ),
                  for (final cat in state.categories)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: _FilterPill(
                        label:
                            '${SportsScreen.emojiFor(cat)} ${SportsScreen.labelFor(cat)}',
                        active: state.activeCategory == cat,
                        onTap: () => ctrl.selectCategory(cat),
                      ),
                    ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 6),

          Expanded(
            child: RefreshIndicator(
              color: kPrimaryAccent,
              onRefresh: ctrl.loadEvents,
              child: Builder(
                builder: (context) {
                  if (state.isLoading && state.unifiedEvents.isEmpty) {
                    return const Center(
                      child: CircularProgressIndicator(color: kPrimaryAccent),
                    );
                  }
                  if (state.error != null && state.unifiedEvents.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.sports,
                              size: 48,
                              color: kTextMuted,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              state.error!,
                              textAlign: TextAlign.center,
                              style: const TextStyle(color: kTextMuted),
                            ),
                            const SizedBox(height: 16),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: kPrimaryAccent,
                                foregroundColor: Colors.black,
                              ),
                              onPressed: ctrl.loadEvents,
                              child: const Text('Try Again'),
                            ),
                          ],
                        ),
                      ),
                    );
                  }
                  if (filtered.isEmpty) {
                    return ListView(
                      children: const [
                        SizedBox(height: 120),
                        Center(
                          child: Text(
                            'No events matching your filters.',
                            style: TextStyle(color: kTextMuted, fontSize: 14),
                          ),
                        ),
                      ],
                    );
                  }

                  if (showRails) {
                    final railEntries = grouped.entries.toList();
                    return ListView(
                      padding: const EdgeInsets.only(bottom: 28),
                      children: [
                        if (hero != null)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 18),
                            child: _UnifiedHeroCard(
                              event: hero,
                              onTap: () => _openUnifiedPlayer(hero),
                            ),
                          ),
                        for (final entry in railEntries) ...[
                          _SportRailSection(
                            category: entry.key,
                            events: entry.value,
                            onTapEvent: _openUnifiedPlayer,
                          ),
                          const SizedBox(height: 18),
                        ],
                      ],
                    );
                  }

                  return GridView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 340,
                          mainAxisExtent: 196,
                          crossAxisSpacing: 12,
                          mainAxisSpacing: 14,
                        ),
                    itemCount: filtered.length,
                    itemBuilder: (_, i) => _BroadcastTile(
                      event: filtered[i],
                      onTap: () => _openUnifiedPlayer(filtered[i]),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FilterPill extends StatelessWidget {
  const _FilterPill({
    required this.label,
    required this.active,
    required this.onTap,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active ? Colors.white : kBackgroundCard,
          border: Border.all(
            color: active ? Colors.white : Colors.white12,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: active ? Colors.black : Colors.white70,
          ),
        ),
      ),
    );
  }
}

class _UnifiedHeroCard extends StatelessWidget {
  const _UnifiedHeroCard({required this.event, required this.onTap});

  final UnifiedSportEvent event;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white12),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF1A1D29), Color(0xFF0D0E13)],
            ),
          ),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (event.isLive) ...[
                    Container(
                      width: 8,
                      height: 8,
                      decoration: const BoxDecoration(
                        color: Color(0xFFEF4444),
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    const Text(
                      'LIVE',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ] else
                    Text(
                      'UPCOMING · ${event.timeFormatted}',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                      ),
                    ),
                  const Spacer(),
                  if (event.league.isNotEmpty)
                    Flexible(
                      child: Text(
                        event.league,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white60,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              if (event.hasTeams) ...[
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Expanded(
                      child: _TeamCrest(
                        name: event.homeTeam,
                        badgeUrl: event.homeTeamBadge,
                        size: 52,
                      ),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 10),
                      child: Text(
                        'VS',
                        style: TextStyle(
                          color: Colors.white38,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.4,
                        ),
                      ),
                    ),
                    Expanded(
                      child: _TeamCrest(
                        name: event.awayTeam,
                        badgeUrl: event.awayTeamBadge,
                        size: 52,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
              Text(
                event.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  height: 1.15,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final p in event.providers)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Text(
                        p.label,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: onTap,
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.white,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 10,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: const Icon(Icons.play_arrow, size: 20),
                label: Text(
                  event.isLive ? 'Watch Live' : 'Open Stream',
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SportRailSection extends StatelessWidget {
  const _SportRailSection({
    required this.category,
    required this.events,
    required this.onTapEvent,
  });

  final String category;
  final List<UnifiedSportEvent> events;
  final ValueChanged<UnifiedSportEvent> onTapEvent;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              Text(
                '${SportsScreen.emojiFor(category)} ${SportsScreen.labelFor(category)}',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${events.length} ${events.length == 1 ? 'match' : 'matches'}',
                style: const TextStyle(color: Colors.white54, fontSize: 12),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 194,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: events.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (_, i) => SizedBox(
              width: 248,
              child: _BroadcastTile(
                event: events[i],
                onTap: () => onTapEvent(events[i]),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _BroadcastTile extends StatelessWidget {
  const _BroadcastTile({required this.event, required this.onTap});

  final UnifiedSportEvent event;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final sub = [
      if (event.league.isNotEmpty)
        event.league
      else
        SportsScreen.labelFor(event.category),
      event.providerSummary,
    ].join(' · ');

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.white12),
                gradient: const LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF1F2332), Color(0xFF101219)],
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  Center(
                    child: event.hasTeams
                        ? Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 18),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                _CrestBadge(
                                  name: event.homeTeam,
                                  url: event.homeTeamBadge,
                                  size: 46,
                                ),
                                const Padding(
                                  padding: EdgeInsets.symmetric(horizontal: 12),
                                  child: Text(
                                    'VS',
                                    style: TextStyle(
                                      color: Colors.white38,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 1.2,
                                    ),
                                  ),
                                ),
                                _CrestBadge(
                                  name: event.awayTeam,
                                  url: event.awayTeamBadge,
                                  size: 46,
                                ),
                              ],
                            ),
                          )
                        : Text(
                            SportsScreen.emojiFor(event.category),
                            style: const TextStyle(fontSize: 36),
                          ),
                  ),
                  Positioned(
                    top: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: event.isLive
                            ? const Color(0xFFE50914)
                            : Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        event.isLive ? '● LIVE' : event.timeFormatted,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    right: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Text(
                        '${event.sourceCount} ${event.sourceCount == 1 ? 'source' : 'sources'}',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 7),
          Text(
            event.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white54, fontSize: 11),
          ),
        ],
      ),
    );
  }
}

class _TeamCrest extends StatelessWidget {
  const _TeamCrest({
    required this.name,
    required this.badgeUrl,
    required this.size,
  });

  final String name;
  final String? badgeUrl;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _CrestBadge(name: name, url: badgeUrl, size: size),
        const SizedBox(height: 6),
        Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _CrestBadge extends StatelessWidget {
  const _CrestBadge({
    required this.name,
    required this.url,
    required this.size,
  });

  final String name;
  final String? url;
  final double size;

  String get _initials {
    final parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) {
      return parts[0].substring(0, parts[0].length.clamp(0, 2)).toUpperCase();
    }
    return (parts[0][0] + parts[1][0]).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final monogram = Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: Colors.white.withValues(alpha: 0.10),
        border: Border.all(color: Colors.white24),
      ),
      alignment: Alignment.center,
      child: Text(
        _initials,
        style: TextStyle(
          color: Colors.white,
          fontSize: size * 0.30,
          fontWeight: FontWeight.w800,
        ),
      ),
    );

    final u = url?.trim() ?? '';
    if (!u.startsWith('http://') && !u.startsWith('https://')) {
      return monogram;
    }

    return SizedBox(
      width: size,
      height: size,
      child: Image.network(
        u,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => monogram,
      ),
    );
  }
}
