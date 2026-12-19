import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/download/vidvault_client.dart';

const _convertedPage = '''
<div class="quality-item" id="item-360p">
<button type="button" class="download-btn" onclick="showToast(); window.location.href='https://cvt.example.workers.dev/d/aaa.mkv'">
    <span>Download 360p</span><small>(227.11 MB)</small>
</button>
<p class="info-text">Already converted, download starts instantly</p></div>
<div class="quality-item" id="item-720p">
<button type="button" class="download-btn" onclick="showToast(); window.location.href='https://cvt.example.workers.dev/d/bbb.mkv'">
    <span>Download 720p</span><small>(385.82 MB)</small>
</button>
<p class="info-text">Already converted, download starts instantly</p></div>
<div class="quality-item" id="item-1080p">
<button type="button" onclick="startConversion('movie', 1, null, null, '1080p', this)">
    <span>Download 1080p</span>
</button>
<p class="info-text">Tap to convert</p></div>
''';

void main() {
  group('VidVaultClient.parsePageQualities', () {
    test('keeps converted blocks, extracts size and URL, hides conversion', () {
      final qualities = VidVaultClient.parsePageQualities(_convertedPage);

      expect(qualities.map((q) => q.quality), ['360p', '720p']);
      expect(qualities[0].sizeLabel, '227.11 MB');
      expect(qualities[1].sizeLabel, '385.82 MB');
      expect(
        qualities[0].url,
        'https://cvt.example.workers.dev/d/aaa.mkv',
      );
      expect(qualities.any((q) => q.quality == '1080p'), isFalse);
    });

    test('returns empty when no block is converted', () {
      final html = '''
<div class="quality-item" id="item-360p">
<button type="button" onclick="startConversion('movie', 1)">Download</button>
</div>''';
      expect(VidVaultClient.parsePageQualities(html), isEmpty);
    });
  });

  group('VidVaultClient network', () {
    late HttpServer server;
    late VidVaultClient client;
    final requests = <HttpRequest>[];

    setUp(() async {
      requests.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requests.add(request);
        final path = request.uri.path;
        if (path == '/movie/1') {
          request.response.headers.contentType = ContentType.html;
          request.response.write(_convertedPage);
        } else if (path == '/download-link/movie/1/1080p') {
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode({
            'url': 'https://cvt.example.workers.dev/d/fresh.mkv?sig=1',
          }));
        } else if (path == '/tv/2/3/4') {
          request.response.write('');
        } else {
          request.response.statusCode = 404;
          request.response.write('{"error":"missing"}');
        }
        await request.response.close();
      });
      client = VidVaultClient(
        baseUrl: 'http://127.0.0.1:${server.port}',
        dio: Dio(BaseOptions(validateStatus: (_) => true)),
        retries: 2,
        retryDelay: Duration.zero,
      );
    });

    tearDown(() async {
      await server.close(force: true);
    });

    test('lists qualities from the page with sizes', () async {
      final qualities = await client.listQualities(tmdbId: 1, type: 'movie');
      expect(qualities.map((q) => q.quality), ['360p', '720p']);
      expect(qualities.first.sizeLabel, '227.11 MB');
    });

    test('resolves a fresh URL and cleans the query string', () async {
      final url = await client.resolveDownloadUrl(
        tmdbId: 1,
        type: 'movie',
        quality: '1080p',
      );
      expect(
        url.toString(),
        'https://cvt.example.workers.dev/d/fresh.mkv',
      );
    });

    test('throws on a missing quality (404)', () async {
      await expectLater(
        client.resolveDownloadUrl(
          tmdbId: 1,
          type: 'movie',
          quality: '2160p',
        ),
        throwsA(isA<VidVaultException>()),
      );
      // 404 is deterministic: one request, no retry storm.
      expect(
        requests.where((r) => r.uri.path.endsWith('/2160p')).length,
        1,
      );
    });

    test('falls back to probing when the page has no converted blocks',
        () async {
      final fallbackServer =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fallbackServer.listen((request) async {
        if (request.uri.path == '/download-link/movie/1/720p') {
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode({
            'url': 'https://cvt.example.workers.dev/d/only720.mkv',
          }));
        } else {
          request.response.statusCode = 404;
        }
        await request.response.close();
      });
      final fallbackClient = VidVaultClient(
        baseUrl: 'http://127.0.0.1:${fallbackServer.port}',
        dio: Dio(BaseOptions(validateStatus: (_) => true)),
        retries: 1,
        retryDelay: Duration.zero,
      );
      final qualities =
          await fallbackClient.listQualities(tmdbId: 1, type: 'movie');
      expect(qualities.map((q) => q.quality), ['720p']);
      expect(qualities.single.sizeLabel, isNull);
      await fallbackServer.close(force: true);
    });
  });
}
