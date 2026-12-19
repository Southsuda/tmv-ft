import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/scrapers/playtorrio_stream_service.dart';

/// PlayTorrio resolution, tested without touching the network.
///
/// These used to be two live-integration tests that called
/// `api.wecollege.net` and asserted a real stream came back. That made the
/// regression gate depend on a third party: when Cloudflare started answering
/// the seed endpoint with `403 / text-html / "Attention Required"` (measured
/// 2026-10-26: `Server: cloudflare`, `CF-RAY: …-SIN`), two tests went red and the
/// suite could no longer tell "the resolver broke" from "the host is blocking
/// this IP".
///
/// So the parse path is pinned against recorded responses instead, and the shape
/// that actually reached the app — a 403 with an HTML body where JSON was
/// expected — is one of the cases.
class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.respond);
  final ResponseBody Function(RequestOptions options) respond;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async =>
      respond(options);

  @override
  void close({bool force = false}) {}
}

void main() {
  ResponseBody html(int status) => ResponseBody.fromString(
        '<html><head><title>Attention Required! | Cloudflare</title></head>'
        '<body>Attention Required</body></html>',
        status,
        headers: {
          Headers.contentTypeHeader: ['text/html; charset=UTF-8'],
        },
      );

  PlayTorrioStreamService serviceWith(
      ResponseBody Function(RequestOptions options) respond) {
    // `validateStatus: true` mirrors the production client: it inspects status
    // codes itself instead of letting Dio throw a 403 first.
    final dio = Dio(BaseOptions(validateStatus: (_) => true));
    dio.httpClientAdapter = _StubAdapter(respond);
    return PlayTorrioStreamService(dio: dio);
  }

  group('resolveForServer', () {
    test('a 403 HTML error page yields no streams and does not throw', () async {
      final service = serviceWith((_) => html(403));

      final streams = await service.resolveForServer(
        server: 'miami',
        tmdbId: 278,
        title: 'The Shawshank Redemption',
        year: '1994',
        mediaType: 'movie',
        seed: 'seed-abc',
      );

      expect(streams, isEmpty);
    });

    test('a decoded playlist becomes one adaptive HLS stream', () async {
      final service = serviceWith((options) {
        if (options.uri.path.contains('/sources')) {
          // The real /sources call returns a plain-text blob for the decoder.
          return ResponseBody.fromString('encrypted-source-blob', 200,
              headers: {
                Headers.contentTypeHeader: ['text/plain'],
              });
        }
        // Decoder response: a playlist plus one progressive source and a
        // subtitle track.
        return ResponseBody.fromString(
          '{"result":{"playlist":"https://cdn.example/master.m3u8",'
          '"sources":[{"url":"https://cdn.example/720.mp4","quality":"720p"}],'
          '"subtitles":[{"url":"https://cdn.example/en.vtt","lang":"en"}],'
          '"thumbnail":"https://cdn.example/t.jpg"}}',
          200,
          headers: {
            Headers.contentTypeHeader: ['application/json'],
          },
        );
      });

      final streams = await service.resolveForServer(
        server: 'miami',
        tmdbId: 278,
        title: 'The Shawshank Redemption',
        year: '1994',
        mediaType: 'movie',
        seed: 'seed-abc',
      );

      expect(streams, isNotEmpty);
      expect(streams.first.url, contains('.m3u8'));
      expect(streams.first.server, 'Miami');
      expect(streams.first.quality, isNotEmpty);
      // The header set is what the CDN checks; losing it breaks playback.
      expect(streams.first.headers['Referer'], contains('videasy.to'));
      expect(streams.first.subtitles, isNotEmpty);
      expect(
        streams.map((s) => s.url),
        contains('https://cdn.example/720.mp4'),
      );
    });

    test('a decoder error page yields no streams', () async {
      final service = serviceWith((options) {
        if (options.uri.path.contains('/sources')) {
          return ResponseBody.fromString('blob', 200,
              headers: {
                Headers.contentTypeHeader: ['text/plain'],
              });
        }
        return html(502);
      });

      final streams = await service.resolveForServer(
        server: 'miami',
        tmdbId: 278,
        title: 'The Shawshank Redemption',
        year: '1994',
        mediaType: 'movie',
        seed: 'seed-abc',
      );

      expect(streams, isEmpty);
    });
  });

  group('resolve', () {
    test('a blocked seed endpoint returns no streams', () async {
      // Exactly what production hit: /seed answers 403 with HTML, so no seed is
      // obtained and the resolver must degrade quietly.
      final service = serviceWith((_) => html(403));

      final streams = await service.resolve(
        tmdbId: 278,
        title: 'The Shawshank Redemption',
        year: '1994',
        mediaType: 'movie',
      );

      expect(streams, isEmpty);
    });
  });
}
