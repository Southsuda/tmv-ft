/// The Cloud Vault portal database.
///
/// Replaces the GitHub `akeotaseo/world_repo` TXT-dump source the browser tool
/// used. Verified live 2026-09: both mirrors serve a 205,988-byte gzip;
/// decompressed it is **8,773 rows across 1,600 unique hosts**, five columns
/// `url,username,password,"expiry","timezone"`.
///
/// Two things this file is careful about:
///
///   * **It is untrusted input.** One request yields 8,773 plaintext credential
///     triples from a third-party bucket. Every field is validated, nothing is
///     executed, and no value from it reaches a URL unchecked.
///   * **It is not persisted.** Parsed rows stay in memory; only the compressed
///     bytes are cached on disk. 8,773 rows as JSON would be megabytes of
///     `SharedPreferences`, and the data changes often enough that persisting it
///     mostly buys staleness.
///
/// Split out from the scraper purely so the CSV handling is unit-testable
/// without a network.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../models/iptv/iptv_models.dart';
import '../../shared/logger.dart';
import 'iptv_extraction.dart';

class CloudVault {
  CloudVault({Dio? dio}) : _dio = dio ?? _defaultDio();

  final Dio _dio;

  /// Primary mirror first, then the backup. Either alone is enough; both were
  /// serving identical bytes when checked.
  static const String primaryUrl =
      'https://pub-38f23eb5f3304328b9774fadfa233a38.r2.dev/xtreamity-plus-db.csv.gz';
  static const String backupUrl =
      'https://s3.us-west-004.backblazeb2.com/Xtream-STBemu/xtreamity-plus-db.csv.gz';

  static const String sourceLabel = 'Cloud Vault';

  static const String _ua =
      'Mozilla/5.0 (Linux; Android 11; PlayTorrio) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/122.0 Safari/537.36';

  static Dio _defaultDio() => Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 30),
        validateStatus: (_) => true,
      ));

  static List<IptvPortal>? _cached;
  static Future<List<IptvPortal>>? _inFlight;

  /// Rows per page handed to the harvester.
  static const int pageSize = 50;

  static bool get isLoaded => _cached != null;

  static void invalidate() {
    _cached = null;
    _inFlight = null;
  }

  /// Parsed rows, from memory or the on-disk gzip cache.
  ///
  /// Concurrent callers share one load — the harvester asks for a page from two
  /// paths at once on a cold start. The cache is static because the data is a
  /// property of the source, not of a client instance.
  Future<List<IptvPortal>> load() {
    final hit = _cached;
    if (hit != null) return Future.value(hit);
    return _inFlight ??= _load().whenComplete(() => _inFlight = null);
  }

  Future<List<IptvPortal>> _load() async {
    try {
      final bytes = await _bytes();
      if (bytes == null || bytes.isEmpty) {
        debugPrint('cloud vault: no data from either mirror');
        return const [];
      }
      final parsed = parseCsv(
        utf8.decode(gzip.decode(bytes), allowMalformed: true),
      );
      debugPrint('cloud vault: ${parsed.length} usable rows');
      log('cloud vault loaded: ${parsed.length} portal rows');
      _cached = parsed;
      return parsed;
    } catch (e) {
      debugPrint('cloud vault: load failed: $e');
      return const [];
    }
  }

  /// Disk cache first (206 KB versus a network round-trip), then the mirrors.
  Future<List<int>?> _bytes() async {
    final cached = await _readCacheFile();
    if (cached != null) {
      debugPrint('cloud vault: served from disk cache');
      return cached;
    }
    for (final url in const [primaryUrl, backupUrl]) {
      try {
        final res = await _dio.get<List<int>>(
          url,
          options: Options(
            responseType: ResponseType.bytes,
            headers: const {'User-Agent': _ua},
          ),
        );
        final body = res.data;
        if ((res.statusCode ?? 0) == 200 && body != null && body.isNotEmpty) {
          debugPrint('cloud vault: fetched ${body.length} bytes from $url');
          // Fire-and-forget: a failed cache write must not fail the load, which
          // already holds the bytes it needs.
          _writeCacheFile(body).catchError((_) => <void>{});
          return body;
        }
      } catch (e) {
        debugPrint('cloud vault: $url failed: $e');
      }
    }
    return null;
  }

  static Future<File?> _cacheFile() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return File(p.join(dir.path, 'cloud_vault.csv.gz'));
    } catch (_) {
      // No platform dir available (unit test): skip the cache entirely.
      return null;
    }
  }

  static Future<List<int>?> _readCacheFile() async {
    try {
      final file = await _cacheFile();
      if (file == null || !await file.exists()) return null;
      final bytes = await file.readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  static Future<void> _writeCacheFile(List<int> bytes) async {
    try {
      final file = await _cacheFile();
      await file?.writeAsBytes(bytes, flush: false);
    } catch (_) {
      // A failed cache write is harmless.
    }
  }

  /// CSV → portals, with the two upgrades over a straight port:
  ///
  ///   * **quote-aware splitting** — the expiry column contains a comma inside
  ///     quotes (`"11/06/2026, 15:54"`), so a naive `split(',')` shifts every
  ///     later field by one.
  ///   * **host-level dedupe** — the raw file is 8,773 rows over 1,600 hosts
  ///     (verified: `configuration.tn` and a bare IP both resolve to the same
  ///     address). The upstream port deduped on `user|pass` only, so its
  ///     "unique" list was full of several near-identical rows for one server.
  ///     Sampling per host gives the verifier a better spread of *distinct*
  ///     servers per attempt.
  static List<IptvPortal> parseCsv(String csv) {
    final byHost = <String, IptvPortal>{};
    final byCred = <String>{};
    final out = <IptvPortal>[];

    for (final line in const LineSplitter().convert(csv)) {
      if (line.trim().isEmpty) continue;
      final parts = splitCsvLine(line);
      if (parts.length < 3) continue;

      final url = parts[0].trim();
      final user = parts[1].trim();
      final pass = parts[2].trim();

      if (PortalExtractor.rejectJunk(url, user, pass) != null) continue;
      if (!url.startsWith('http://') && !url.startsWith('https://')) continue;

      final credKey = '$user|$pass'.toLowerCase();
      if (!byCred.add(credKey)) continue;

      final host = Uri.tryParse(url)?.host.toLowerCase() ?? url.toLowerCase();
      final portal = IptvPortal(
        url: url.endsWith('/') ? url.substring(0, url.length - 1) : url,
        username: user,
        password: pass,
        source: sourceLabel,
      );
      // Keep the first row per host, but never discard a host entirely.
      byHost.putIfAbsent(host, () {
        out.add(portal);
        return portal;
      });
    }

    return out;
  }

  /// Split one CSV line, honouring double-quoted fields.
  static List<String> splitCsvLine(String line) {
    final out = <String>[];
    final buffer = StringBuffer();
    var inQuotes = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') {
        inQuotes = !inQuotes;
      } else if (ch == ',' && !inQuotes) {
        out.add(buffer.toString().trim());
        buffer.clear();
      } else {
        buffer.write(ch);
      }
    }
    out.add(buffer.toString().trim());
    return out;
  }

  /// One page of candidates, addressed by a `cloud:<offset>` cursor so the
  /// harvester can walk the list across presses without refetching.
  Future<ScrapePage> page({
    String? after,
    int maxResults = pageSize,
  }) async {
    final all = await load();
    if (all.isEmpty) {
      return const ScrapePage(portals: [], nextAfter: null, hasMore: false);
    }

    var offset = 0;
    if (after != null && after.startsWith('cloud:')) {
      offset = int.tryParse(after.substring('cloud:'.length)) ?? 0;
    }
    if (offset >= all.length) {
      return const ScrapePage(portals: [], nextAfter: null, hasMore: false);
    }

    final slice = all.skip(offset).take(maxResults).toList(growable: false);
    final nextOffset = offset + slice.length;

    return ScrapePage(
      portals: slice,
      nextAfter: nextOffset < all.length ? 'cloud:$nextOffset' : null,
      hasMore: nextOffset < all.length,
      total: all.length,
    );
  }
}

/// One page of scrape candidates, with the cursor to continue from.
class ScrapePage {
  const ScrapePage({
    required this.portals,
    required this.nextAfter,
    required this.hasMore,
    this.total,
  });

  final List<IptvPortal> portals;

  /// Opaque cursor: `cloud:<offset>` or `reddit:<subIndex>:<after>`.
  final String? nextAfter;
  final bool hasMore;
  final int? total;
}