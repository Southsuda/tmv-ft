import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/braflix_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/lmscript_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/moviebox_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/threeyedraven_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/thugtv_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/watchout_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/yastream_scraper.dart';

Dio stubDio(Map<String, dynamic> routes) {
  final dio = Dio(BaseOptions(validateStatus: (_) => true));
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        final body = routes[options.uri.toString()];
        if (body == null) {
          handler.resolve(
            Response(requestOptions: options, statusCode: 404, data: {}),
          );
        } else {
          handler.resolve(
            Response(requestOptions: options, statusCode: 200, data: body),
          );
        }
      },
    ),
  );
  return dio;
}

void main() {
  group('parseYastreamAnswer', () {
    test('streams become rows, dups and junk drop', () {
      final found = parseYastreamAnswer({
        'streams': [
          {'url': 'https://cdn/x/a.mp4', 'name': 'Alpha'},
          {'url': 'https://cdn/x/a.mp4', 'name': 'Alpha'},
          {'url': '', 'name': 'Empty'},
          {'name': 'NoUrl'},
          'junk',
        ],
      });
      expect(found.single.url, 'https://cdn/x/a.mp4');
      expect(found.single.provider, 'YaStream · Alpha');
    });

    test('missing streams is empty', () {
      expect(parseYastreamAnswer({}), isEmpty);
      expect(parseYastreamAnswer(null), isEmpty);
    });
  });

  group('isWatchoutHls', () {
    test('matches the provider guess', () {
      expect(isWatchoutHls('https://x/master.m3u8'), isTrue);
      expect(isWatchoutHls('https://x/a.txt'), isTrue);
      expect(isWatchoutHls('https://x/master'), isTrue);
      expect(isWatchoutHls('https://x/a.mp4'), isFalse);
      expect(isWatchoutHls('https://x/a'), isTrue);
    });
  });

  group('parseBraflixAnswer', () {
    test('ready answer becomes one row with the best quality', () {
      final found = parseBraflixAnswer({
        'status': 'ready',
        'result': {
          'file': {'stream': '/s/abc/index.mpd'},
          'source': {'quality': '1080,720,480'},
        },
      });
      expect(found?.url, 'https://braflix.dev/s/abc/index.mpd');
      expect(found?.title, '1080p');
      expect(found?.provider, contains('1080p/720p/480p'));
    });

    test('anything not ready is null', () {
      expect(parseBraflixAnswer({'status': 'busy'}), isNull);
      expect(parseBraflixAnswer({}), isNull);
      expect(parseBraflixAnswer(null), isNull);
    });
  });

  group('parseMovieboxAnswer', () {
    test('streams become sized rows', () {
      final found = parseMovieboxAnswer({
        'ok': true,
        'streams': [
          {
            'url': 'https://cdn/x/a.mp4',
            'resolution': 1080,
            'size': 2576980378,
          },
        ],
      });
      expect(found.single.title, '1080p');
      expect(found.single.provider, contains('GB'));
      expect(found.single.headers?['Referer'], 'https://mzfi.me/');
    });

    test('mp4 fallback fills in when streams are absent', () {
      final found = parseMovieboxAnswer(
          {'ok': true, 'mp4': 'https://cdn/x/b.mp4', 'resolution': 720});
      expect(found.single.url, 'https://cdn/x/b.mp4');
    });

    test('noSource and junk are empty', () {
      expect(parseMovieboxAnswer({'ok': true, 'noSource': true}), isEmpty);
      expect(parseMovieboxAnswer({}), isEmpty);
    });
  });

  group('formatMovieboxSize', () {
    test('bytes read human', () {
      expect(formatMovieboxSize(2576980378), contains('GB'));
      expect(formatMovieboxSize(850 * 1024 * 1024), contains('MB'));
      expect(formatMovieboxSize(0), isEmpty);
      expect(formatMovieboxSize(null), isEmpty);
    });
  });

  group('parseLmscriptAnswer', () {
    const data = {
      'items': [
        {
          'tmdb_id': '603',
          'title': 'The Matrix',
          'streams': {
            '720p': 'https://cdn/x/720.mp4',
            '1080p': 'https://cdn/x/1080.mp4',
          },
        },
      ],
    };

    test('qualities come out in ladder order', () {
      final found =
          parseLmscriptAnswer(data, tmdbId: 603, title: 'The Matrix');
      expect(found.map((s) => s.title), ['1080p', '720p']);
    });

    test('no match is empty', () {
      expect(parseLmscriptAnswer(data, tmdbId: 1, title: 'zzz'), isEmpty);
    });
  });

  group('parseThreeEyedRavenAnswer', () {
    test('stream url becomes the row, relative resolves', () {
      final found = parseThreeEyedRavenAnswer({
        'stream': {'url': '/s/x.m3u8', 'format': 'hls'},
      });
      expect(found?.url, 'https://3eyedraven.watch/s/x.m3u8');
      expect(found?.provider, '3EyedRaven');
    });

    test('missing url is null', () {
      expect(parseThreeEyedRavenAnswer({}), isNull);
      expect(parseThreeEyedRavenAnswer({'stream': {}}), isNull);
    });
  });

  group('thugtv full path (stubbed Dio)', () {
    const req = ScrapeRequest(tmdbId: 603, type: 'movie');

    test('direct rows kept, embeds skipped, resolvePath followed', () async {
      final dio = stubDio({
        'https://api.thugtv.online/api/stream/movie/603': {
          'sources': [
            {
              'type': 'file',
              'url': 'https://cdn/x/a.mp4',
              'name': 'Alpha',
              'quality': '1080p',
            },
            {'type': 'embed', 'url': 'https://x/embed'},
            {'type': 'file', 'resolvePath': '/resolve/1', 'name': 'Beta'},
          ],
        },
        'https://thugtv.online/api/resolve/1': {
          'source': {
            'url': 'https://cdn/x/b.m3u8',
            'name': 'Beta',
            'quality': '720p',
          },
        },
      });
      final found = await ThugtvScraper(dio: dio).scrape(req);
      expect(found.map((s) => s.url),
          ['https://cdn/x/a.mp4', 'https://cdn/x/b.m3u8']);
      expect(found.first.provider, contains('Alpha'));
      expect(found.first.title, '1080p');
    });

    test('dead endpoint is empty, not an error', () async {
      final found =
          await ThugtvScraper(dio: stubDio({})).scrape(req);
      expect(found, isEmpty);
    });
  });
}
