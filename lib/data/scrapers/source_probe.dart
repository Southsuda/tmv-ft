/// Liveness probe for scraped sources.
///
/// A provider that answered with a URL has not promised that URL still plays:
/// Rive's upstreams hand out links that expire, and a dead host should not sit
/// in the server selector pretending to be a choice. Before a scraped row is
/// offered, [SourceProbe] asks the CDN directly.
library;

import 'dart:async';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'stream_scraper.dart';

/// Pure decision, kept out of the request so it can be tested.
///
/// 2xx/3xx is live. 4xx/5xx is dead — including 403, which for these sources
/// means a missing referer or an expired token rather than "try again later".
bool isLiveStatus(int status) => status >= 200 && status < 400;

class SourceProbe {
  SourceProbe({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 3),
              receiveTimeout: const Duration(seconds: 4),
              sendTimeout: const Duration(seconds: 3),
              // Read the status instead of throwing: a 403 is an answer.
              validateStatus: (_) => true,
              headers: const {
                'User-Agent': 'Mozilla/5.0 (Linux; Android 14; Pixel 8) '
                    'AppleWebKit/537.36 (KHTML, like Gecko) '
                    'Chrome/131.0.0.0 Mobile Safari/537.36',
              },
            ));

  final Dio _dio;

  Future<bool> isLive(ScrapedSource source) async {
    final headers = <String, dynamic>{...?source.headers};

    // HEAD is free; some CDNs refuse it, so fall through to a one-byte GET.
    try {
      final res = await _dio.head<void>(
        source.url,
        options: Options(headers: headers),
      );
      final status = res.statusCode ?? 0;
      if (status != 405 && status != 501 && status != 0) {
        if (!isLiveStatus(status)) {
          log('probe: ${source.provider} → $status');
        }
        return isLiveStatus(status);
      }
    } catch (_) {
      // Fall through.
    }

    try {
      final res = await _dio.get<ResponseBody>(
        source.url,
        options: Options(
          headers: {...headers, 'Range': 'bytes=0-1'},
          responseType: ResponseType.stream,
        ),
      );
      final status = res.statusCode ?? 0;
      // Drain a byte so the socket is not left open.
      unawaited(res.data?.stream.drain<void>() ?? Future<void>.value());
      if (!isLiveStatus(status)) log('probe: ${source.provider} → $status');
      return isLiveStatus(status);
    } catch (e) {
      log('probe: ${source.provider} unreachable: $e');
      return false;
    }
  }

  /// Keeps the first live source per provider, in the order given (best first).
  /// A provider with nothing alive disappears from the result entirely.
  Future<Map<String, ScrapedSource>> firstLivePerProvider(
    Map<String, List<ScrapedSource>> pool, {
    int attemptsPerProvider = 3,
  }) async {
    final results = await Future.wait(pool.entries.map((entry) async {
      for (final source in entry.value.take(attemptsPerProvider)) {
        if (await isLive(source)) return MapEntry(entry.key, source);
      }
      return null;
    }));

    return {
      for (final entry in results)
        if (entry != null) entry.key: entry.value,
    };
  }
}
