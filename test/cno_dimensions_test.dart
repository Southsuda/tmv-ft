import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/debrid/release_info.dart';
import 'package:tmovies_flutter/core/debrid/resolver_client.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';

/// CNO labels its 4K servers with dimensions instead of `2160p`, and the
/// numbers vary per release: `3840x2160`, `3832x1604` (2.39:1 crop),
/// `4096x2160` (DCI). All of them are 4K; a 1920-wide crop is not.
void main() {
  test('CNO dimensions classify 4K by width, not height', () {
    for (final label in [
      '3840x2160',
      '3832x1604',
      '4096x2160',
      '3840x1600',
      '3800x1580',
    ]) {
      expect(ReleaseParser.parse(label).height, 2160, reason: label);
      expect(splitQuality(label).badge, '4K', reason: label);
    }
  });

  test('smaller dimension labels stay in their own tier', () {
    expect(ReleaseParser.parse('1920x800').height, 1080);
    expect(ReleaseParser.parse('1280x536').height, 720);
    expect(splitQuality('1920x800').badge, '1080p');
    expect(splitQuality('2560x1440').badge, '1440p');
  });

  test('a 4K dim row above the ceiling is kept, flagged, not rejected', () {
    final ranked = rankCandidates(
      const [ResolverStream(title: 'CNO · Server 21 3832x1604', url: 'https://x/1')],
      const RankOptions(maxHeight: 1080),
    );
    expect(ranked.single.isRejected, isFalse);
    expect(ranked.single.overCeiling, isTrue);
    expect(ranked.single.info.height, 2160);
  });
}
