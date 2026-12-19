import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/download/hosts/filesdl_resolver.dart';

void main() {
  late HttpServer server;
  late FilesDlCloudResolver resolver;
  late String base;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((request) async {
      if (request.uri.path == '/cloud/abc') {
        request.response.headers.contentType = ContentType.html;
        request.response.write(
          "<a href='https://pub-1234.r2.dev/file.mkv?x=1&amp;y=2' "
          "class='button2'>Cloud Direct</a>",
        );
      } else {
        request.response.statusCode = 404;
      }
      await request.response.close();
    });
    resolver = FilesDlCloudResolver(
      dio: Dio(BaseOptions(validateStatus: (_) => true)),
    );
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('extracts the public R2 URL', () async {
    final resolved = await resolver.resolve(Uri.parse('$base/cloud/abc'));

    expect(resolved, isNotNull);
    expect(resolved!.provider, 'filesdl');
    expect(resolved.url, 'https://pub-1234.r2.dev/file.mkv?x=1&y=2');
  });

  test('matches only /cloud/ filesdl pages', () {
    expect(
      resolver.matches(Uri.parse('https://new1.filesdl.in/cloud/abc')),
      isTrue,
    );
    expect(
      resolver.matches(Uri.parse('https://new1.filesdl.in/drive/abc')),
      isFalse,
    );
    expect(resolver.matches(Uri.parse('https://example.com/cloud/abc')),
        isFalse);
  });
}
