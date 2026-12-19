/// Unified Sports, at 10 feet — shared `SportsController`, focusable hero &
/// 16:9 broadcast sport rails, and direct failover playback in `SportsPlayerScreen`.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../models/sports/sports_models.dart';
import '../../shared/tv_widgets.dart';
import 'sports_controller.dart';
import 'sports_player_screen.dart';
import 'sports_screen.dart' show SportsScreen;

class TvSportsScreen extends ConsumerStatefulWidget {
  const TvSportsScreen({super.key});

  @override
  ConsumerState<TvSportsScreen> createState() => _TvSportsScreenState();
}

class _TvSportsScreenState extends ConsumerState<TvSportsScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final state = ref.read(sportsControllerProvider);
      if (state.unifiedEvents.isEmpty && !state.isLoading) {
        ref.read(sportsControllerProvider.notifier).loadEvents();
      }
    });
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
    final state = ref.watch(sportsControllerProvider);
    final ctrl = ref.read(sportsControllerProvider.notifier);
    final events = state.filteredUnifiedEvents;
    final showRails = state.activeCategory == 'all';
    final hero = showRails ? state.heroEvent : null;
    final grouped = state.groupedBySport;

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Live Sports', style: TvText.section.copyWith(fontSize: 30)),
              const SizedBox(width: 14),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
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
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              if (state.isLoading)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: kPrimaryAccent,
                  ),
                ),
              const Spacer(),
              Text(
                '${events.length} ${events.length == 1 ? 'match' : 'matches'}',
                style: TvText.caption,
              ),
              const SizedBox(width: 14),
              TvButton(
                label: 'Refresh',
                focusId: 'sports:refresh',
                onSelect: () => ctrl.loadEvents(),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Live / upcoming status filter
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final status in SportsFilterStatus.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: TvButton(
                      label: '${status.emoji} ${status.label}',
                      focusId: 'sports:status:${status.name}',
                      primary: state.filterStatus == status,
                      autofocus: status == SportsFilterStatus.all,
                      onSelect: () => ctrl.selectFilterStatus(status),
                    ),
                  ),
              ],
            ),
          ),

          if (state.categories.length > 1) ...[
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final cat in state.categories)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: TvButton(
                        label:
                            '${SportsScreen.emojiFor(cat)} ${SportsScreen.labelFor(cat)}',
                        focusId: 'sports:cat:$cat',
                        primary: state.activeCategory == cat,
                        onSelect: () => ctrl.selectCategory(cat),
                      ),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 16),

          Expanded(
            child: state.error != null && state.unifiedEvents.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('Could not load matches', style: TvText.section),
                        const SizedBox(height: 8),
                        Text(state.error!, style: TvText.caption),
                        const SizedBox(height: 16),
                        TvButton(
                          label: 'Retry',
                          primary: true,
                          autofocus: true,
                          onSelect: () => ctrl.loadEvents(),
                        ),
                      ],
                    ),
                  )
                : events.isEmpty
                ? Center(
                    child: Text(
                      'No events matching filters.',
                      style: TvText.caption,
                    ),
                  )
                : showRails
                ? ListView(
                    padding: const EdgeInsets.only(bottom: 32),
                    children: [
                      if (hero != null) ...[
                        _TvHeroCard(
                          event: hero,
                          onSelect: () => _openUnifiedPlayer(hero),
                        ),
                        const SizedBox(height: 22),
                      ],
                      for (final entry in grouped.entries) ...[
                        Row(
                          children: [
                            Text(
                              '${SportsScreen.emojiFor(entry.key)} ${SportsScreen.labelFor(entry.key)}',
                              style: TvText.section.copyWith(fontSize: 20),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              '${entry.value.length} ${entry.value.length == 1 ? 'match' : 'matches'}',
                              style: TvText.caption,
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          height: 210,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: entry.value.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 16),
                            itemBuilder: (_, i) => SizedBox(
                              width: 280,
                              child: _TvBroadcastTile(
                                event: entry.value[i],
                                onSelect: () =>
                                    _openUnifiedPlayer(entry.value[i]),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                      ],
                    ],
                  )
                : GridView.builder(
                    padding: const EdgeInsets.only(bottom: 32),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          childAspectRatio: 1.35,
                          crossAxisSpacing: 16,
                          mainAxisSpacing: 16,
                        ),
                    itemCount: events.length,
                    itemBuilder: (_, i) => _TvBroadcastTile(
                      event: events[i],
                      onSelect: () => _openUnifiedPlayer(events[i]),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class _TvHeroCard extends StatelessWidget {
  const _TvHeroCard({required this.event, required this.onSelect});

  final UnifiedSportEvent event;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusId: 'sports:hero:${event.id}',
      borderRadius: BorderRadius.circular(14),
      onSelect: onSelect,
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: Colors.white12),
          gradient: const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF1A1D29), Color(0xFF0D0E13)],
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    event.isLive
                        ? '● LIVE · ${event.league.isNotEmpty ? event.league : SportsScreen.labelFor(event.category)}'
                        : 'UPCOMING · ${event.timeFormatted}',
                    style: const TextStyle(
                      color: kPrimaryAccent,
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    event.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    '${event.sourceCount} ${event.sourceCount == 1 ? 'source' : 'sources'}: ${event.providerSummary}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TvText.caption,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 24),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.play_arrow, color: Colors.black, size: 22),
                  const SizedBox(width: 6),
                  Text(
                    event.isLive ? 'Watch Live' : 'Open Stream',
                    style: const TextStyle(
                      color: Colors.black,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TvBroadcastTile extends StatelessWidget {
  const _TvBroadcastTile({required this.event, required this.onSelect});

  final UnifiedSportEvent event;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final sub = [
      if (event.league.isNotEmpty)
        event.league
      else
        SportsScreen.labelFor(event.category),
      event.providerSummary,
    ].join(' · ');

    return TvFocusable(
      focusId: 'sports:tile:${event.id}',
      borderRadius: BorderRadius.circular(10),
      onSelect: onSelect,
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
              child: Stack(
                children: [
                  Center(
                    child: Text(
                      SportsScreen.emojiFor(event.category),
                      style: const TextStyle(fontSize: 38),
                    ),
                  ),
                  Positioned(
                    top: 8,
                    left: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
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
                          fontSize: 11,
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
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.72),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        '${event.sourceCount} ${event.sourceCount == 1 ? 'source' : 'sources'}',
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            event.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TvText.caption,
          ),
        ],
      ),
    );
  }
}
