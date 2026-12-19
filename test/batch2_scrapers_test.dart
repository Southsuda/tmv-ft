import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/cinebros_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/framex_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/trendimovies_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/vidqueen_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/vidspark_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/vidvault_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/willow_scraper.dart';

void main() {
  group('splitJsonObjects', () {
    test('splits concatenated objects, skipping strings with braces', () {
      final items = splitJsonObjects(
        '{"url":"https://x/a","q":"a{b}"}{"url":"https://x/b"}',
      );
      expect(items.map((e) => (e as Map)['url']),
          ['https://x/a', 'https://x/b']);
    });

    test('junk yields nothing', () {
      expect(splitJsonObjects('nope'), isEmpty);
      expect(splitJsonObjects('{"unclosed"'), isEmpty);
    });
  });

  group('parseCinebrosAnswer', () {
    test('rows come out, relay-first scoring left to the caller', () {
      final found = parseCinebrosAnswer(
        '{"url":"https://x/a.mp4?blob=1","quality":"720"}'
        '{"url":"https://x/stream/b","quality":"1080p","name":"S1"}',
      );
      expect(found, hasLength(2));
      expect(found[1].provider, 'CineBros · S1');
      expect(found[1].title, '1080p');
    });
  });

  group('parseHlsVariants', () {
    test('variants resolve against the master url', () {
      const master = '#EXTM3U\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080\n'
          'v/1080.m3u8\n'
          '#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1280x720\n'
          'https://other/x/720.m3u8\n';
      final vs = parseHlsVariants(master, 'https://cdn/x/master.m3u8');
      expect(vs.map((v) => v.url),
          ['https://cdn/x/v/1080.m3u8', 'https://other/x/720.m3u8']);
      expect(vs.map((v) => v.quality), ['1080p', '720p']);
    });
  });

  group('parseWillowAnswer', () {
    test('qualities plus bare src, named after the source', () {
      final found = parseWillowAnswer({
        'source': {'id': 's1', 'name': 'Alpha'},
        'qualities': [
          {'url': 'https://cdn/x/a.mp4', 'quality': '720'},
          {'url': '', 'quality': '1080p'},
        ],
        'src': 'https://cdn/x/master.m3u8',
      });
      expect(found.map((s) => s.title), ['720p', 'Auto']);
      expect(found.first.provider, 'Willow · Alpha');
    });
  });

  group('parseTrendimoviesLinks', () {
    test('entries become sized rows with language', () {
      final found = parseTrendimoviesLinks([
        {
          'url': 'https://cdn/x/a.mkv',
          'quality': '1080p',
          'file_size': '1.2 GB',
          'language': 'Hindi',
        },
        {'url': 'relative/x.mp4'},
      ]);
      expect(found.single.provider, 'TrendiMovies · 1080p (Hindi) [1.2 GB]');
    });

    test('junk is empty', () {
      expect(parseTrendimoviesLinks('nope'), isEmpty);
      expect(parseTrendimoviesLinks([]), isEmpty);
    });
  });

  group('extractTrendimoviesIslands', () {
    test('unwraps props and tuple wrappers', () {
      const html = '<astro-island props="{&quot;links&quot;:[1,{&quot;url&quot;:&quot;https://x/a&quot;}]}">';
      final islands = extractTrendimoviesIslands(html);
      // `[1, X]` tuples unwrap to X itself, in place under `links`.
      expect(islands.single, {
        'links': {'url': 'https://x/a'}
      });
    });
  });

  group('parseVidvaultPage + cleanVidvaultUrl', () {
    test('quality items become probe candidates', () {
      const html = '<div class="quality-item">Download 1080p</div>'
          '<div class="quality-item">Download 720p</div>';
      expect(
        parseVidvaultPage(html).map((q) => q.quality),
        ['1080p', '720p'],
      );
    });

    test('urls clean to mkv/mp4 files', () {
      expect(cleanVidvaultUrl('https://x/a.mkv?t=1'), 'https://x/a.mkv');
      expect(cleanVidvaultUrl('https://x/a'), 'https://x/a.mkv');
      expect(cleanVidvaultUrl(''), isNull);
      expect(cleanVidvaultUrl('relative'), isNull);
    });
  });

  group('parseVidqueenSource', () {
    test('manifest variants, mp4 qualities and bare url', () {
      final found = parseVidqueenSource('Ruby', {
        'label': 'Ruby',
        'manifest': '#EXTM3U\n'
            '#EXT-X-STREAM-INF:RESOLUTION=1920x1080\n'
            'https://cdn/x/1080.m3u8\n',
        'qualities': [
          {'url': 'https://cdn/x/720.mp4', 'quality': 720, 'type': 'mp4'},
        ],
      });
      expect(found.map((s) => s.url),
          ['https://cdn/x/1080.m3u8', 'https://cdn/x/720.mp4']);
      expect(found.first.title, '1080p');
      expect(found.last.title, '720p');
    });

    test('bare url falls back when nothing else answers', () {
      final found = parseVidqueenSource('Jet', {
        'url': 'https://cdn/x/v.mp4',
        'h': 720,
      });
      expect(found.single.title, '720p');
    });
  });

  group('parseFramexAnswer', () {
    test('success envelope becomes rows with provider fallback', () {
      final found = parseFramexAnswer(
        '{"success":true,"provider":"Titan",'
        '"sources":[{"url":"https://x/a.m3u8","quality":"1080p"},'
        '{"url":"https://x/b.mp4","server":"S1"}]}',
      );
      expect(found?.map((s) => s.provider),
          ['FrameX · Titan', 'FrameX · S1']);
      expect(found?.map((s) => s.title), ['1080p', 'Auto']);
    });

    test('failures and junk are null', () {
      expect(parseFramexAnswer('{"success":false}'), isNull);
      expect(parseFramexAnswer('nope'), isNull);
    });
  });
}
