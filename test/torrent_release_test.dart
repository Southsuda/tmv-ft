/// Pure rules of the torrent source: parsing the two upstreams, ranking them,
/// and picking the file to play inside a torrent.
///
/// No network here on purpose — the fixtures below are trimmed copies of real
/// payloads (Torrentio for `tt1375666`, Knaben for the same title), so a change
/// to either API's shape fails a test instead of quietly emptying the picker.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/torrent/torrent_release.dart';
import 'package:tmovies_flutter/data/torrent/torrserver.dart';

/// One real Torrentio `streams[]` entry, fields verbatim.
const _torrentio4k = {
  'name': 'Torrentio\n4k HDR',
  'title': 'Inception 2010 PROPER Bluray 2160p AV1 HDR10 EN/ITA/FR/ES/DE OPUS '
      '5.1-UH [UserHEVC]\n👤 281 💾 8.91 GB ⚙️ 1337x\n🇬🇧 / 🇮🇹',
  'infoHash': '2849211f150e966ef7924f43aec22727a644e10d',
  'fileIdx': 0,
  'behaviorHints': {
    'bingeGroup': 'torrentio|4k|BluRay|10bit|HDR',
    'filename': 'Inception.2010.PROPER.Bluray.2160p.AV1.HDR10.OPUS.5.1-UH.mkv',
  },
};

/// A 1080p entry whose name states no resolution — the resolution only exists
/// in `bingeGroup`/`name`. That is the case the fallback exists for.
const _torrentioNoRes = {
  'name': 'Torrentio\n1080p',
  'title': 'Inception 2010 1080p BluRay x264 DTS-WiKi\n👤 1.2k 💾 8.74 GB ⚙️ EZTV',
  'infoHash': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
  'fileIdx': 1,
  'behaviorHints': {'bingeGroup': 'torrentio|1080p|BluRay'},
};

const _knabenResponse = {
  'hits': [
    {
      'bytes': 1986422374,
      'category': 'Movies / HD',
      'hash': '224BF45881252643DFC2E71ABC7B2660A21C68C4',
      'liveSeeders': 729,
      'seeders': 736,
      'title': 'Inception (2010) 1080p BrRip x264 - 1.85GB - YIFY',
      'tracker': 'The Pirate Bay',
      'magnetUrl':
          'magnet:?xt=urn:btih:224BF45881252643DFC2E71ABC7B2660A21C68C4&dn=Inception',
    },
    {
      'bytes': 900000000,
      'category': 'XXX',
      'hash': 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      'liveSeeders': 50,
      'title': 'not a movie',
      'tracker': 'Somewhere',
    },
    {
      'bytes': 400000000,
      'category': 'Software',
      'hash': 'cccccccccccccccccccccccccccccccccccccccc',
      'liveSeeders': 10,
      'title': 'Some app',
      'tracker': 'Somewhere',
    },
  ],
};

TorrentRelease release({
  required String hash,
  String? title,
  int? seeders,
  int? sizeBytes,
  int? height,
  String provider = 'Test',
}) =>
    TorrentRelease(
      title: title ?? 'Release $hash',
      infoHash: hash,
      provider: provider,
      seeders: seeders,
      sizeBytes: sizeBytes,
      height: height,
    );

void main() {
  group('Torrentio', () {
    test('parses the emoji-packed title into numbers', () {
      final r = parseTorrentioStream(_torrentio4k)!;
      expect(r.infoHash, '2849211f150e966ef7924f43aec22727a644e10d');
      expect(r.seeders, 281);
      expect(r.sizeBytes, (8.91 * 1024 * 1024 * 1024).round());
      expect(r.provider, '1337x');
      expect(r.height, 2160);
      expect(r.qualityLabel, '4K');
      expect(r.hdr, isTrue);
      expect(r.fileIdx, 0);
      expect(r.fileName, contains('Inception.2010'));
      expect(r.title, startsWith('Inception 2010 PROPER Bluray'));
    });

    test('a missing resolution in the release name falls back to bingeGroup', () {
      final r = parseTorrentioStream(_torrentioNoRes)!;
      expect(r.height, 1080);
      expect(r.qualityLabel, '1080p');
    });

    test('k-suffixed seeders are scaled', () {
      final r = parseTorrentioStream(_torrentioNoRes)!;
      expect(r.seeders, 1200);
    });

    test('an entry without a usable infohash is rejected, not guessed', () {
      expect(parseTorrentioStream({'name': 'x', 'title': 'y'}), isNull);
      expect(parseTorrentioStream({'infoHash': 'nope'}), isNull);
    });

    test('a whole response parses and keeps order', () {
      final list = parseTorrentioResponse({
        'streams': [_torrentio4k, _torrentioNoRes],
      });
      expect(list, hasLength(2));
      expect(list.first.height, 2160);
      expect(list.last.height, 1080);
    });
  });

  group('Knaben', () {
    test('maps the structured hit fields', () {
      final list = parseKnabenHits(_knabenResponse);
      expect(list, hasLength(1), reason: 'xxx and software are filtered out');
      final r = list.first;
      expect(r.infoHash.toLowerCase(), '224bf45881252643dfc2e71abc7b2660a21c68c4');
      expect(r.seeders, 729, reason: 'liveSeeders wins over the stale count');
      expect(r.sizeBytes, 1986422374);
      expect(r.provider, 'The Pirate Bay');
      expect(r.height, 1080);
      expect(r.magnet, startsWith('magnet:?xt=urn:btih:'));
    });

    test('onlyVideo=false keeps non-video categories', () {
      expect(parseKnabenHits(_knabenResponse, onlyVideo: false),
          hasLength(2), reason: 'software is video-filtered, xxx stays filtered');
    });
  });

  group('magnet', () {
    test('carries the display name and trackers', () {
      final m = buildMagnet('abc123', name: 'Some Movie (2010)');
      expect(m, startsWith('magnet:?xt=urn:btih:abc123&dn=Some%20Movie%20(2010)'));
      expect(m, contains('&tr=udp%3A%2F%2F'));
    });

    test('a release with an upstream magnet keeps it verbatim', () {
      final r = parseKnabenHits(_knabenResponse).first;
      expect(r.magnetUri, r.magnet);
    });
  });

  group('filters', () {
    final all = [
      release(hash: 'h1', seeders: 300, sizeBytes: 2 << 30, height: 1080),
      release(hash: 'h2', seeders: 2, sizeBytes: 1 << 30, height: 720),
      release(hash: 'h3', seeders: 0, sizeBytes: 30 << 30, height: 2160),
    ];

    test('drops releases below the seeder floor, keeps dead ones when it is 0', () {
      expect(applyTorrentFilters(all, minSeeders: 5).map((r) => r.infoHash),
          ['h1']);
      expect(applyTorrentFilters(all, minSeeders: 0).map((r) => r.infoHash),
          ['h1', 'h2', 'h3']);
    });

    test('maxHeight and maxSizeGb gate as they do for streams', () {
      final r = applyTorrentFilters(all,
          minSeeders: 0, maxHeight: 1080, maxSizeGb: 5);
      expect(r.map((e) => e.infoHash), ['h1', 'h2'],
          reason: 'the 30 GB 4K remux fails both gates');
    });

    test('a release with unknown size is kept, not silently dropped', () {
      final unknown = release(hash: 'h4', seeders: 50);
      expect(applyTorrentFilters([unknown], maxSizeGb: 1), hasLength(1));
    });
  });

  group('sort', () {
    final all = [
      release(hash: 'low', seeders: 10, sizeBytes: 5 << 30, height: 2160),
      release(hash: 'mid', seeders: 500, sizeBytes: 2 << 30, height: 1080),
      release(hash: 'top', seeders: 900, sizeBytes: 8 << 30, height: 1080),
    ];

    test('seeders first, then the smaller file', () {
      expect(sortReleases(all, TorrentSort.seeders).map((r) => r.infoHash),
          ['top', 'mid', 'low']);
    });

    test('quality first, seeders inside a resolution', () {
      final sorted = sortReleases(all, TorrentSort.quality);
      expect(sorted.first.infoHash, 'low', reason: '2160p outranks 1080p');
      expect(sorted[1].infoHash, 'top', reason: 'more seeders than mid');
    });

    test('size ascending and descending are exact inverses', () {
      final asc = sortReleases(all, TorrentSort.sizeAsc).map((r) => r.infoHash);
      final desc =
          sortReleases(all, TorrentSort.sizeDesc).map((r) => r.infoHash);
      expect(asc, ['mid', 'low', 'top']);
      expect(desc, ['top', 'low', 'mid']);
    });
  });

  group('dedupe', () {
    test('keeps the entry that knows size and seeders', () {
      final bare = release(hash: 'same');
      final rich = release(hash: 'same', seeders: 40, sizeBytes: 1 << 30);
      final out = dedupeReleases([bare, rich]);
      expect(out, hasLength(1));
      expect(out.first.seeders, 40);
      expect(out.first.sizeBytes, 1 << 30);
    });

    test('the same hash at a different file index is a different release', () {
      final a = TorrentRelease(
          title: 'pack s01e01', infoHash: 'pack', provider: 'x', fileIdx: 0);
      final b = TorrentRelease(
          title: 'pack s01e02', infoHash: 'pack', provider: 'x', fileIdx: 1);
      expect(dedupeReleases([a, b]), hasLength(2));
    });
  });

  group('pickTorrentFile', () {
    const files = [
      TorrentFile(id: 1, path: 'Inception.2010.1080p.mkv', length: 8 << 30),
      TorrentFile(id: 2, path: 'Featurettes/behind.mp4', length: 200 << 20),
      TorrentFile(id: 3, path: 'readme.nfo', length: 2000),
    ];

    test('an explicit filename hint wins', () {
      final f = pickTorrentFile(files, hintName: 'Inception.2010.1080p.mkv');
      expect(f.id, 1);
    });

    test('a hinted name that is not exact still matches by stem', () {
      final f = pickTorrentFile(files, hintName: 'inception.2010.1080p');
      expect(f.id, 1);
    });

    test('without a hint the largest video wins, never the nfo', () {
      expect(pickTorrentFile(files).id, 1);
    });

    test('a season pack is resolved by SxxEyy', () {
      const pack = [
        TorrentFile(id: 1, path: 'Show.S01E01.1080p.mkv', length: 2 << 30),
        TorrentFile(id: 2, path: 'Show.S01E02.1080p.mkv', length: 3 << 30),
      ];
      expect(pickTorrentFile(pack, season: 1, episode: 1).id, 1);
      expect(pickTorrentFile(pack, season: 1, episode: 2).id, 2);
    });

    test('1x02 style tags are understood too', () {
      const pack = [
        TorrentFile(id: 5, path: 'Show 1x01.mkv', length: 1 << 30),
        TorrentFile(id: 6, path: 'Show 1x02.mkv', length: 1 << 30),
      ];
      expect(pickTorrentFile(pack, season: 1, episode: 2).id, 6);
    });

    test('an audio-only torrent still yields a file instead of throwing', () {
      const audio = [
        TorrentFile(id: 1, path: 'book.m4b', length: 400 << 20),
        TorrentFile(id: 2, path: 'cover.jpg', length: 100 << 10),
      ];
      expect(pickTorrentFile(audio).id, 1);
    });

    test('an empty file list is an error, not a silent no-op', () {
      expect(() => pickTorrentFile(const []), throwsA(isA<TorrentEngineException>()));
    });
  });

  group('labels', () {
    test('bytes format the way the picker shows them', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(1 << 30), '1.00 GB');
      expect(formatBytes(1986422374), '1.85 GB');
      expect(formatBytes(700 * 1024 * 1024), '700 MB');
    });

    test('torrent size + seeders survive a JSON round trip', () {
      final r = parseTorrentioStream(_torrentio4k)!;
      final back = TorrentRelease.fromJson(r.toJson());
      expect(back.infoHash, r.infoHash);
      expect(back.seeders, r.seeders);
      expect(back.sizeBytes, r.sizeBytes);
      expect(back.height, r.height);
      expect(back.fileIdx, r.fileIdx);
      expect(back.magnet, isNull, reason: 'Torrentio entries have no magnet');
      expect(back.magnetUri, contains(r.infoHash));
    });
  });
}
