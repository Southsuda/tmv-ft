/// MeowTV — a stream ticket, then one JSON answer per server, decrypted by
/// enc-dec.app.
///
/// ```text
/// POST https://api.meowtv.ru/streams/ticket → {"ticket":…}
/// GET https://api.meowtv.ru/streams/movie/{tmdb}?s={server}
/// GET https://api.meowtv.ru/streams/tv/{tmdb}/{s}/{e}?s={server}
///     headers: X-Stream-Ticket
///     → encrypted answer
/// POST https://enc-dec.app/api/dec-meowtv {"data":…} → {"status":200,…}
/// ```
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class MeowtvScraper implements StreamScraper {
  MeowtvScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://api.meowtv.ru';
  static const _decApi = 'https://enc-dec.app/api';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36';

  static const _servers = [
    ('acme', 'Acme', false),
    ('dcloud', 'Dcloud', false),
    ('tik', 'TCloud', false),
    ('ipcloud', 'IPcloud', false),
    ('turkce', 'Türkçe', true),
    ('hindi', 'Hindi', false),
    ('english', 'English', false),
  ];

  @override
  String get id => 'meowtv';

  @override
  String get label => 'MeowTV';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final headers = {
        'User-Agent': _ua,
        'Origin': 'https://meowtv.ru',
        'Referer': 'https://meowtv.ru/',
        'Accept': 'application/json, text/plain, */*',
      };
      // The ticket is single-use: the API answers
      // `410 {"error":"Ticket already used"}` for a second call. Asking once
      // and then querying every server in parallel (as this used to) meant only
      // one server could ever answer, so each server now gets its own ticket.
      Future<String?> newTicket() async {
        final res =
            await postText(_dio, '$_base/streams/ticket', headers: headers);
        if (res == null || res.status >= 300) return null;
        final t = dig(_tryJson(res.body), ['ticket']);
        return truthy(t) ? '$t' : null;
      }
      final responses = await Future.wait([
        for (final (id, label, movieOnly) in _servers)
          if (!request.isTv || !movieOnly)
            () async {
              try {
                final ticket = await newTicket();
                if (ticket == null) return null;
                final rh = {...headers, 'X-Stream-Ticket': ticket};
                final url = request.isTv
                    ? '$_base/streams/tv/${request.tmdbId}/'
                        '${request.season ?? 1}/${request.episode ?? 1}?s=$id'
                    : '$_base/streams/movie/${request.tmdbId}?s=$id';
                final res = await getRaw(_dio, url, headers: rh);
                if (res == null || res.status >= 300 || res.body.isEmpty) {
                  return null;
                }
                final dec = await postJson(
                  _dio,
                  '$_decApi/dec-meowtv',
                  body: {'data': _tryJson(res.body)},
                  headers: const {'Content-Type': 'application/json'},
                );
                if (dec == null || dec['status'] != 200) return null;
                return (label, dec['result']);
              } catch (_) {
                return null;
              }
            }(),
      ]);
      final out = <ScrapedSource>[];
      final seen = <String>{};
      for (final r in responses) {
        if (r == null) continue;
        for (final item in parseMeowtvResult(r.$2)) {
          if (!seen.add(item.url)) continue;
          out.add(ScrapedSource(
            provider: 'MeowTV · ${r.$1}',
            title: item.quality,
            url: item.url,
            headers: const {
              'Referer': 'https://meowtv.ru/',
              'Origin': 'https://meowtv.ru',
              'User-Agent': _ua,
            },
          ));
        }
      }
      return out;
    } catch (e) {
      log('scraper meowtv: $e');
      return const [];
    }
  }
}

dynamic _tryJson(String body) {
  try {
    return jsonDecode(body);
  } catch (_) {
    return null;
  }
}

/// One playable stream out of a decrypted MeowTV answer.
class MeowtvStream {
  const MeowtvStream({required this.url, required this.quality});

  final String url;
  final String quality;
}

String _quality(dynamic v) {
  if (!truthy(v)) return 'Auto';
  return '$v'.trim();
}

/// The decrypted `result` shapes: a bare URL, `{url,quality,type}`, a
/// `sources` list, or a `stream` object/string.
List<MeowtvStream> parseMeowtvResult(dynamic r) {
  if (r is String && r.startsWith('http')) {
    return [MeowtvStream(url: r, quality: 'Auto')];
  }
  if (r is! Map) return const [];
  final direct = dig(r, ['url']);
  if (direct is String && direct.startsWith('http')) {
    return [MeowtvStream(url: direct, quality: _quality(r['quality']))];
  }
  final out = <MeowtvStream>[];
  final sources = r['sources'];
  if (sources is List) {
    for (final s in sources) {
      if (s is! Map) continue;
      final u = dig(s, ['url']);
      if (u is String && u.isNotEmpty) {
        out.add(MeowtvStream(url: u, quality: _quality(s['quality'])));
      }
    }
    return out;
  }
  final stream = r['stream'];
  if (truthy(stream)) {
    final u = stream is String ? stream : dig(stream, ['url']);
    if (u is String && u.isNotEmpty) {
      return [
        MeowtvStream(
            url: u,
            quality: _quality(stream is Map ? stream['quality'] : null))
      ];
    }
  }
  return out;
}
