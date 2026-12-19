/// The 1shows download-source list.
///
/// The site's own flow is:
///
/// ```text
/// GET  https://api.viduki.net/download-token
///      -> {token, exp}
/// GET  https://api.viduki.net/download/movie/{tmdbId}
///      (or /download/tv/{tmdbId}/{season}/{episode})
///      header: x-download-token: <token>
///      -> {v, iv, tag, ct}
/// POST decrypt with makimaDL.wasm
///      -> {"sources":[{"label":...,"url":...}]}
/// ```
///
/// Tokens are short-lived and effectively single-use, so every payload request
/// fetches a fresh one. The decrypted list is cached for a few minutes.
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'makima_decryptor.dart';

class MakimaSource {
  const MakimaSource({required this.label, required this.url});

  final String label;
  final String url;
}

class MakimaException implements Exception {
  MakimaException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() =>
      'MakimaException($message${statusCode == null ? '' : ', $statusCode'})';
}

class MakimaClient {
  MakimaClient({
    Dio? dio,
    MakimaDecryptor? decryptor,
    this.baseUrl = 'https://api.viduki.net',
    this.siteUrl = 'https://www.1shows.org',
    this.cacheTtl = const Duration(minutes: 3),
  })  : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 25),
              validateStatus: (_) => true,
              followRedirects: true,
            )),
        _decryptor = decryptor ?? WebViewMakimaDecryptor(siteBaseUrl: siteUrl);

  final Dio _dio;
  final MakimaDecryptor _decryptor;
  final String baseUrl;
  final String siteUrl;
  final Duration cacheTtl;

  final Map<String, _ListCache> _cache = {};

  static const String userAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  Map<String, String> get _siteHeaders => {
        'User-Agent': userAgent,
        'Accept': 'application/json,text/plain,*/*',
        'Origin': siteUrl,
        'Referer': '$siteUrl/',
      };

  Future<List<MakimaSource>> list({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
  }) async {
    final key = '$type:$tmdbId:${season ?? ''}:${episode ?? ''}';
    final now = DateTime.now();
    final hit = _cache[key];
    if (hit != null && now.isBefore(hit.expiresAt)) {
      return hit.sources;
    }

    final sources = await _fetch(
      tmdbId: tmdbId,
      type: type,
      season: season,
      episode: episode,
    );
    if (sources.isNotEmpty) {
      _cache[key] = _ListCache(sources, now.add(cacheTtl));
    }
    return sources;
  }

  void invalidate() => _cache.clear();

  Future<List<MakimaSource>> _fetch({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
  }) async {
    final path = type == 'tv'
        ? '/download/tv/$tmdbId/${season ?? 1}/${episode ?? 1}'
        : '/download/movie/$tmdbId';

    MakimaException? last;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final token = await _token();
        final response = await _dio.get<Object?>(
          '$baseUrl$path',
          options: Options(
            responseType: ResponseType.json,
            headers: {..._siteHeaders, 'x-download-token': token},
          ),
        );
        final status = response.statusCode ?? 0;
        final body = response.data;

        if (status == 404) return const [];
        if (status == 403) {
          last = MakimaException('download token rejected', statusCode: 403);
          continue;
        }
        if (status != 200 || body is! Map) {
          last = MakimaException('download request failed', statusCode: status);
          continue;
        }
        if (body['error'] != null) {
          last = MakimaException(body['error'].toString(), statusCode: status);
          continue;
        }
        if (body['ct'] is! String) {
          throw MakimaException('unexpected download response shape');
        }

        final plain = await _decryptor.decrypt(body, token);
        return _parseSources(plain);
      } catch (e) {
        last = e is MakimaException
            ? e
            : MakimaException('source list failed: $e');
      }
    }
    throw last ?? MakimaException('source list failed');
  }

  Future<String> _token() async {
    final response = await _dio.get<Object?>(
      '$baseUrl/download-token',
      options: Options(
        responseType: ResponseType.json,
        headers: _siteHeaders,
      ),
    );
    final body = response.data;
    if (response.statusCode != 200 || body is! Map) {
      throw MakimaException(
        'token request failed',
        statusCode: response.statusCode,
      );
    }
    final token = body['token']?.toString() ?? '';
    if (token.isEmpty) {
      throw MakimaException('token missing from response');
    }
    return token;
  }

  List<MakimaSource> _parseSources(String plain) {
    final Object? decoded;
    try {
      decoded = jsonDecode(plain);
    } catch (e) {
      throw MakimaException('source list is not JSON: $e');
    }
    if (decoded is! Map) return const [];

    final raw = decoded['sources'];
    if (raw is! List) return const [];

    final out = <MakimaSource>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final label = entry['label']?.toString().trim() ?? '';
      final url = entry['url']?.toString().trim() ?? '';
      if (url.isEmpty || !url.startsWith('http')) continue;
      out.add(MakimaSource(label: label, url: url));
    }
    log('makima: ${out.length} source(s)');
    return out;
  }
}

class _ListCache {
  const _ListCache(this.sources, this.expiresAt);

  final List<MakimaSource> sources;
  final DateTime expiresAt;
}
