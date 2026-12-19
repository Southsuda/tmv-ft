import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/download/hosts/hubcloud_resolver.dart';

void main() {
  late HttpServer server;
  late HubCloudResolver resolver;
  late String base;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      if (request.uri.path == '/drive/abc') {
        request.response.headers.contentType = ContentType.html;
        request.response.write(
          '<a href="$base/hubcloud.php?host=hubcloud&amp;id=abc&amp;token=x">'
          'Download</a>',
        );
      } else if (request.uri.path == '/hubcloud.php') {
        request.response.headers.contentType = ContentType.html;
        request.response.write(
          '<a href="https://abc123.r2.cloudflarestorage.com/hub/file.mkv'
          '?X-Amz-Signature=deadbeef&amp;response-content-disposition='
          'attachment%3B%20filename%3D%22movie.mkv%22">Download</a>',
        );
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    resolver = HubCloudResolver(
      dio: Dio(BaseOptions(validateStatus: (_) => true)),
    );
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('follows the hop page and extracts the signed R2 URL', () async {
    final resolved = await resolver.resolve(Uri.parse('$base/drive/abc'));

    expect(resolved, isNotNull);
    expect(resolved!.provider, 'hubcloud');
    expect(resolved.url, contains('r2.cloudflarestorage.com'));
    expect(resolved.url, contains('&response-content-disposition='));
    expect(resolved.url, isNot(contains('&amp;')));
    expect(resolved.fileName, 'movie.mkv');
  });

  test('matches only hubcloud hosts', () {
    expect(resolver.matches(Uri.parse('https://hubcloud.pw/drive/abc')), isTrue);
    expect(resolver.matches(Uri.parse('https://example.com/x')), isFalse);
  });
}
