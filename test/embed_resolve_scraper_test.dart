import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/embed_resolve_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';

void main() {
  group('EmbedResolveScraper', () {
    test('fromPlayable sets mimeType for hls and dash', () {
      final hls = EmbedResolveScraper.fromPlayable({
        'playUrl': '/relay/tok123',
        'sourceName': 'Cinejoy',
        'sourceId': 'cinejoy',
        'quality': '1080p',
        'type': 'hls',
      }, 'https://embed.tush.my.id');
      expect(hls, isNotNull);
      expect(hls!.url, 'https://embed.tush.my.id/relay/tok123');
      expect(hls.mimeType, 'application/x-mpegURL');
      expect(hls.scraperId, 'cinejoy');

      final dash = EmbedResolveScraper.fromPlayable({
        'playUrl': '/relay/dash456/manifest.mpd',
        'sourceName': 'Cinemaos',
        'sourceId': 'cinemaos',
        'type': 'dash',
      }, 'https://embed.tush.my.id');
      expect(dash, isNotNull);
      expect(dash!.mimeType, 'application/dash+xml');

      final file = EmbedResolveScraper.fromPlayable({
        'playUrl': '/relay/mp4789',
        'sourceName': 'Movy',
        'sourceId': 'movy',
        'type': 'file',
      }, 'https://embed.tush.my.id');
      expect(file, isNotNull);
      expect(file!.mimeType, isNull);
    });

    test('parseSseLine parses stream and done events', () {
      final streamEv = EmbedResolveScraper.parseSseLine(
        'data: {"kind":"stream","stream":{"playUrl":"/relay/abc","sourceName":"FrameX","sourceId":"framextv","type":"hls","verified":true}}',
        base: 'https://embed.tush.my.id',
      );
      expect(streamEv, isNotNull);
      expect(streamEv!.done, isFalse);
      expect(streamEv.verified, isTrue);
      expect(streamEv.source!.scraperId, 'framex');
      expect(streamEv.source!.mimeType, 'application/x-mpegURL');

      final doneEv = EmbedResolveScraper.parseSseLine(
        'data: {"kind":"done"}',
        base: 'https://embed.tush.my.id',
      );
      expect(doneEv, isNotNull);
      expect(doneEv!.done, isTrue);
      expect(doneEv.source, isNull);

      expect(
        EmbedResolveScraper.parseSseLine(': keepalive', base: 'https://x.test'),
        isNull,
      );
    });

    test('serverSourceId maps app aliases back to embed-server ids', () {
      expect(EmbedResolveScraper.serverSourceId('framex'), 'framextv');
      expect(
        EmbedResolveScraper.serverSourceId('threeyedraven'),
        '3eyedraven',
      );
      expect(EmbedResolveScraper.serverSourceId('cinejoy'), 'cinejoy');
    });

    test('resignSource sends mode=first and src=serverId and picks verified',
        () async {
      final dio = Dio();
      Uri? capturedUri;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            capturedUri = options.uri;
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'streams': [
                    {
                      'playUrl': '/relay/unverified',
                      'sourceName': 'FrameX',
                      'sourceId': 'framextv',
                      'type': 'hls',
                      'verified': false,
                    },
                    {
                      'playUrl': '/relay/verified_fresh',
                      'sourceName': 'FrameX',
                      'sourceId': 'framextv',
                      'type': 'hls',
                      'verified': true,
                    },
                  ],
                },
              ),
            );
          },
        ),
      );

      final scraper = EmbedResolveScraper(dio: dio, base: 'https://embed.test');
      final fresh = await scraper.resignSource(
        const ScrapeRequest(tmdbId: 550, type: 'movie'),
        'framex',
      );
      expect(capturedUri?.path, '/api/resolve');
      expect(capturedUri?.queryParameters['mode'], 'first');
      expect(capturedUri?.queryParameters['src'], 'framextv');
      expect(fresh, isNotNull);
      expect(fresh!.url, 'https://embed.test/relay/verified_fresh');
      expect(fresh.mimeType, 'application/x-mpegURL');
    });
  });
}
