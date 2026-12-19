import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/download/makima_client.dart';
import 'package:tmovies_flutter/data/download/makima_decryptor.dart';

class _FakeDecryptor extends MakimaDecryptor {
  _FakeDecryptor(this.plain);

  String plain;
  int calls = 0;

  @override
  Future<String> decrypt(Map<dynamic, dynamic> payload, String token) async {
    calls++;
    return plain;
  }
}

void main() {
  late HttpServer server;
  late MakimaClient client;
  late _FakeDecryptor decryptor;
  final payloadTokens = <String>[];
  var tokenCalls = 0;
  var failFirstPayload = false;
  var notFound = false;

  setUp(() async {
    payloadTokens.clear();
    tokenCalls = 0;
    failFirstPayload = false;
    notFound = false;
    decryptor = _FakeDecryptor(jsonEncode({
      'sources': [
        {'label': 'Premium HM', 'url': 'https://goodstream.cc/download/x'},
        {
          'label': 'The Odyssey-2026-1080p.mkv (10.90 GB)',
          'url': 'https://a.111477.xyz/movies/x.mkv',
        },
      ],
    }));

    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final path = request.uri.path;
      if (path == '/download-token') {
        tokenCalls++;
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'token': 'token-$tokenCalls',
          'exp': 1,
        }));
      } else if (path.startsWith('/download/')) {
        payloadTokens.add(request.headers.value('x-download-token') ?? '');
        if (notFound) {
          request.response.statusCode = 404;
          request.response.write('not found');
        } else if (failFirstPayload) {
          failFirstPayload = false;
          request.response.statusCode = 403;
          request.response.write('{"error":"invalid or expired download token"}');
        } else {
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode({
            'v': 1,
            'iv': '00',
            'tag': '00',
            'ct': '00',
          }));
        }
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });

    client = MakimaClient(
      baseUrl: 'http://127.0.0.1:${server.port}',
      siteUrl: 'https://www.1shows.org',
      decryptor: decryptor,
      dio: Dio(BaseOptions(validateStatus: (_) => true)),
    );
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('movie path sends a fresh token and parses the decrypted sources',
      () async {
    final sources = await client.list(tmdbId: 1368337, type: 'movie');

    expect(sources, hasLength(2));
    expect(sources.first.label, 'Premium HM');
    expect(payloadTokens, ['token-1']);
    expect(decryptor.calls, 1);
  });

  test('TV path uses /download/tv/{id}/{s}/{e}', () async {
    // The server records the path in the payload token list indirectly; use a
    // second server-side list for the path itself.
    final paths = <String>[];
    final tvServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    tvServer.listen((request) async {
      paths.add(request.uri.path);
      if (request.uri.path == '/download-token') {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({'token': 't', 'exp': 1}));
      } else {
        request.response.headers.contentType = ContentType.json;
        request.response.write(jsonEncode({
          'v': 1,
          'iv': '00',
          'tag': '00',
          'ct': '00',
        }));
      }
      await request.response.close();
    });
    final tvClient = MakimaClient(
      baseUrl: 'http://127.0.0.1:${tvServer.port}',
      decryptor: decryptor,
      dio: Dio(BaseOptions(validateStatus: (_) => true)),
    );

    await tvClient.list(tmdbId: 1399, type: 'tv', season: 1, episode: 2);
    expect(paths, contains('/download/tv/1399/1/2'));

    await tvServer.close(force: true);
  });

  test('retries once with a new token after a 403', () async {
    failFirstPayload = true;
    final sources = await client.list(tmdbId: 1, type: 'movie');

    expect(sources, hasLength(2));
    expect(tokenCalls, 2);
    expect(payloadTokens, ['token-1', 'token-2']);
  });

  test('a 404 is an empty list, not an error', () async {
    notFound = true;
    final empty = await client.list(tmdbId: 2, type: 'movie');
    expect(empty, isEmpty);
  });

  test('caches the decrypted list', () async {
    await client.list(tmdbId: 9, type: 'movie');
    await client.list(tmdbId: 9, type: 'movie');

    expect(tokenCalls, 1);
    expect(decryptor.calls, 1);
  });
}
