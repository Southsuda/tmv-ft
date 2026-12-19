/// Data models for the Sports stream system, ported from the Kotlin app.
library;

/// True for feeds served by our relay API (`/relay/hedy/…`, `/relay/super/…`).
///
/// Those are **plain HLS**: no RB session, no CSL rewriting, no web player —
/// and crucially their path contains the same `/hedy/` + `/super/` tokens as
/// RB's own CDN URLs, so every "needs the web player / signed proxy" check must
/// exclude them or a working native feed gets routed into a WebView.
bool isRelayFeed(String url) {
  final lower = url.toLowerCase();
  return lower.contains('/relay/hedy/') || lower.contains('/relay/super/');
}

/// True for RB CDN feeds that **only** play through RB's own web player —
/// the `/hedy/…` P2P playlists (and the `rblive`/`rbtv` hosts that carry
/// them), which answer `401 Basic` to any plain player.
///
/// These are no longer offered: every hedy feed worth having comes back from
/// the relay as plain HLS. The relay's own `/relay/hedy/…` copies are matched
/// by [isRelayFeed] first and are **never** flagged here, so a working
/// native feed is not mistaken for one that needs a WebView.
bool needsRbWebPlayer(String url) {
  if (isRelayFeed(url)) return false;
  final lower = url.toLowerCase();
  return lower.contains('/hedy/') ||
      lower.contains('rblive') ||
      lower.contains('rbtv');
}

enum SportsServer {
  streamed('StreamFree', '⚡', 'https://strmfree.st/api/'),
  ppv('PPV Streams', '🥊', 'https://api.ppv.st/api/'),
  rbLive('RB Live', '🏟️', 'https://apis-data10.tcllu137fien.ru'),
  livetv('LiveTV', '📡', 'https://cdn.livetv-924.me/rss/'),
  sportsbite('SportsBite', '🟣', 'https://sportsbite.org/api');

  const SportsServer(this.label, this.emoji, this.baseUrl);
  final String label;
  final String emoji;
  final String baseUrl;
}

enum SportsFilterStatus {
  all('All', '📋'),
  live('Live', '🔴'),
  upcoming('Upcoming', '📅');

  const SportsFilterStatus(this.label, this.emoji);
  final String label;
  final String emoji;
}

class SportStreamSource {
  const SportStreamSource({
    required this.name,
    required this.url,
    this.language,
    this.quality,
    this.headers,
    this.playable = true,
    this.note,
    this.matchId,
    this.sportType,
  });

  final String name;
  final String url;
  final String? language;
  final String? quality;

  /// Extra playback headers (referer, session). Null for plain embeds.
  final Map<String, String>? headers;

  /// False when a probe showed the feed answers nothing; the UI greys it out
  /// instead of hiding it.
  final bool playable;

  /// Why a feed is unplayable ("host refused (403)", "timed out", …).
  final String? note;

  /// RB Live match this feed belongs to (from `resolveStreams`).
  /// The web-player path resolves the match page directly from these
  /// instead of scanning every live list (~35 s → ~1 s).
  final int? matchId;
  final int? sportType;
}

class SportEventItem {
  const SportEventItem({
    required this.id,
    required this.title,
    required this.category,
    required this.timestampSeconds,
    this.homeTeam = '',
    this.awayTeam = '',
    this.homeTeamBadge,
    this.awayTeamBadge,
    this.poster,
    this.isLive = false,
    this.streams = const [],
    this.rawSourceKey,
    this.league = '',
    this.feedsPending = false,
  });

  final String id;
  final String title;
  final String category;
  final int timestampSeconds;
  final String homeTeam;
  final String awayTeam;
  final String? homeTeamBadge;
  final String? awayTeamBadge;
  final String? poster;
  final bool isLive;
  final List<SportStreamSource> streams;
  final String? rawSourceKey;

  /// Competition name when the provider knows it (RB Live: "Premier League").
  final String league;

  /// The provider says this fixture has no feeds yet (kickoff still ahead).
  final bool feedsPending;

  bool get hasTeams => homeTeam.isNotEmpty && awayTeam.isNotEmpty;

  String get timeFormatted {
    if (timestampSeconds <= 0) return isLive ? 'LIVE' : '';
    final d = DateTime.fromMillisecondsSinceEpoch(timestampSeconds * 1000)
        .toLocal();
    final h = d.hour.toString().padLeft(2, '0');
    final m = d.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}

class UnifiedProviderEntry {
  const UnifiedProviderEntry({
    required this.server,
    required this.event,
  });

  final SportsServer server;
  final SportEventItem event;

  String get label => server.label;
  String get key => server.name;
}

class UnifiedSportEvent {
  const UnifiedSportEvent({
    required this.id,
    required this.title,
    required this.category,
    required this.league,
    required this.timestampSeconds,
    required this.isLive,
    this.homeTeam = '',
    this.awayTeam = '',
    this.homeTeamBadge,
    this.awayTeamBadge,
    this.poster,
    required this.providers,
  });

  final String id;
  final String title;
  final String category;
  final String league;
  final int timestampSeconds;
  final bool isLive;
  final String homeTeam;
  final String awayTeam;
  final String? homeTeamBadge;
  final String? awayTeamBadge;
  final String? poster;
  final List<UnifiedProviderEntry> providers;

  bool get hasTeams => homeTeam.isNotEmpty && awayTeam.isNotEmpty;
  int get sourceCount => providers.length;
  String get providerSummary => providers.map((p) => p.label).join(' / ');

  String get timeFormatted {
    if (timestampSeconds <= 0) return isLive ? 'LIVE' : '';
    final d = DateTime.fromMillisecondsSinceEpoch(timestampSeconds * 1000)
        .toLocal();
    final h = d.hour.toString().padLeft(2, '0');
    final m = d.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
}
