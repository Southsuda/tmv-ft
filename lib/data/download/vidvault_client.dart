/// Client for the VidVault download endpoints.
///
/// The public contract, verified live 2026-11:
///
/// ```text
/// GET https://vidvault.to/movie/{tmdbId}
/// GET https://vidvault.to/tv/{tmdbId}/{season}/{episode}
/// GET https://vidvault.to/download-link/{movie|tv}/{tmdbId}[/{s}/{e}]/{quality}
///   -> {"url":"https://cvt.<pool>.workers.dev/d/<token>.mkv"}
/// ```
///
/// A converted title renders one `div.quality-item#item-{q}` per quality with
/// a `download-btn` whose `onclick` already holds the final `.mkv` URL and a
/// `<small>(227.11 MB)</small>` size. A title that still needs conversion
/// renders a `start-conversion` button instead; those qualities are hidden
/// because this app never triggers server-side conversion.
///
/// The final `*.workers.dev` host is hotlink protected: it answers `403`
/// without `Referer: https://vidvault.to/`, and `206` with a `Content-Range`
/// when it gets one. [mediaHeaders] carries that header for both the player and
/// the downloader.
library;

import 'dart:async';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';

/// Quality ladder the site exposes (360p, 480p, 720p, 1080p).
const List<String> kVidVaultQualities = ['360p', '480p', '720p', '1080p'];

class VidVaultException implements Exception {
  VidVaultException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => 'VidVaultException($message${statusCode == null ? '' : ', $statusCode'})';
}

/// One available quality on a title page.
class VidVaultQuality {
  const VidVaultQuality({
    required this.quality,
    this.sizeLabel,
    this.url,
  });

  /// `360p`, `720p` or `1080p`.
  final String quality;

  /// Provider-rendered size, e.g. `227.11 MB`. Null when the page markup did
  /// not expose it (the download-link fallback cannot know it).
  final String? sizeLabel;

  /// Already-rendered direct URL, when the page came with one.
  final String? url;

  @override
  String toString() => 'VidVaultQuality($quality, $sizeLabel)';
}

class VidVaultClient {
  VidVaultClient({
    Dio? dio,
    String baseUrl = 'https://vidvault.to',
    this.retries = 5,
    this.retryDelay = const Duration(milliseconds: 800),
  })  : baseUrl = _normalizeBase(baseUrl),
        _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 25),
              sendTimeout: const Duration(seconds: 12),
              // A 404 is the site's "this quality does not exist" answer.
              validateStatus: (_) => true,
              followRedirects: true,
            ));

  final Dio _dio;

  /// Mutable so a remotely delivered host change can apply to the already
  /// constructed client without recreating the download manager (which would
  /// cancel active transfers).
  String baseUrl;

  final int retries;
  final Duration retryDelay;

  void setBaseUrl(String value) {
    baseUrl = _normalizeBase(value);
  }

  static String _normalizeBase(String value) {
    final trimmed = value.trim().replaceAll(RegExp(r'/+$'), '');
    return trimmed.isEmpty ? 'https://vidvault.to' : trimmed;
  }

  static const String userAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  /// Headers the final `*.workers.dev` host requires. Exposed so the direct
  /// player can reuse them if a downloaded URL is ever streamed.
  Map<String, String> get mediaHeaders => {
        'User-Agent': userAgent,
        'Referer': '$baseUrl/',
        'Accept': '*/*',
      };

  String pagePath({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
  }) {
    if (type == 'tv') {
      final s = season ?? 1;
      final e = episode ?? 1;
      return '/tv/$tmdbId/$s/$e';
    }
    return '/movie/$tmdbId';
  }

  String downloadLinkPath({
    required int tmdbId,
    required String type,
    required String quality,
    int? season,
    int? episode,
  }) {
    final buffer = StringBuffer(
      '/download-link/$type/$tmdbId',
    );
    if (type == 'tv') {
      buffer.write('/${season ?? 1}/${episode ?? 1}');
    }
    buffer.write('/$quality');
    return buffer.toString();
  }

  /// Lists the qualities that are already converted and downloadable.
  ///
  /// Page parsing wins because it also carries the size label. If the page
  /// markup changes, a per-quality `download-link` probe still answers
  /// availability (without sizes).
  Future<List<VidVaultQuality>> listQualities({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
  }) async {
    final fromPage = await _listFromPage(
      tmdbId: tmdbId,
      type: type,
      season: season,
      episode: episode,
    );
    if (fromPage.isNotEmpty) return fromPage;

    final probes = await Future.wait([
      for (final quality in kVidVaultQualities)
        _probeQuality(
          tmdbId: tmdbId,
          type: type,
          quality: quality,
          season: season,
          episode: episode,
        ),
    ]);
    return [
      for (final q in probes)
        if (q != null) q,
    ];
  }

  Future<List<VidVaultQuality>> _listFromPage({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
  }) async {
    final path = pagePath(
      tmdbId: tmdbId,
      type: type,
      season: season,
      episode: episode,
    );
    try {
      final res = await _dio.get<String>(
        '$baseUrl$path',
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            ...mediaHeaders,
            'Accept': 'text/html,application/xhtml+xml',
          },
        ),
      );
      if (res.statusCode != 200 || res.data == null) {
        log('vidvault: page $path -> ${res.statusCode}');
        return const [];
      }
      return parsePageQualities(res.data!);
    } catch (e) {
      log('vidvault: page $path failed: $e');
      return const [];
    }
  }

  /// Parses `div.quality-item#item-{q}` blocks.
  /// Handles both already-converted items (with `download-btn` and size) and
  /// on-demand items (with `startConversion`).
  static List<VidVaultQuality> parsePageQualities(String html) {
    final out = <VidVaultQuality>[];
    for (final quality in kVidVaultQualities) {
      final marker = 'id="item-$quality"';
      final start = html.indexOf(marker);
      if (start < 0) {
        // Fallback marker check: btn-$quality or text
        if (html.contains('id="btn-$quality"') ||
            html.contains('Download $quality')) {
          out.add(VidVaultQuality(quality: quality, sizeLabel: null, url: null));
        }
        continue;
      }

      // The block is small (button + text).
      final window = html.substring(
        start,
        (start + 1600).clamp(0, html.length),
      );

      final isConverted = window.contains('download-btn');
      final url = isConverted ? _extractMkvUrl(window) : null;
      final size = RegExp(r'<small>\s*\(([^)]+)\)\s*</small>')
          .firstMatch(window)
          ?.group(1)
          ?.trim();

      out.add(VidVaultQuality(
        quality: quality,
        sizeLabel: (size != null && size.isNotEmpty)
            ? size
            : (isConverted ? 'Ready' : 'Convert'),
        url: url,
      ));
    }
    return out;
  }

  static String? _extractMkvUrl(String block) {
    final quoted =
        RegExp(r"window\.location\.href\s*=\s*'([^']+\.mkv)'")
            .firstMatch(block)
            ?.group(1);
    if (quoted != null) return quoted;

    return RegExp(r'''https?://[^\s"<>']+\.mkv''')
        .firstMatch(block)
        ?.group(0);
  }

  Future<VidVaultQuality?> _probeQuality({
    required int tmdbId,
    required String type,
    required String quality,
    int? season,
    int? episode,
  }) async {
    try {
      final path = downloadLinkPath(
        tmdbId: tmdbId,
        type: type,
        quality: quality,
        season: season,
        episode: episode,
      );
      final res = await _dio.get<dynamic>(
        '$baseUrl$path',
        options: Options(
          responseType: ResponseType.json,
          headers: mediaHeaders,
        ),
      );
      if (res.statusCode == 200 && res.data is Map && res.data['url'] != null) {
        return VidVaultQuality(
          quality: quality,
          sizeLabel: 'Ready',
          url: res.data['url'].toString(),
        );
      }
    } catch (_) {}
    // Available via on-demand server conversion
    return VidVaultQuality(
      quality: quality,
      sizeLabel: 'Convert',
      url: null,
    );
  }

  /// Resolves a fresh, hotlink-ready URL for one quality.
  /// If the file is not yet converted on VidVault, automatically triggers
  /// `/start-conversion` and waits for completion.
  Future<Uri> resolveDownloadUrl({
    required int tmdbId,
    required String type,
    required String quality,
    int? season,
    int? episode,
  }) async {
    final linkPath = downloadLinkPath(
      tmdbId: tmdbId,
      type: type,
      quality: quality,
      season: season,
      episode: episode,
    );

    // 1. Check if download link is already available
    try {
      final res = await _dio.get<dynamic>(
        '$baseUrl$linkPath',
        options: Options(
          responseType: ResponseType.json,
          headers: {
            ...mediaHeaders,
            'Accept': 'application/json',
          },
        ),
      );
      if (res.statusCode == 200 && res.data is Map && res.data['url'] != null) {
        final url = _cleanUrl(res.data['url'].toString());
        if (url.isNotEmpty) return Uri.parse(url);
      }
    } catch (e) {
      log('vidvault: initial download link check error: $e');
    }

    // 2. If not pre-converted, trigger on-demand conversion
    final convPath = StringBuffer('/start-conversion/$type/$tmdbId');
    if (type == 'tv') {
      convPath.write('/${season ?? 1}/${episode ?? 1}');
    }
    convPath.write('/$quality');

    String? jobId;
    try {
      log('vidvault: requesting conversion -> $convPath');
      final convRes = await _dio.post<dynamic>(
        '$baseUrl${convPath.toString()}',
        options: Options(
          responseType: ResponseType.json,
          headers: {
            ...mediaHeaders,
            'Accept': 'application/json',
          },
        ),
      );
      if (convRes.statusCode == 200 && convRes.data is Map) {
        final j = convRes.data['jobId']?.toString();
        if (j == 'existing') {
          log('vidvault: conversion already existing, fetching link');
          return await _fetchDownloadLinkWithRetries(linkPath, quality);
        } else if (j != null && j.isNotEmpty) {
          jobId = j;
          log('vidvault: conversion queued with jobId=$jobId');
        }
      }
    } catch (e) {
      log('vidvault: start-conversion failed: $e');
    }

    // 3. Poll /job/$jobId until finished
    if (jobId != null) {
      const maxPolls = 60; // 60 * 1.5s = 90s
      for (var p = 0; p < maxPolls; p++) {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        try {
          final jobRes = await _dio.get<dynamic>(
            '$baseUrl/job/$jobId?t=${DateTime.now().millisecondsSinceEpoch}',
            options: Options(
              responseType: ResponseType.json,
              headers: {
                ...mediaHeaders,
                'Accept': 'application/json',
              },
            ),
          );
          if (jobRes.statusCode == 200 && jobRes.data is Map) {
            final status = jobRes.data['status']?.toString();
            if (status == 'done') {
              log('vidvault: job $jobId completed successfully');
              return await _fetchDownloadLinkWithRetries(linkPath, quality);
            } else if (status == 'error') {
              throw VidVaultException(
                'Conversion failed: ${jobRes.data['error'] ?? 'unknown error'}',
              );
            }
          }
        } catch (e) {
          if (e is VidVaultException) rethrow;
          log('vidvault: poll job $jobId error: $e');
        }
      }
    }

    // 4. Retries on download-link
    return _fetchDownloadLinkWithRetries(linkPath, quality);
  }

  Future<Uri> _fetchDownloadLinkWithRetries(String path, String quality) async {
    VidVaultException? last;
    for (var attempt = 0; attempt < retries; attempt++) {
      try {
        final res = await _dio.get<dynamic>(
          '$baseUrl$path',
          options: Options(
            responseType: ResponseType.json,
            headers: {
              ...mediaHeaders,
              'Accept': 'application/json',
            },
          ),
        );
        final status = res.statusCode ?? 0;
        final data = res.data;
        if (status == 200 && data is Map && data['url'] != null) {
          final url = _cleanUrl(data['url'].toString());
          if (url.isNotEmpty) return Uri.parse(url);
        }
        last = VidVaultException('No download URL for $quality', statusCode: status);
      } catch (e) {
        last = VidVaultException('Download link request failed: $e');
      }
      if (attempt < retries - 1) await Future<void>.delayed(retryDelay);
    }
    throw last ?? VidVaultException('No download URL for $quality');
  }

  /// Mirrors the site's own cleanup: drop query/fragment and guarantee `.mkv`.
  static String _cleanUrl(String raw) {
    var clean = raw.split('?').first.split('#').first.trim();
    if (clean.isEmpty) return '';
    if (!clean.toLowerCase().endsWith('.mkv')) clean += '.mkv';
    return clean;
  }
}
