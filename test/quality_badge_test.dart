import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';

void main() {
  test('reads quality out of provider labels', () {
    expect(splitQuality('4K HDR').badge, '4K');
    expect(splitQuality('4K HDR').label, 'HDR');

    expect(splitQuality('4K | English').badge, '4K');
    expect(splitQuality('4K | English').label, 'English');

    expect(splitQuality('1080p | Hindi').badge, '1080p');
    expect(splitQuality('1080p | Hindi').label, 'Hindi');

    expect(splitQuality('720p').badge, '720p');
    expect(splitQuality('UHD').badge, '4K');
    expect(splitQuality('FHD').badge, '1080p');
    expect(splitQuality('2160p').badge, '4K');
  });

  test('falls back to the raw label when there is no quality', () {
    final dcloud = splitQuality('dcloud');
    expect(dcloud.badge, isNull);
    expect(dcloud.label, 'dcloud');
  });

  test('a release filename keeps the badge and drops the filename', () {
    final r = splitQuality('The.Matrix.Reloaded.2003.2160p.BluRay.x265-GRP');
    expect(r.badge, '4K');
    expect(r.label, isEmpty);
  });
}
