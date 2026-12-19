/// External mirror hosts from the 1shows source list.
///
/// The list itself is decrypted by [MakimaClient]; hosts we cannot resolve are
/// hidden rather than shown as dead buttons. Only verified resolvers are
/// registered:
///  * HubCloud → signed R2 URL
///  * FilesDL cloud → public R2 URL
///
/// The 111477 direct files are omitted here because the 111477 tab already
/// lists them through the resolver.
library;

import '../../core/debrid/release_info.dart';
import 'hosts/host_download_resolver.dart';
import 'makima_client.dart';
import 'resolver_download_source.dart';

class MirrorRelease {
  const MirrorRelease({
    required this.label,
    required this.pageUrl,
    required this.provider,
    required this.info,
    required this.quality,
    required this.sizeLabel,
  });

  final String label;
  final String pageUrl;
  final String provider;
  final ReleaseInfo info;
  final String quality;
  final String sizeLabel;

  int? get height => info.height;
  int? get sizeMb => info.sizeMb;
}

class MirrorDownloadSource {
  MirrorDownloadSource({
    required MakimaClient client,
    required List<HostDownloadResolver> resolvers,
  })  : _client = client,
        _resolvers = List.unmodifiable(resolvers);

  final MakimaClient _client;
  final List<HostDownloadResolver> _resolvers;

  Future<List<MirrorRelease>> list({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
  }) async {
    final sources = await _client.list(
      tmdbId: tmdbId,
      type: type,
      season: season,
      episode: episode,
    );

    final out = <MirrorRelease>[];
    final seen = <String>{};
    for (final source in sources) {
      final uri = Uri.tryParse(source.url);
      if (uri == null) continue;

      // Direct library files: the 111477 tab owns these.
      if (uri.host.toLowerCase().contains('111477.xyz')) continue;

      final resolver = _resolverFor(uri);
      if (resolver == null) continue; // unsupported hosts are hidden
      if (!seen.add('${resolver.provider}|${source.url}')) continue;

      final info = ReleaseParser.parse(source.label);
      out.add(MirrorRelease(
        label: source.label.isEmpty ? '${resolver.provider} release' : source.label,
        pageUrl: source.url,
        provider: resolver.provider,
        info: info,
        quality: ResolverDownloadSource.qualityLabel(info),
        sizeLabel: ResolverDownloadSource.sizeLabel(info),
      ));
    }

    out.sort(_bestFirst);
    return out;
  }

  Future<HostDownload?> resolve(MirrorRelease release) {
    final uri = Uri.tryParse(release.pageUrl);
    if (uri == null) return Future.value(null);
    final resolver = _resolverFor(uri);
    if (resolver == null) return Future.value(null);
    return resolver.resolve(uri);
  }

  HostDownloadResolver? _resolverFor(Uri uri) {
    for (final resolver in _resolvers) {
      if (resolver.matches(uri)) return resolver;
    }
    return null;
  }

  static int _bestFirst(MirrorRelease a, MirrorRelease b) {
    final height = (b.height ?? 0).compareTo(a.height ?? 0);
    if (height != 0) return height;
    return (a.sizeMb ?? 1 << 30).compareTo(b.sizeMb ?? 1 << 30);
  }
}
