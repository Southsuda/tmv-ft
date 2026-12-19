/// One host page resolved to a range-served file URL.
library;

class HostDownload {
  const HostDownload({
    required this.url,
    required this.provider,
    this.fileName,
    this.sizeBytes,
  });

  final String url;
  final String provider;
  final String? fileName;
  final int? sizeBytes;
}

abstract class HostDownloadResolver {
  /// Stable provider id stored on the download item.
  String get provider;

  bool matches(Uri page);

  /// Resolves the page to a final file URL, or null when the host markup
  /// changed. Callers treat null as an inline failure, never as a download.
  Future<HostDownload?> resolve(Uri page);
}
