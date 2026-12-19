import 'dart:convert';
import 'package:dio/dio.dart';
import '../../models/sports/sports_models.dart';
import '../../shared/logger.dart';

class StreamFreeResolver {
  StreamFreeResolver({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 15),
              headers: {
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36',
              },
            ));

  final Dio _dio;

  static bool isStreamFree(String url) {
    final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
    return _mirrorHosts.any((m) => host == m || host.endsWith('.$m')) ||
        // Media is served from subdomains such as cdn1.strmfree.st.
        host.endsWith('.strmfree.st') ||
        host.endsWith('.strmfree.pk') ||
        host.endsWith('.streamfree.top');
  }

  static const List<String> _mirrorHosts = [
    'strmfree.st',
    'strmfree.pk',
    'strmfree.link',
    'streamfree.top',
  ];

  /// Extracts the direct HLS stream from a StreamFree embed URL.
  Future<SportStreamSource?> extract(String embedUrl) async {
    try {
      final uri = Uri.parse(embedUrl);
      final host = uri.host;
      final res = await _dio.get<String>(
        embedUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            'Referer': 'https://google.com/',
          },
        ),
      );

      final html = res.data;
      if (html == null || html.isEmpty) return null;

      // Extract quality, default to 1080p
      final qualityMatch = RegExp(r'''const\s+QUALITY\s*=\s*['"]([^'"]+)['"]''').firstMatch(html);
      final quality = qualityMatch?.group(1) ?? '1080p';

      // Extract stream key
      final keyMatch = RegExp(r'''/get-stream-key/([^'"]+)''').firstMatch(html);
      final streamKey = keyMatch?.group(1);
      if (streamKey == null || streamKey.isEmpty) return null;

      // Extract tokens dictionary: const _0x = {...};
      final dictMatch = RegExp(r'''const\s+_0x\s*=\s*(\{.*?\});''').firstMatch(html);
      Map<String, dynamic>? tokens;
      if (dictMatch != null) {
        try {
          tokens = jsonDecode(dictMatch.group(1)!) as Map<String, dynamic>?;
        } catch (_) {}
      }

      // Extract optional suffix
      final suffixMatch = RegExp(r'''const\s+SOURCE_SUFFIX\s*=\s*['"]([^'"]*)['"]''').firstMatch(html);
      final suffix = suffixMatch?.group(1) ?? '';

      final variant = '$streamKey$quality$suffix';

      // Query server config
      final infoRes = await _dio.get<Map<String, dynamic>>(
        'https://$host/get-stream-key/$streamKey',
        options: Options(
          headers: {
            'Referer': embedUrl,
          },
        ),
      );

      if (infoRes.data == null) return null;
      final serverName = infoRes.data!['server_name']?.toString() ?? 'origin';
      final serverDomain =
          infoRes.data!['server_domain']?.toString() ?? '';
      // The embed builds these URLs relative to its own host, but the media
      // host is the one the key endpoint names (cdn1.strmfree.st).
      final mediaHost = serverDomain.isNotEmpty
          ? (Uri.tryParse(serverDomain)?.host ?? host)
          : host;

      String path;
      if (serverName == 'externalcdn') {
        path = '/live-externalcdn/$variant/index.m3u8';
      } else if (serverName != 'origin') {
        path = '/live-cdn/$variant/index.m3u8';
      } else {
        path = '/live/$variant/index.m3u8';
      }

      // The token table is keyed by the VARIANT (`<key><quality><suffix>`), not
      // by the quality string, and the signature is four fields — the old
      // `_n=` lookup produced a URL the CDN answers 403 to.
      final p = (tokens?[variant] ?? tokens?[quality]) as Map<String, dynamic>?;
      final query = p == null
          ? ''
          : '?_t=${p['_t']}&_ta=${p['_ta'] ?? ''}&_e=${p['_e']}'
              '&_s=${p['_s'] ?? ''}&_sa=${p['_sa'] ?? ''}';
      final m3u8Url = 'https://$mediaHost$path$query';

      log('streamfree: extracted direct HLS -> $m3u8Url');

      return SportStreamSource(
        name: 'StreamFree Direct ($quality)',
        url: m3u8Url,
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36',
          'Referer': embedUrl,
          'Origin': 'https://$host',
        },
      );
    } catch (e) {
      log('streamfree: failed to extract HLS from $embedUrl: $e');
      return null;
    }
  }
}
