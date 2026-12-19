/// The three added indexers, parsed from captured payloads.
///
/// Fixtures are the real responses (`test/fixtures/`), trimmed to a few rows:
/// `yts_list_movies.json` (yts.gg), `eztv_torrents.json` (eztvx.to) and
/// `tpb_search.json` (apibay). If an upstream changes shape, one of these tests
/// fails instead of the picker quietly losing a source.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/torrent/torrent_sources.dart';

String fixture(String name) => File('test/fixtures/$name').readAsStringSync();

dynamic fixtureJson(String name) => jsonDecode(fixture(name));

void main() {
  group('YTS', () {
    test('one release per quality, with real seeds and sizes', () {
      final list = parseYtsListMovies(fixtureJson('yts_list_movies.json'));
      expect(list, hasLength(2));
      expect(list.map((r) => r.provider).toSet(), {'YTS'});
      expect(list.map((r) => r.height), [720, 1080]);
      expect(list.first.seeders, 78);
      expect(list.first.sizeBytes, 1148903752);
      expect(list.first.infoHash, 'ce9156eb497762f8b7577b71c0647a4b0c3423e1',
          reason: 'infohash must be lowercase hex for TorrServer');
      expect(list.first.title, contains('Inception (2010)'));
      expect(list.first.title, contains('bluray'));
    });

    test('quality strings map to heights, and 4K is 2160', () {
      expect(ytsHeight('2160p'), 2160);
      expect(ytsHeight('1080p'), 1080);
      expect(ytsHeight('720p'), 720);
      expect(ytsHeight('4K'), isNull);
      expect(ytsHeight(null), isNull);
    });

    test('an entry without a usable hash is dropped, not guessed', () {
      expect(
          parseYtsTorrent({'quality': '1080p', 'seeds': 5},
              title: 'X', year: 2020),
          isNull);
      expect(
          parseYtsTorrent({'hash': 'CE9156EB', 'quality': '1080p'},
              title: 'X', year: 2020),
          isNull);
    });

    test('a movie with no torrents contributes nothing', () {
      final json = {
        'data': {
          'movies': [
            {'title_long': 'No Torrents (2020)', 'year': 2020},
          ],
        },
      };
      expect(parseYtsListMovies(json), isEmpty);
    });
  });

  group('EZTV', () {
    test('parses filenames, sizes, seeds and the magnet', () {
      final list = parseEztvGetTorrents(fixtureJson('eztv_torrents.json'));
      expect(list, hasLength(3));
      expect(list.map((r) => r.provider).toSet(), {'EZTV'});
      expect(list.first.seeders, 1);
      expect(list.first.sizeBytes, 1200352510);
      expect(list.first.height, 720);
      expect(list[1].height, 1080);
      expect(list.first.magnet, startsWith('magnet:?xt=urn:btih:'));
      expect(list.first.fileName, contains('Boston Blue'));
    });

    test('rows for other shows are dropped — EZTV ignores imdb_id server-side',
        () {
      // The fixture is what eztvx.to actually answered for tt0903747 (Breaking
      // Bad): Boston Blue and Fire Country. Trusting the query would have shown
      // them in a Breaking Bad picker.
      final json = fixtureJson('eztv_torrents.json');
      expect(parseEztvGetTorrents(json, imdbId: 'tt0903747'), isEmpty);
      expect(parseEztvGetTorrents(json, imdbId: 'tt35826715'), hasLength(2));
      expect(parseEztvGetTorrents(json, imdbId: 'tt16098700'), hasLength(1));
    });

    test('the season/episode filter narrows a show-wide response', () {
      final json = fixtureJson('eztv_torrents.json');
      expect(
          parseEztvGetTorrents(json, imdbId: 'tt35826715', season: 2, episode: 3),
          hasLength(2));
      expect(
          parseEztvGetTorrents(json, imdbId: 'tt16098700', season: 5, episode: 3),
          hasLength(1));
      expect(
          parseEztvGetTorrents(json, imdbId: 'tt16098700', season: 9, episode: 1),
          isEmpty);
    });

    test('a row without an identifiable id is not guessed into the list', () {
      final json = {
        'torrents': [
          {
            'hash': 'a' * 40,
            'filename': 'Some.Show.S01E01.1080p.mkv',
            'seeds': 5,
            'size_bytes': '1000',
          },
        ],
      };
      expect(parseEztvGetTorrents(json, imdbId: 'tt0903747'), isEmpty);
    });

    test('an empty torrents array is empty, not an error', () {
      expect(parseEztvGetTorrents({'torrents': []}), isEmpty);
      expect(parseEztvGetTorrents({}), isEmpty);
    });
  });

  group('The Pirate Bay', () {
    test('parses names, seeds, sizes and resolution', () {
      final list = parsePirateBayResponse(fixtureJson('tpb_search.json'));
      expect(list, hasLength(3));
      expect(list.map((r) => r.provider).toSet(), {'The Pirate Bay'});
      expect(list.first.seeders, 733);
      expect(list.first.sizeBytes, 1991613584);
      expect(list.first.height, 1080);
      expect(list[1].height, 2160);
      expect(list[1].hdr, isTrue, reason: 'the HDR10 release says so');
    });

    test("apibay's no-results row is not a torrent", () {
      final rows = [
        {
          'name': 'No results returned',
          'info_hash': '0' * 40,
          'seeders': '0',
          'size': '0',
          'category': '0',
        },
        {
          'name': 'Inception 1080p',
          'info_hash': '0' * 40, // all-zero hash = placeholder
          'seeders': '1',
          'size': '1',
          'category': '207',
        },
      ];
      expect(parsePirateBayResponse(rows), isEmpty);
    });

    test('non-video categories never reach a movie picker', () {
      final rows = [
        {
          'name': 'Some Album 2020 FLAC',
          'info_hash': 'a' * 40,
          'seeders': '10',
          'size': '500000000',
          'category': '104', // audio
        },
        {
          'name': 'Inception 1080p BluRay',
          'info_hash': 'b' * 40,
          'seeders': '10',
          'size': '500000000',
          'category': '207',
        },
      ];
      final list = parsePirateBayResponse(rows);
      expect(list, hasLength(1));
      expect(list.first.infoHash, 'b' * 40);
    });

    test('a JSON string body decodes to the same rows', () {
      final raw = fixture('tpb_search.json');
      expect(decodeJsonList(raw), hasLength(3));
      expect(decodeJsonList(jsonDecode(raw)), hasLength(3));
      expect(decodeJsonList('<html>'), isEmpty);
    });
  });

  group('query building', () {
    test('movies ask for title + year, TV asks for SxxExx', () {
      expect(
        const TorrentQuery(itemType: 'movie', title: 'Inception', year: '2010')
            .query,
        'Inception 2010',
      );
      expect(
        const TorrentQuery(
                itemType: 'tv', title: 'Breaking Bad', season: 1, episode: 7)
            .query,
        'Breaking Bad S01E07',
      );
      expect(
        const TorrentQuery(itemType: 'movie', title: 'Inception').query,
        'Inception',
      );
    });
  });
}
