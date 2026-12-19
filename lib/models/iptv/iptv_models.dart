/// Xtream-Codes portal models.
///
/// Deliberately plain and JSON-serialisable: these go into `SharedPreferences`
/// as plain maps (see `services/iptv/iptv_storage.dart`) rather than into Drift.
/// The volume argument for a real table does not apply — a user keeps tens of
/// verified portals, not thousands. The one genuinely large dataset (the Cloud
/// Vault CSV, ~8,800 rows) is deliberately *not* modelled or persisted at all;
/// it stays in memory behind `services/iptv/cloud_vault.dart`.
///
/// Two identities matter and they are not the same thing:
///
///   * [IptvPortal.key] — `url|user|pass`. Identity *locally*: the same
///     credentials on two hosts are two portals, and both are worth keeping.
///   * [IptvPortal.credKey] — `user|pass`. Identity *globally*: a portal host
///     that dies and reappears at a new address is the same subscription, so
///     this is what stops the harvester accumulating duplicates.
library;

enum IptvSection { live, vod, series }

extension IptvSectionLabel on IptvSection {
  String get label => switch (this) {
        IptvSection.live => 'Live TV',
        IptvSection.vod => 'Films',
        IptvSection.series => 'Series',
      };
}

/// A portal endpoint plus credentials.
class IptvPortal {
  const IptvPortal({
    required this.url,
    required this.username,
    required this.password,
    this.source = 'Unknown',
  });

  /// Base URL, no trailing slash and no `player_api.php`.
  final String url;
  final String username;
  final String password;

  /// Where this portal was found: `Cloud Vault`, `Reddit`, `Manual`, …
  final String source;

  String get key => '$url|$username|$password';

  String get credKey => '$username|$password';

  factory IptvPortal.fromJson(Map<String, dynamic> json) => IptvPortal(
        url: json['url']?.toString() ?? '',
        username: json['username']?.toString() ?? '',
        password: json['password']?.toString() ?? '',
        source: json['source']?.toString() ?? 'Unknown',
      );

  Map<String, dynamic> toJson() => {
        'url': url,
        'username': username,
        'password': password,
        'source': source,
      };

  /// Scrub the password for anything user-visible or loggable.
  @override
  String toString() => 'IptvPortal($url, $username, ******)';
}

/// Catalogue counts, summed from the six `player_api.php` actions.
class PortalCounts {
  const PortalCounts({
    required this.categories,
    required this.channels,
    required this.vodCount,
    required this.seriesCount,
  });

  final int categories;
  final int channels;
  final int vodCount;
  final int seriesCount;

  factory PortalCounts.fromJson(Map<String, dynamic> json) => PortalCounts(
        categories: _asInt(json['categories']),
        channels: _asInt(json['channels']),
        vodCount: _asInt(json['vodCount']),
        seriesCount: _asInt(json['seriesCount']),
      );

  Map<String, dynamic> toJson() => {
        'categories': categories,
        'channels': channels,
        'vodCount': vodCount,
        'seriesCount': seriesCount,
      };
}

/// A portal that actually authenticated.
class VerifiedPortal {
  const VerifiedPortal({
    required this.portal,
    required this.name,
    required this.expiry,
    required this.maxConnections,
    required this.activeConnections,
    this.counts,
  });

  final IptvPortal portal;
  final String name;
  final String expiry;
  final String maxConnections;
  final String activeConnections;
  final PortalCounts? counts;

  String get key => portal.key;
  String get credKey => portal.credKey;

  VerifiedPortal copyWith({PortalCounts? counts}) => VerifiedPortal(
        portal: portal,
        name: name,
        expiry: expiry,
        maxConnections: maxConnections,
        activeConnections: activeConnections,
        counts: counts ?? this.counts,
      );

  factory VerifiedPortal.fromJson(Map<String, dynamic> json) =>
      VerifiedPortal(
        portal: IptvPortal.fromJson(
            (json['portal'] as Map<String, dynamic>?) ?? const {}),
        name: json['name']?.toString() ?? '',
        expiry: json['expiry']?.toString() ?? '',
        maxConnections: json['maxConnections']?.toString() ?? '1',
        activeConnections: json['activeConnections']?.toString() ?? '0',
        counts: json['counts'] is Map<String, dynamic>
            ? PortalCounts.fromJson(json['counts'] as Map<String, dynamic>)
            : null,
      );

  Map<String, dynamic> toJson() => {
        'portal': portal.toJson(),
        'name': name,
        'expiry': expiry,
        'maxConnections': maxConnections,
        'activeConnections': activeConnections,
        if (counts != null) 'counts': counts!.toJson(),
      };
}

class IptvCategory {
  const IptvCategory({required this.id, required this.name});
  final String id;
  final String name;
}

class IptvStream {
  const IptvStream({
    required this.streamId,
    required this.name,
    this.icon = '',
    this.categoryId = '',
    this.containerExt = 'ts',
    this.epgChannelId = '',
    this.kind = 'live',
  });

  final String streamId;
  final String name;
  final String icon;
  final String categoryId;
  final String containerExt;
  final String epgChannelId;

  /// `live` | `vod` | `series`
  final String kind;
}

class IptvEpisode {
  const IptvEpisode({
    required this.id,
    required this.title,
    required this.containerExt,
    required this.season,
    required this.episode,
    this.plot = '',
    this.image = '',
  });

  final String id;
  final String title;
  final String containerExt;
  final int season;
  final int episode;
  final String plot;
  final String image;
}

class EpgEntry {
  const EpgEntry({
    required this.title,
    required this.description,
    required this.start,
    required this.stop,
  });

  final String title;
  final String description;
  final DateTime start;
  final DateTime stop;

  bool get isNow => start.isBefore(DateTime.now()) && stop.isAfter(DateTime.now());
}

/// A concrete playable URL found for a channel, together with the portal it
/// came from — needed because a channel usually resolves on several portals and
/// the user picks one.
class ChannelHit {
  const ChannelHit({
    required this.portal,
    required this.stream,
    required this.streamUrl,
  });

  final VerifiedPortal portal;
  final IptvStream stream;
  final String streamUrl;
}

/// A named channel the app can go looking for, e.g. a specific sports event.
///
/// This replaces the 1.2 MB / 10,113-entry `assets/tv_database.js` bundle from
/// the Android app (dead weight there: no Kotlin file referenced it). Instead of
/// shipping every bolaloca.my channel, the app carries a short list of channels
/// worth finding and resolves each by scanning verified portals' live streams
/// for a name match.
class HardcodedChannel {
  const HardcodedChannel({
    required this.id,
    required this.name,
    required this.keywords,
    this.exclude = const [],
  });

  final String id;
  final String name;

  /// Any one of these appearing in a stream name is a match.
  final List<String> keywords;

  /// Substrings that disqualify a match, for the common case of a generic name
  /// ("Finals") that also matches a dozen unrelated channels.
  final List<String> exclude;
}

/// Case-insensitive match, used both when scanning and when re-filtering stored
/// results on load so a contaminated cache self-heals.
bool hardcodedChannelMatches(
  HardcodedChannel channel,
  String streamName,
) {
  final name = streamName.toLowerCase();
  for (final bad in channel.exclude) {
    if (bad.isNotEmpty && name.contains(bad.toLowerCase())) return false;
  }
  for (final good in channel.keywords) {
    if (good.isNotEmpty && name.contains(good.toLowerCase())) return true;
  }
  return false;
}

int _asInt(Object? v) => switch (v) {
      final num n => n.toInt(),
      final String s => int.tryParse(s.trim()) ?? 0,
      _ => 0,
    };
