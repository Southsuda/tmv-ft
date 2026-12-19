/// The 111477 resolver as a direct-download source.
///
/// The app's player already talks to the same resolver behind the `Auto`
/// source. That path deliberately caps size/resolution so playback stays
/// smooth; a download picker must not inherit those gates. This source asks the
/// gate for the raw stream list instead and maps each release to a quality and
/// size the sheet can display.
///
/// The URLs are ordinary range-served `*.workers.dev` files: no token, no
/// Referer, and the same MKV magic the integrity check expects.
library;

import '../models/download_item.dart';
import '../../core/debrid/release_info.dart';
import '../../core/debrid/resolver_client.dart';
import '../../core/debrid/resolver_gate.dart';
import '../../core/debrid/source_config.dart';

/// One raw resolver release, formatted for the download sheet.
class ResolverRelease {
  const ResolverRelease({
    required this.stream,
    required this.info,
    required this.quality,
    required this.sizeLabel,
    required this.title,
  });

  final ResolverStream stream;
  final ReleaseInfo info;

  /// `2160p`, `1080p`, … or `REMUX`/`Unknown`.
  final String quality;

  /// Human size, or `Size unknown` when the title carries no size tag.
  final String sizeLabel;

  /// Release name with the resolver's trailing `[tag size]` suffix removed.
  final String title;

  int? get height => info.height;
  int? get sizeMb => info.sizeMb;

  String get url => stream.url;

  @override
  String toString() => 'ResolverRelease($quality, $sizeLabel, $title)';
}

class ResolverDownloadSource {
  ResolverDownloadSource({
    required ResolverGate gate,
    required Future<SourceConfig> Function() config,
    this.limit = 25,
  }) : _gate = gate,
       _config = config;

  final ResolverGate _gate;
  final Future<SourceConfig> Function() _config;

  /// The resolver clamps this to 25; 25 is also enough to include every direct
  /// file the library exposes for one title.
  final int limit;

  Future<List<ResolverRelease>> list({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
    bool forceRefresh = false,
  }) async {
    final config = await _config();
    final downloadConfig = config.copyWith(limit: limit);
    final path = ResolverClient.buildPath(
      itemType: type,
      tmdbId: tmdbId,
      season: season ?? 1,
      episode: episode ?? 1,
    );
    final streams = await _gate.resolveStreams(
      downloadConfig,
      path,
      forceRefresh: forceRefresh,
    );
    final releases = <ResolverRelease>[
      for (final stream in streams) _toRelease(stream),
    ];
    releases.sort(_bestFirst);
    return releases;
  }

  /// Re-resolves an item after a pool URL dies or rate-limits us.
  ///
  /// The cached list can hand back the very URL that just failed, so this
  /// always bypasses the TTL cache. When several releases share the item's
  /// quality, a different host is preferred: a 429 from one 111477 pool does
  /// not mean the same object on another pool is unavailable.
  Future<String?> refreshUrl(DownloadedItem item) async {
    final releases = await list(
      tmdbId: item.tmdbId,
      type: item.mediaType,
      season: item.season,
      episode: item.episode,
      forceRefresh: true,
    );
    if (releases.isEmpty) return null;

    final current = item.sourceUrl;
    final currentHost = current == null ? null : Uri.tryParse(current)?.host;
    bool differentHost(ResolverRelease release) {
      final host = Uri.tryParse(release.url)?.host;
      return host != null && host != currentHost;
    }

    bool differentUrl(ResolverRelease release) =>
        current == null || release.url != current;

    for (final release in releases) {
      if (release.quality == item.quality && differentHost(release)) {
        return release.url;
      }
    }
    for (final release in releases) {
      if (release.quality == item.quality && differentUrl(release)) {
        return release.url;
      }
    }
    for (final release in releases) {
      if (differentHost(release)) return release.url;
    }
    for (final release in releases) {
      if (differentUrl(release)) return release.url;
    }
    return releases.first.url;
  }

  static ResolverRelease _toRelease(ResolverStream stream) {
    final info = ReleaseParser.parse(stream.title);
    return ResolverRelease(
      stream: stream,
      info: info,
      quality: qualityLabel(info),
      sizeLabel: sizeLabel(info),
      title: cleanTitle(stream.title),
    );
  }

  static String qualityLabel(ReleaseInfo info) {
    if (info.height != null) return info.qualityChip;
    if (info.remux) return 'REMUX';
    return 'Unknown';
  }

  static String sizeLabel(ReleaseInfo info) {
    final mb = info.sizeMb;
    if (mb == null || mb <= 0) return 'Size unknown';
    if (mb >= 1024) {
      final gb = mb / 1024;
      return '${gb.toStringAsFixed(gb >= 10 ? 1 : 2)} GB';
    }
    return '${mb.toStringAsFixed(0)} MB';
  }

  static final RegExp _sizeSuffix = RegExp(
    r'\[[^\]]*\d+(?:[.,]\d+)?\s*(?:TB|GB|MB)[^\]]*\]\s*$',
    caseSensitive: false,
  );

  static String cleanTitle(String title) =>
      title.replaceFirst(_sizeSuffix, ' ').trim();

  /// Highest resolution first, then the smallest file at that resolution.
  static int _bestFirst(ResolverRelease a, ResolverRelease b) {
    final height = (b.height ?? 0).compareTo(a.height ?? 0);
    if (height != 0) return height;
    return (a.sizeMb ?? 1 << 30).compareTo(b.sizeMb ?? 1 << 30);
  }
}
