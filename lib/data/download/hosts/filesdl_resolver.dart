/// FilesDL "cloud" page → public R2 file URL.
///
/// `new1.filesdl.in/cloud/<id>` redirects to `newN.filesdl.top/cloud/<id>` and
/// exposes a `pub-*.r2.dev` "Cloud Direct" link. Verified live: the link
/// answers `Range` with `206`, `Content-Type: video/x-matroska`, and a
/// `Content-Disposition` filename.
///
/// The separate `/drive/<id>` variant is a V-DDoS JavaScript challenge and is
/// deliberately not handled; those rows are hidden.
library;

import 'package:dio/dio.dart';

import '../hosts/host_download_resolver.dart';

class FilesDlCloudResolver implements HostDownloadResolver {
  FilesDlCloudResolver({Dio? dio})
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

  static final RegExp _r2Link = RegExp(
    r'''https://pub-[^"'\s<>]+\.r2\.dev/[^"'\s<>]+''',
    caseSensitive: false,
  );

  @override
  String get provider => 'filesdl';

  @override
  bool matches(Uri page) =>
      page.host.toLowerCase().contains('filesdl') &&
      page.path.contains('/cloud/');

  @override
  Future<HostDownload?> resolve(Uri page) async {
    try {
      final response = await _dio.get<String>(
        page.toString(),
        options: Options(responseType: ResponseType.plain),
      );
      if (response.statusCode != 200) return null;
      final html = (response.data ?? '')
          .replaceAll('&amp;', '&')
          .replaceAll('\\/', '/');
      final url = _r2Link.firstMatch(html)?.group(0);
      if (url == null) return null;
      return HostDownload(url: url, provider: provider);
    } catch (_) {
      return null;
    }
  }
}
