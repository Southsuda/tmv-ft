import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/download/hosts/filesdl_resolver.dart';
import 'package:tmovies_flutter/data/download/hosts/hubcloud_resolver.dart';
import 'package:tmovies_flutter/data/download/makima_client.dart';
import 'package:tmovies_flutter/data/download/mirror_download_source.dart';

class _FakeMakima extends MakimaClient {
  _FakeMakima(this.sources);

  final List<MakimaSource> sources;

  @override
  Future<List<MakimaSource>> list({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
  }) async =>
      sources;
}

void main() {
  test('keeps only verified hosts and drops the direct 111477 files', () async {
    final source = MirrorDownloadSource(
      client: _FakeMakima(const [
        MakimaSource(
          label: 'Premium HM',
          url: 'https://goodstream.cc/download/x',
        ),
        MakimaSource(
          label: 'The Odyssey-2026-1080p.mkv (10.90 GB)',
          url: 'https://a.111477.xyz/movies/x.mkv',
        ),
        MakimaSource(
          label: 'Moviesdrive 1080p x264 [4.25 GB]',
          url: 'https://hubcloud.pw/drive/abc',
        ),
        MakimaSource(
          label: 'Filmyfly 720p - Download 1.5Gb {720p-HEVC}',
          url: 'https://new1.filesdl.in/cloud/abc',
        ),
        MakimaSource(
          label: 'Filmyfly 720p - Download 1.3Gb {720p-HEVC 10bit}',
          url: 'https://new1.filesdl.in/drive/abc',
        ),
      ]),
      resolvers: [HubCloudResolver(), FilesDlCloudResolver()],
    );

    final releases = await source.list(tmdbId: 1, type: 'movie');

    expect(releases, hasLength(2));
    expect(releases.map((r) => r.provider), containsAll(['hubcloud', 'filesdl']));
    expect(releases.any((r) => r.pageUrl.contains('111477')), isFalse);
    expect(
      releases.any(
        (r) => r.pageUrl.contains('filesdl') && r.pageUrl.contains('/drive/'),
      ),
      isFalse,
    );
    expect(releases.any((r) => r.pageUrl.contains('goodstream')), isFalse);

    final hub = releases.firstWhere((r) => r.provider == 'hubcloud');
    expect(hub.quality, '1080p');
    expect(hub.sizeLabel, '4.25 GB');

    final files = releases.firstWhere((r) => r.provider == 'filesdl');
    expect(files.quality, '720p');
    expect(files.sizeLabel, '1.50 GB');
  });
}
