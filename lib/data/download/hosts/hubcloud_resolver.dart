/// HubCloud page → signed Cloudflare R2 file URL.
///
/// Verified live 2026-11:
///  1. `hubcloud.pw/drive/<id>` contains a button to
///     `gamerxyt.com/hubcloud.php?host=hubcloud&id=...&token=...`
///  2. that page contains a signed
///     `*.r2.cloudflarestorage.com/hub/...?X-Amz-...` URL with
///     `response-content-disposition=attachment`.
///
/// The signed URL answers `Range` with `206` and the payload starts with the
/// Matroska magic, so it feeds the existing download manager directly.
library;

import 'package:dio/dio.dart';

import '../hosts/host_download_resolver.dart';

class HubCloudResolver implements HostDownloadResolver {
  HubCloudResolver({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 25),
              validateStatus: (_) => true,
              followRedirects: true,
              headers: {
                'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
                    'AppleWebKit/537.36 (KHTML, like Gecko) '
                    'Chrome/131.0.0.0 Safari/537.36',
                'Accept': 'text/html,application/xhtml+xml',
              },
            ));

  final Dio _dio;

  static final RegExp _hopLink = RegExp(
    r'''https?://[^"'\s<>]+/hubcloud\.php\?[^"'\s<>]+''',
    caseSensitive: false,
  );
  static final RegExp _r2Link = RegExp(
    r'''https://[^"'\s<>]+\.r2\.cloudflarestorage\.com/[^"'\s<>]+''',
    caseSensitive: false,
  );

  @override
  String get provider => 'hubcloud';

  @override
  bool matches(Uri page) => page.host.toLowerCase().contains('hubcloud');

  @override
  Future<HostDownload?> resolve(Uri page) async {
    final pageHtml = await _get(page.toString());
    if (pageHtml == null) return null;

    final direct = _r2Link.firstMatch(pageHtml)?.group(0);
    if (direct != null) return _fromUrl(direct);

    final hop = _hopLink.firstMatch(pageHtml)?.group(0);
    if (hop == null) return null;

    final hopHtml = await _get(_unescape(hop));
    if (hopHtml == null) return null;
    final signed = _r2Link.firstMatch(hopHtml)?.group(0);
    if (signed == null) return null;
    return _fromUrl(signed);
  }

  Future<String?> _get(String url) async {
    try {
      final response = await _dio.get<String>(
        url,
        options: Options(responseType: ResponseType.plain),
      );
      if (response.statusCode != 200) return null;
      return _unescape(response.data ?? '');
    } catch (_) {
      return null;
    }
  }

  HostDownload _fromUrl(String raw) {
    final url = _unescape(raw);
    final uri = Uri.tryParse(url);
    final fileName = uri == null
        ? null
        : uri.queryParameters['response-content-disposition']
            ?.replaceFirst('attachment; filename="', '')
            .replaceAll('"', '');
    return HostDownload(
      url: url,
      provider: provider,
      fileName: fileName,
    );
  }

  static String _unescape(String text) => text
      .replaceAll('&amp;', '&')
      .replaceAll('&#x2F;', '/')
      .replaceAll('\\/', '/');
}
