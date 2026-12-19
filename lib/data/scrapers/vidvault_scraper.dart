/// VidVault — ready download links off the watch page.
///
/// ```text
/// GET https://vidvault.to/movie/{tmdb}  (or /tv/{tmdb}/{s}/{e})
///     → page with quality-item divs carrying a download link each
/// GET https://vidvault.to/download-link/{movie|tv}/{tmdb}[/{s}/{e}]/{quality}
///     → {"url":…}  (cleaned to a .mkv/.mp4 file URL)
/// ```
///
/// Only converted qualities are listed — starting a conversion job would stall
/// past the registry budget and write server-side side effects, so qualities
/// without a `download-link` answer are skipped, not converted.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class VidvaultScraper implements StreamScraper {
  VidvaultScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://vidvault.to';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  static const _headers = {
    'User-Agent': _ua,
    'Accept':
        'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Referer': '$_base/',
  };

  static const _playbackHeaders = {
    'User-Agent': _ua,
    'Referer': '$_base/',
  };

  /// Qualities tried when the page names none.
  static const fallbackQualities = ['1080p', '720p', '360p'];

  @override
  String get id => 'vidvault';

  @override
  String get label => 'VidVault';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final page = await getRaw(
        _dio,
        request.isTv
            ? '$_base/tv/${request.tmdbId}/${request.season ?? 1}/'
                '${request.episode ?? 1}'
            : '$_base/movie/${request.tmdbId}',
        headers: _headers,
        timeout: const Duration(seconds: 10),
      );
      if (page == null || page.status >= 300 || page.body.isEmpty) {
        return const [];
      }
      // Candidate (download URL, quality): page links first, quality probes
      // after — probes only run for qualities the page names or the fallback
      // ladder when the page names none.
      final candidates = parseVidvaultPage(page.body);
      final qualities = candidates.isNotEmpty
          ? [for (final c in candidates) c.quality]
          : fallbackQualities;
      final unique = <String>[];
      for (final q in qualities) {
        if (!unique.contains(q)) unique.add(q);
      }
      final out = <ScrapedSource>[];
      final seen = <String>{};
      await Future.wait(unique.map((quality) async {
        final url = await _downloadLink(request, quality);
        if (url != null && seen.add(url)) {
          out.add(ScrapedSource(
            provider: 'VidVault · ${quality.toUpperCase()}',
            title: quality,
            url: url,
            headers: _playbackHeaders,
          ));
        }
      }));
      out.sort((a, b) =>
          _qualityRank(b.title) - _qualityRank(a.title));
      return out;
    } catch (e) {
      log('scraper vidvault: $e');
      return const [];
    }
  }

  Future<String?> _downloadLink(ScrapeRequest request, String quality) async {
    try {
      final path = request.isTv
          ? '$_base/download-link/tv/${request.tmdbId}/'
              '${request.season ?? 1}/${request.episode ?? 1}/$quality'
          : '$_base/download-link/movie/${request.tmdbId}/$quality';
      final res = await getRaw(_dio, path,
          headers: {..._headers, 'Accept': 'application/json'},
          timeout: const Duration(seconds: 5));
      if (res == null || res.status >= 300 || res.body.isEmpty) return null;
      dynamic decoded;
      try {
        decoded = jsonDecode(res.body);
      } catch (_) {
        return null;
      }
      return cleanVidvaultUrl(firstString(
        decoded is Map ? decoded.cast<String, dynamic>() : {},
        ['url'],
      ));
    } catch (_) {
      return null;
    }
  }
}

/// One quality named on the watch page.
class VidvaultQuality {
  const VidvaultQuality({required this.quality});

  final String quality;
}

/// Quality-item divs on the watch page → qualities worth probing.
List<VidvaultQuality> parseVidvaultPage(String html) {
  final out = <VidvaultQuality>[];
  final seen = <String>{};
  for (final m in RegExp(
    '<div[^>]*class="[^"]*quality-item[^"]*"[^>]*>([\\s\\S]*?)</div>',
    caseSensitive: false,
  ).allMatches(html)) {
    final quality = RegExp('Download\\s*([0-9a-zA-Z]+)', caseSensitive: false)
        .firstMatch(m[1]!)?[1]
        ?.trim();
    if (quality == null || quality.isEmpty || !seen.add(quality)) continue;
    out.add(VidvaultQuality(quality: quality));
  }
  // Pages without item divs may still carry item ids; those map to probes too.
  if (out.isEmpty) {
    for (final m in RegExp("id=[\"']item-([0-9a-zA-Z]+)[\"']",
            caseSensitive: false)
        .allMatches(html)) {
      final quality = m[1]!.trim();
      if (quality.isNotEmpty && seen.add(quality)) {
        out.add(VidvaultQuality(quality: quality));
      }
    }
  }
  return out;
}

/// Strip query/fragment off a download URL and default unknown suffixes to
/// `.mkv` (the site's container).
String? cleanVidvaultUrl(String raw) {
  if (raw.isEmpty) return null;
  var clean = raw.split('?').first.split('#').first;
  if (clean.isEmpty || !clean.startsWith('http')) return null;
  if (!clean.endsWith('.mkv') && !clean.endsWith('.mp4')) clean += '.mkv';
  return clean;
}

int _qualityRank(String quality) =>
    int.tryParse(RegExp(r'^\d+').stringMatch(quality) ?? '') ?? 0;
