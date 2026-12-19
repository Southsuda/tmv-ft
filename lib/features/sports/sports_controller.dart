import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/sports/sports_models.dart';
import '../../services/sports/livetv_service.dart';
import '../../services/sports/match_matcher.dart';
import '../../services/sports/rb_relay_service.dart';
import '../../services/sports/rblive_service.dart';
import '../../services/sports/sports_service.dart';
import '../../services/sports/sportsbite_service.dart';
import '../../shared/logger.dart';

final sportsServiceProvider = Provider<SportsService>((ref) => SportsService());

final rbLiveServiceProvider = Provider<RbLiveService>((ref) => RbLiveService());

/// Hedy/super feeds as plain HLS from the relay API. Additive: when it is
/// unreachable the RB Live feed list is exactly what it was before.
final rbRelayServiceProvider = Provider<RbRelayService>(
  (ref) => RbRelayService(),
);

final sportsBiteServiceProvider = Provider<SportsBiteService>(
  (ref) => SportsBiteService(),
);

final livetvServiceProvider = Provider<LivetvService>((ref) => LivetvService());

/// One engine for the whole app; the player stops it on exit (kill policy).
final sportsControllerProvider =
    NotifierProvider<SportsController, SportsState>(SportsController.new);

class SportsState {
  const SportsState({
    this.isLoading = true,
    this.server = SportsServer.sportsbite,
    this.filterStatus = SportsFilterStatus.all,
    this.activeCategory = 'all',
    this.categories = const ['all'],
    this.allEvents = const [],
    this.unifiedEvents = const [],
    this.error,
    this.searchQuery = '',
    this.resolvingEventId,
  });

  final bool isLoading;
  final SportsServer server;
  final SportsFilterStatus filterStatus;
  final String activeCategory;
  final List<String> categories;
  final List<SportEventItem> allEvents;
  final List<UnifiedSportEvent> unifiedEvents;
  final String? error;
  final String searchQuery;
  final String? resolvingEventId;

  int get liveCount => unifiedEvents.where((e) => e.isLive).length;

  List<UnifiedSportEvent> get filteredUnifiedEvents {
    Iterable<UnifiedSportEvent> list = unifiedEvents;

    if (activeCategory != 'all') {
      list = list.where((e) => e.category == activeCategory);
    }

    if (filterStatus == SportsFilterStatus.live) {
      list = list.where((e) => e.isLive);
    } else if (filterStatus == SportsFilterStatus.upcoming) {
      list = list.where((e) => !e.isLive);
    }

    final q = searchQuery.trim().toLowerCase();
    if (q.isNotEmpty) {
      list = list.where((e) {
        return e.title.toLowerCase().contains(q) ||
            e.homeTeam.toLowerCase().contains(q) ||
            e.awayTeam.toLowerCase().contains(q) ||
            e.league.toLowerCase().contains(q) ||
            e.category.toLowerCase().contains(q) ||
            e.providers.any((p) => p.label.toLowerCase().contains(q));
      });
    }

    return list.toList(growable: false);
  }

  UnifiedSportEvent? get heroEvent {
    final pool = filteredUnifiedEvents;
    if (pool.isEmpty) return null;
    final liveWithTeams = pool.where((e) => e.isLive && e.hasTeams).toList();
    if (liveWithTeams.isNotEmpty) {
      liveWithTeams.sort((a, b) => b.sourceCount.compareTo(a.sourceCount));
      return liveWithTeams.first;
    }
    final live = pool.where((e) => e.isLive).toList();
    if (live.isNotEmpty) return live.first;
    return pool.first;
  }

  Map<String, List<UnifiedSportEvent>> get groupedBySport {
    final map = <String, List<UnifiedSportEvent>>{};
    for (final ev in filteredUnifiedEvents) {
      (map[ev.category] ??= []).add(ev);
    }
    return map;
  }

  List<SportEventItem> get filteredEvents {
    var list = allEvents;
    if (activeCategory != 'all') {
      list = list.where((e) => e.category == activeCategory).toList();
    }
    if (filterStatus == SportsFilterStatus.live) {
      list = list.where((e) => e.isLive).toList();
    } else if (filterStatus == SportsFilterStatus.upcoming) {
      list = list.where((e) => !e.isLive).toList();
    }
    if (searchQuery.trim().isNotEmpty) {
      final q = searchQuery.toLowerCase().trim();
      list = list.where((e) {
        return e.title.toLowerCase().contains(q) ||
            e.homeTeam.toLowerCase().contains(q) ||
            e.awayTeam.toLowerCase().contains(q) ||
            e.category.toLowerCase().contains(q);
      }).toList();
    }
    return list;
  }

  SportsState copyWith({
    bool? isLoading,
    SportsServer? server,
    SportsFilterStatus? filterStatus,
    String? activeCategory,
    List<String>? categories,
    List<SportEventItem>? allEvents,
    List<UnifiedSportEvent>? unifiedEvents,
    String? error,
    String? searchQuery,
    String? resolvingEventId,
  }) {
    return SportsState(
      isLoading: isLoading ?? this.isLoading,
      server: server ?? this.server,
      filterStatus: filterStatus ?? this.filterStatus,
      activeCategory: activeCategory ?? this.activeCategory,
      categories: categories ?? this.categories,
      allEvents: allEvents ?? this.allEvents,
      unifiedEvents: unifiedEvents ?? this.unifiedEvents,
      error: error,
      searchQuery: searchQuery ?? this.searchQuery,
      resolvingEventId: resolvingEventId,
    );
  }
}

/// Relay feeds first, direct feeds after them, duplicates (same URL)
/// collapsed — and **direct feeds that need RB's web player are dropped**
/// ([needsRbWebPlayer]): a hedy stream is only offered as the relay's plain
/// HLS, never as the WebView variant. Pure so the merge order and that
/// exclusion are unit-testable without a container.
List<SportStreamSource> mergeRbFeeds(
  List<SportStreamSource> relay,
  List<SportStreamSource> direct,
) {
  final seen = <String>{};
  return [
    ...relay,
    ...direct.where((s) => !needsRbWebPlayer(s.url)),
  ].where((s) => s.url.isNotEmpty && seen.add(s.url)).toList(growable: false);
}

class SportsController extends Notifier<SportsState> {
  @override
  SportsState build() {
    Future.microtask(() => loadEvents());
    return const SportsState();
  }

  SportsService get _service => ref.read(sportsServiceProvider);
  RbLiveService get _rbLive => ref.read(rbLiveServiceProvider);
  LivetvService get _livetv => ref.read(livetvServiceProvider);
  SportsBiteService get _sportsBite => ref.read(sportsBiteServiceProvider);

  Future<List<SportEventItem>> _safeLoad(
    String name,
    Future<List<SportEventItem>> Function() fn,
  ) async {
    try {
      return await fn().timeout(const Duration(seconds: 12));
    } catch (e) {
      log('sports unified: $name load failed: $e');
      return const [];
    }
  }

  Future<void> loadEvents() async {
    state = state.copyWith(isLoading: true, error: null);

    try {
      final results = await Future.wait([
        _safeLoad('SportsBite', _sportsBite.loadEvents),
        _safeLoad('RB Live', _rbLive.loadLiveMatches),
        _safeLoad('LiveTV', _livetv.loadEvents),
        _safeLoad('StreamFree', _service.loadStreamedMatches),
        _safeLoad('PPV', _service.loadPpvStreams),
      ]);

      final sbList = results[0];
      final rbList = results[1];
      final ltList = results[2];
      final sfList = results[3];
      final ppvList = results[4];

      final unified = MatchMatcher.merge(
        sportsbite: sbList,
        rbLive: rbList,
        livetv: ltList,
        streamed: sfList,
        ppv: ppvList,
      );

      final counts = <String, int>{};
      for (final e in unified) {
        if (e.category.isNotEmpty) {
          counts[e.category] = (counts[e.category] ?? 0) + 1;
        }
      }
      final sortedCats = counts.keys.toList()
        ..sort((a, b) => (counts[b] ?? 0).compareTo(counts[a] ?? 0));

      state = state.copyWith(
        isLoading: false,
        allEvents: [...sbList, ...rbList, ...ltList, ...sfList, ...ppvList],
        unifiedEvents: unified,
        categories: ['all', ...sortedCats],
        error: unified.isEmpty
            ? 'No live or upcoming sports events found.'
            : null,
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: 'Failed to load sports: $e',
      );
    }
  }

  void switchServer(SportsServer server) {
    if (state.server == server) return;
    state = state.copyWith(server: server, activeCategory: 'all');
    loadEvents();
  }

  void selectCategory(String category) {
    state = state.copyWith(activeCategory: category);
  }

  void selectFilterStatus(SportsFilterStatus status) {
    state = state.copyWith(filterStatus: status);
  }

  void setSearchQuery(String query) {
    state = state.copyWith(searchQuery: query);
  }

  Future<List<SportStreamSource>> resolveProviderFeeds(
    UnifiedProviderEntry entry,
  ) async {
    if (entry.event.streams.isNotEmpty) return entry.event.streams;
    final key = entry.event.rawSourceKey;
    if (key == null || key.isEmpty) return const [];

    try {
      return switch (entry.server) {
        SportsServer.sportsbite => await _sportsBite.resolveStreams(key),
        SportsServer.rbLive => await _resolveRbLive(entry.event),
        SportsServer.livetv => await _livetv.resolveStreams(key),
        SportsServer.streamed => await _service.resolveStreamedLinks(key),
        SportsServer.ppv => entry.event.streams,
      };
    } catch (e) {
      log('sports unified: resolve ${entry.label} failed: $e');
      return const [];
    }
  }

  Future<List<SportStreamSource>> resolveStreamsForEvent(
    SportEventItem event,
  ) async {
    if (event.streams.isNotEmpty) return event.streams;
    final key = event.rawSourceKey;
    if (key == null) return const [];

    state = state.copyWith(resolvingEventId: event.id);
    try {
      final streams = switch (state.server) {
        SportsServer.rbLive => await _resolveRbLive(event),
        SportsServer.livetv => await _livetv.resolveStreams(key),
        SportsServer.sportsbite => await _sportsBite.resolveStreams(key),
        _ => await _service.resolveStreamedLinks(key),
      };
      state = state.copyWith(resolvingEventId: null);
      return streams;
    } catch (_) {
      state = state.copyWith(resolvingEventId: null);
      return const [];
    }
  }

  /// `rawSourceKey` is `rb|<matchId>|<sportType>` (see `RbLiveService.toEventItem`).
  Future<List<SportStreamSource>> _resolveRbLive(SportEventItem event) async {
    final parts = (event.rawSourceKey ?? '').split('|');
    if (parts.length < 3) return const [];
    final matchId = int.tryParse(parts[1]);
    final sportType = int.tryParse(parts[2]);
    if (matchId == null || sportType == null) return const [];

    final relay = await ref
        .read(rbRelayServiceProvider)
        .fetchFeeds(matchId: matchId, sportType: sportType);

    List<SportStreamSource> direct = const [];
    try {
      direct = await _rbLive.resolveStreams(
        matchId: matchId,
        sportType: sportType,
      );
    } catch (_) {
      // Direct resolution failing must not throw away working relay feeds.
    }

    return mergeRbFeeds(relay, direct);
  }
}
