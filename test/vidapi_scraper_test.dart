import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/vidapi_scraper.dart';

/// Records the request VidAPI makes and answers with a canned payload, so the
/// URL shape and the parsing can be checked without the network.
class _FakeDio implements Dio {
  _FakeDio(this.respondBody, {this.status = 200});

  final Object? respondBody;
  final int status;
  String? seenPath;
  Map<String, dynamic>? seenQuery;
  Map<String, dynamic>? seenHeaders;

  @override
  Future<Response<T>> get<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    Options? options,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
  }) async {
    seenPath = path;
    seenQuery = queryParameters;
    seenHeaders = options?.headers;
    return Response<T>(
      requestOptions: RequestOptions(path: path),
      data: respondBody as T?,
      statusCode: status,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const imdb = 'tt22084616';

  const payload = {
    'status_code': '200',
    'data': {
      'title': 'Spider-Man: Brand New Day 2026',
      'imdb_id': imdb,
      'file_name': 'Spider-Man Brand New Day (2026) [1080p] [WEBRip] '
          'Spider-Man.Brand.New.Day.2026.1080p.WEBRip.x264.AAC5.1.mp4',
      'stream_urls': [
        'https://cdn.example/pl/one',
        'https://cdn.example/pl/two',
        'https://cdn.example/pl/three',
      ],
    },
  };

  test('keys the api on the imdb id and asks for a movie by default', () async {
    final dio = _FakeDio(payload);
    await VidApiScraper(dio: dio).scrape(
      const ScrapeRequest(tmdbId: 22084616, type: 'movie', imdbId: imdb),
    );

    expect(dio.seenPath, VidApiScraper.apiBase);
    expect(dio.seenQuery, {'imdb': imdb, 'type': 'movie'});
    expect(dio.seenHeaders?['Origin'], 'https://nextgencloudfabric.com');
    expect(dio.seenHeaders?['Referer'],
        'https://nextgencloudfabric.com/embed/movie/$imdb');
  });

  test('tv sends season and episode and switches the referer to /embed/tv',
      () async {
    final dio = _FakeDio(payload);
    await VidApiScraper(dio: dio).scrape(const ScrapeRequest(
      tmdbId: 1399,
      type: 'tv',
      season: 2,
      episode: 7,
      imdbId: imdb,
    ));

    expect(dio.seenQuery, {
      'imdb': imdb,
      'type': 'tv',
      'season': '2',
      'episode': '7',
    });
    expect(dio.seenHeaders?['Referer'],
        'https://nextgencloudfabric.com/embed/tv/$imdb/2/7');
  });

  test('returns one source per stream url, labelled with its quality', () async {
    final found = await VidApiScraper(dio: _FakeDio(payload)).scrape(
      const ScrapeRequest(tmdbId: 22084616, type: 'movie', imdbId: imdb),
    );

    expect(found, hasLength(3));
    expect(found.every((s) => s.provider == 'VidAPI'), isTrue);
    expect(found.first.title, 'HLS · 1080p');
    expect(found.map((s) => s.url),
        containsAll(['https://cdn.example/pl/one', 'https://cdn.example/pl/three']));
    // Playback needs no special headers, so none are attached.
    expect(found.first.headers, isNull);
  });

  test('skips the request entirely when the imdb id is missing', () async {
    final dio = _FakeDio(payload);
    final found = await VidApiScraper(dio: dio).scrape(
      const ScrapeRequest(tmdbId: 22084616, type: 'movie'),
    );

    expect(found, isEmpty);
    expect(dio.seenPath, isNull, reason: 'no request should be made');
    expect(VidApiScraper().needsImdb, isTrue);
  });

  test('empty stream_urls is an empty result, not a crash', () async {
    final found = await VidApiScraper(
      dio: _FakeDio({
        'status_code': '200',
        'data': {'stream_urls': <String>[]},
      }),
    ).scrape(
      const ScrapeRequest(tmdbId: 1, type: 'movie', imdbId: imdb),
    );

    expect(found, isEmpty);
  });
}
