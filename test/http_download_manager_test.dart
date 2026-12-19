import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/data/download/vidvault_client.dart';
import 'package:tmovies_flutter/data/models/download_item.dart';
import 'package:tmovies_flutter/services/download_service.dart';
import 'package:tmovies_flutter/services/http_download_manager.dart';

class _FakeVidVaultClient extends VidVaultClient {
  _FakeVidVaultClient(this.url);

  final String url;

  @override
  Map<String, String> get mediaHeaders => {
    'User-Agent': 'test-agent',
    'Referer': 'https://vidvault.to/',
  };

  @override
  Future<Uri> resolveDownloadUrl({
    required int tmdbId,
    required String type,
    required String quality,
    int? season,
    int? episode,
  }) async => Uri.parse(url);
}

class _MkvServer {
  _MkvServer(
    this.body, {
    this.totalOverride,
    this.forcePartial = false,
    this.rateLimitOnce = false,
  });

  final Uint8List body;
  final int? totalOverride;
  final bool forcePartial;
  final bool rateLimitOnce;

  late HttpServer _server;
  int requests = 0;
  final List<String> referers = [];
  final List<String> ranges = [];
  final List<String> ifRanges = [];

  int get total => totalOverride ?? body.length;
  String get base => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((request) async {
      requests++;
      referers.add(request.headers.value('referer') ?? '');
      ifRanges.add(request.headers.value('if-range') ?? '');

      final range = request.headers.value('range');
      ranges.add(range ?? '');

      if (rateLimitOnce && requests == 1) {
        request.response.statusCode = HttpStatus.tooManyRequests;
        request.response.headers.set('retry-after', '1');
        await request.response.close();
        return;
      }

      var start = 0;
      var status = HttpStatus.ok;
      if (range != null || forcePartial) {
        if (range != null) {
          final match = RegExp(r'bytes=(\d+)-').firstMatch(range);
          start = int.tryParse(match?.group(1) ?? '') ?? 0;
        }
        status = HttpStatus.partialContent;
      }

      final slice = body.sublist(start);
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType('video', 'x-matroska');
      request.response.headers.set(
        'etag',
        '"deadbeef-${total.toRadixString(16)}"',
      );
      request.response.headers.set('accept-ranges', 'bytes');
      if (status == HttpStatus.partialContent) {
        request.response.headers.set(
          'content-range',
          'bytes $start-${body.length - 1}/$total',
        );
      }
      request.response.contentLength = slice.length;
      request.response.add(slice);
      await request.response.close();
    });
  }

  Future<void> close() => _server.close(force: true);
}

Uint8List _mkvBody({int length = 48 * 1024, bool magic = true}) {
  final body = Uint8List(length);
  if (magic) {
    body[0] = 0x1A;
    body[1] = 0x45;
    body[2] = 0xDF;
    body[3] = 0xA3;
    final docType = ascii.encode('matroska');
    body.setRange(32, 32 + docType.length, docType);
  }
  for (var i = 40; i < length; i++) {
    body[i] = (i * 31) % 251;
  }
  return body;
}

Uint8List _mp4Body({int length = 48 * 1024}) {
  final body = Uint8List(length);
  final ftyp = ascii.encode('ftypisom');
  body.setRange(4, 4 + ftyp.length, ftyp);
  for (var i = 20; i < length; i++) {
    body[i] = (i * 17) % 251;
  }
  return body;
}

DownloadedItem _item(
  String id, {
  String status = 'queued',
  int totalBytes = 0,
  int downloadedBytes = 0,
  String? sourceUrl,
  String? etag,
}) => DownloadedItem(
  id: id,
  tmdbId: 1,
  mediaType: 'movie',
  title: 'Test Movie',
  downloadedAt: 1,
  quality: '1080p',
  sourceProvider: 'vidvault',
  status: status,
  totalBytes: totalBytes,
  downloadedBytes: downloadedBytes,
  sourceUrl: sourceUrl,
  etag: etag,
);

Future<DownloadedItem> _waitFor(
  DownloadService service,
  String id,
  String status, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < timeout) {
    for (final item in service.currentDownloads) {
      if (item.id == id && item.status == status) return item;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  final last = service.currentDownloads.where((e) => e.id == id).toList();
  fail('timed out waiting for $id to reach $status; last=$last');
}

void main() {
  // No TestWidgetsFlutterBinding: it installs an HttpClient override that
  // answers every request with 400, which would make the local range server
  // unreachable. Plain `test` runs with the real dart:io client.
  late DownloadService service;
  late Directory temp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    service = await DownloadService.create();
    temp = await Directory.systemTemp.createTemp('tmv_http_download_');
  });

  tearDown(() async {
    service.dispose();
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  HttpDownloadManager manager(VidVaultClient client) => HttpDownloadManager(
    downloadService: service,
    client: client,
    dio: Dio(BaseOptions(validateStatus: (_) => true)),
    directoryProvider: () async => temp,
    maxConcurrent: 1,
  );

  test('downloads, verifies and completes a valid MKV', () async {
    final body = _mkvBody();
    final server = _MkvServer(body);
    await server.start();
    final client = _FakeVidVaultClient('${server.base}/d/test.mkv');
    final http = manager(client);

    await service.addDownload(_item('movie_1'));
    await http.startDownload(service.currentDownloads.single, quality: '1080p');

    final done = await _waitFor(service, 'movie_1', 'completed');
    expect(done.integrity, 'ok');
    expect(done.totalBytes, body.length);
    expect(done.localFilePath, isNotNull);

    final file = File(done.localFilePath!);
    expect(await file.length(), body.length);
    expect(await file.readAsBytes(), body);
    expect(server.referers, contains('https://vidvault.to/'));

    http.dispose();
    await server.close();
  });

  test('marks a size mismatch as failed and deletes the file', () async {
    final body = _mkvBody();
    final server = _MkvServer(
      body,
      totalOverride: body.length + 128,
      forcePartial: true,
    );
    await server.start();
    final http = manager(_FakeVidVaultClient('${server.base}/d/test.mkv'));

    await service.addDownload(_item('movie_1'));
    await http.startDownload(service.currentDownloads.single, quality: '1080p');

    final failed = await _waitFor(service, 'movie_1', 'error');
    expect(failed.integrity, 'failed');
    expect(failed.errorMessage, contains('Integrity'));

    final target = File('${temp.path}/movie_1.mkv');
    expect(await target.exists(), isFalse);
    expect(await File('${temp.path}/movie_1.mkv.part').exists(), isFalse);

    http.dispose();
    await server.close();
  });

  test('rejects a non-Matroska payload', () async {
    final body = _mkvBody(magic: false);
    final server = _MkvServer(body);
    await server.start();
    final http = manager(_FakeVidVaultClient('${server.base}/d/test.mkv'));

    await service.addDownload(_item('movie_1'));
    await http.startDownload(service.currentDownloads.single, quality: '1080p');

    final failed = await _waitFor(service, 'movie_1', 'error');
    expect(failed.integrity, 'failed');
    expect(failed.errorMessage, contains('Integrity'));

    http.dispose();
    await server.close();
  });

  test('accepts an MP4 release and names it .mp4', () async {
    final body = _mp4Body();
    final server = _MkvServer(body);
    await server.start();
    final http = manager(_FakeVidVaultClient('${server.base}/d/test.mp4'));

    await service.addDownload(_item('movie_1'));
    await http.startDownload(service.currentDownloads.single, quality: '1080p');

    final done = await _waitFor(service, 'movie_1', 'completed');
    expect(done.integrity, 'ok');
    expect(done.localFilePath, endsWith('movie_1.mp4'));
    expect(await File('${temp.path}/movie_1.mkv').exists(), isFalse);
    expect(await File(done.localFilePath!).readAsBytes(), body);

    http.dispose();
    await server.close();
  });

  test(
    'retries a 429 from the pool and completes from the refreshed URL',
    () async {
      final body = _mkvBody();
      final server = _MkvServer(body, rateLimitOnce: true);
      await server.start();
      final http = HttpDownloadManager(
        downloadService: service,
        client: _FakeVidVaultClient('${server.base}/d/test.mkv'),
        dio: Dio(BaseOptions(validateStatus: (_) => true)),
        directoryProvider: () async => temp,
        maxConcurrent: 1,
        reResolve: (item) async => '${server.base}/d/refreshed.mkv',
      );

      await service.addDownload(_item('movie_1'));
      await http.startDownload(
        service.currentDownloads.single,
        quality: '1080p',
      );

      final done = await _waitFor(
        service,
        'movie_1',
        'completed',
        timeout: const Duration(seconds: 15),
      );
      expect(done.integrity, 'ok');
      expect(done.sourceUrl, contains('/d/refreshed.mkv'));
      expect(server.requests, 2, reason: '429 then the refreshed request');

      http.dispose();
      await server.close();
    },
  );

  test('resumes from .part with Range and If-Range', () async {
    final body = _mkvBody();
    final half = body.length ~/ 2;
    final etag = '"deadbeef-${body.length.toRadixString(16)}"';
    final part = File('${temp.path}/movie_1.mkv.part');
    await part.writeAsBytes(body.sublist(0, half));

    final server = _MkvServer(body);
    await server.start();
    final http = manager(_FakeVidVaultClient('${server.base}/d/test.mkv'));

    final item = _item(
      'movie_1',
      status: 'paused',
      totalBytes: body.length,
      downloadedBytes: half,
      sourceUrl: '${server.base}/d/test.mkv',
      etag: etag,
    );
    await service.addDownload(item);
    await http.resumeDownload('movie_1');

    final done = await _waitFor(service, 'movie_1', 'completed');
    expect(done.integrity, 'ok');
    expect(server.ranges, contains('bytes=$half-'));
    expect(server.ifRanges, contains(etag));
    expect(await File(done.localFilePath!).readAsBytes(), body);

    http.dispose();
    await server.close();
  });

  group('verifyFile helpers', () {
    test('parse nginx etag size', () {
      expect(
        HttpDownloadManager.expectedSizeFromEtag('"6af07047-e31d222"'),
        0xe31d222,
      );
      expect(HttpDownloadManager.expectedSizeFromEtag('W/"abc-10"'), isNull);
      expect(HttpDownloadManager.expectedSizeFromEtag(null), isNull);
    });

    test('detect Matroska magic', () {
      expect(
        HttpDownloadManager.hasMkvMagic(_mkvBody(length: 256).sublist(0, 256)),
        isTrue,
      );
      expect(HttpDownloadManager.hasMkvMagic(Uint8List(64)), isFalse);
    });

    test('detect MP4 magic', () {
      expect(HttpDownloadManager.hasMp4Magic(_mp4Body(length: 64)), isTrue);
      expect(HttpDownloadManager.hasMp4Magic(_mkvBody(length: 64)), isFalse);
    });

    test('rejects an HTML error page with a precise reason', () async {
      final file = File('${temp.path}/page.mkv');
      await file.writeAsString(
        '<!DOCTYPE html><html><body>Cloudflare</body></html>',
      );
      final check = await HttpDownloadManager.verifyFile(file);
      expect(check.ok, isFalse);
      expect(check.reason, contains('error page'));
    });
  });
}
