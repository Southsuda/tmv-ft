import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/introdb/introdb_client.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;
  int requests = 0;
  RequestOptions? lastOptions;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    lastOptions = options;
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('IntroDbClient (API v4)', () {
    test('sends v4 query params (tmdb_id, tvdb_id, imdb_id, season, episode) and caches per session', () async {
      final adapter = _FakeAdapter((options) {
        final body = jsonEncode({
          'tvdb_id': 81189,
          'type': 'tv',
          'mapping': 'default',
          'intro': [
            {'start_ms': 12000, 'end_ms': 42000},
          ],
        });
        return ResponseBody.fromString(
          body,
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      });

      final dio = Dio(BaseOptions(baseUrl: IntroDbClient.baseUrl))
        ..httpClientAdapter = adapter;
      final client = IntroDbClient(dio: dio);

      final first = await client.getMediaSegments(
        type: 'tv',
        tmdbId: 1396,
        tvdbId: 81189,
        imdbId: 'tt0903747',
        season: 1,
        episode: 2,
      );
      final second = await client.getMediaSegments(
        type: 'tv',
        tmdbId: 1396,
        tvdbId: 81189,
        imdbId: 'tt0903747',
        season: 1,
        episode: 2,
      );

      expect(adapter.requests, 1, reason: 'second call for same episode uses cache');
      expect(adapter.lastOptions?.path, '/media');
      expect(adapter.lastOptions?.queryParameters['tmdb_id'], 1396);
      expect(adapter.lastOptions?.queryParameters['tvdb_id'], 81189);
      expect(adapter.lastOptions?.queryParameters['imdb_id'], 'tt0903747');
      expect(adapter.lastOptions?.queryParameters['season'], 1);
      expect(adapter.lastOptions?.queryParameters['episode'], 2);
      expect(adapter.lastOptions?.queryParameters['mapping'], 'default');
      expect(first.intro, hasLength(1));
      expect(second.intro.first.rawStartMs, 12000);
    });

    test('degrades cleanly to MediaSegments.empty on 404 or server error', () async {
      final adapter = _FakeAdapter((_) {
        return ResponseBody.fromString('Not Found', 404);
      });
      final dio = Dio(BaseOptions(baseUrl: IntroDbClient.baseUrl))
        ..httpClientAdapter = adapter;
      final client = IntroDbClient(dio: dio);

      final res = await client.getMediaSegments(
        type: 'movie',
        tmdbId: 550,
        imdbId: 'tt0137523',
      );
      expect(res.isEmpty, isTrue);
      expect(adapter.lastOptions?.queryParameters.containsKey('season'), isFalse);
    });
  });
}
