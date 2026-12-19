library;

/// Represents a downloaded movie or episode.
class DownloadedItem {
  const DownloadedItem({
    required this.id,
    required this.tmdbId,
    required this.mediaType,
    required this.title,
    this.posterPath,
    this.season,
    this.episode,
    this.episodeTitle,
    required this.downloadedAt,
    this.quality,
    this.fileSizeLabel,
    this.torrentHash,
    this.magnetUri,
    this.localFilePath,
    this.totalBytes = 0,
    this.downloadedBytes = 0,
    this.downloadSpeed = 0,
    this.peers = 0,
    this.status = 'completed', // 'queued', 'starting', 'downloading', 'paused', 'completed', 'error'
    this.errorMessage,
    this.sourceUrl,
    this.sourceProvider,
    this.etag,
    this.integrity,
    this.downloadedSubtitles = const [],
    this.subtitleFilePaths = const {},
  });

  final String id;
  final int tmdbId;
  final String mediaType;
  final String title;
  final String? posterPath;
  final int? season;
  final int? episode;
  final String? episodeTitle;
  final int downloadedAt;
  final String? quality;
  final String? fileSizeLabel;

  // Torrent download fields
  final String? torrentHash;
  final String? magnetUri;
  final String? localFilePath;
  final int totalBytes;
  final int downloadedBytes;
  final double downloadSpeed; // Bytes/sec
  final int peers;
  final String status;
  final String? errorMessage;

  /// Direct-download URL resolved from the source (VidVault), kept so a paused
  /// transfer can resume without a fresh lookup.
  final String? sourceUrl;

  /// Human/provider id of the direct source, e.g. `vidvault`.
  final String? sourceProvider;

  /// Validator captured at download time; a resumed range request sends it as
  /// `If-Range` so a changed remote file restarts instead of corrupting.
  final String? etag;

  /// Post-download verification result: `ok`, `unverified`, or `failed`.
  final String? integrity;

  final List<String> downloadedSubtitles;
  final Map<String, String> subtitleFilePaths;

  bool get isDirect => torrentHash == null || torrentHash!.isEmpty;

  bool get isCompleted => status == 'completed';
  bool get isDownloading => status == 'downloading';
  bool get isPaused => status == 'paused';
  bool get isFailed => status == 'error';
  bool get isQueued => status == 'queued' || status == 'starting';

  double get progress =>
      totalBytes > 0 ? (downloadedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;

  String get speedLabel => downloadSpeed <= 0
      ? '0 KB/s'
      : '${(downloadSpeed / 1024 / 1024).toStringAsFixed(downloadSpeed > 1024 * 1024 ? 1 : 2)} MB/s';

  String get displaySubtitle {
    if (mediaType == 'tv' && season != null && episode != null) {
      if (episodeTitle != null && episodeTitle!.isNotEmpty) {
        return 'S$season:E$episode "$episodeTitle"';
      }
      return 'Season $season, Episode $episode';
    }
    return quality ?? 'Movie';
  }

  DownloadedItem copyWith({
    String? id,
    int? tmdbId,
    String? mediaType,
    String? title,
    String? posterPath,
    int? season,
    int? episode,
    String? episodeTitle,
    int? downloadedAt,
    String? quality,
    String? fileSizeLabel,
    String? torrentHash,
    String? magnetUri,
    String? localFilePath,
    int? totalBytes,
    int? downloadedBytes,
    double? downloadSpeed,
    int? peers,
    String? status,
    String? errorMessage,
    String? sourceUrl,
    String? sourceProvider,
    String? etag,
    String? integrity,
    bool clearError = false,
    bool clearIntegrity = false,
    List<String>? downloadedSubtitles,
    Map<String, String>? subtitleFilePaths,
  }) {
    return DownloadedItem(
      id: id ?? this.id,
      tmdbId: tmdbId ?? this.tmdbId,
      mediaType: mediaType ?? this.mediaType,
      title: title ?? this.title,
      posterPath: posterPath ?? this.posterPath,
      season: season ?? this.season,
      episode: episode ?? this.episode,
      episodeTitle: episodeTitle ?? this.episodeTitle,
      downloadedAt: downloadedAt ?? this.downloadedAt,
      quality: quality ?? this.quality,
      fileSizeLabel: fileSizeLabel ?? this.fileSizeLabel,
      torrentHash: torrentHash ?? this.torrentHash,
      magnetUri: magnetUri ?? this.magnetUri,
      localFilePath: localFilePath ?? this.localFilePath,
      totalBytes: totalBytes ?? this.totalBytes,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      downloadSpeed: downloadSpeed ?? this.downloadSpeed,
      peers: peers ?? this.peers,
      status: status ?? this.status,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      sourceUrl: sourceUrl ?? this.sourceUrl,
      sourceProvider: sourceProvider ?? this.sourceProvider,
      etag: etag ?? this.etag,
      integrity: clearIntegrity ? null : (integrity ?? this.integrity),
      downloadedSubtitles: downloadedSubtitles ?? this.downloadedSubtitles,
      subtitleFilePaths: subtitleFilePaths ?? this.subtitleFilePaths,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'tmdbId': tmdbId,
        'mediaType': mediaType,
        'title': title,
        'posterPath': posterPath,
        'season': season,
        'episode': episode,
        'episodeTitle': episodeTitle,
        'downloadedAt': downloadedAt,
        'quality': quality,
        'fileSizeLabel': fileSizeLabel,
        'torrentHash': torrentHash,
        'magnetUri': magnetUri,
        'localFilePath': localFilePath,
        'totalBytes': totalBytes,
        'downloadedBytes': downloadedBytes,
        'downloadSpeed': downloadSpeed,
        'peers': peers,
        'status': status,
        'errorMessage': errorMessage,
        'sourceUrl': sourceUrl,
        'sourceProvider': sourceProvider,
        'etag': etag,
        'integrity': integrity,
        'downloadedSubtitles': downloadedSubtitles,
        'subtitleFilePaths': subtitleFilePaths,
      };

  factory DownloadedItem.fromJson(Map<String, dynamic> json) => DownloadedItem(
        id: json['id'] as String? ?? '${json['tmdbId']}_${json['mediaType']}',
        tmdbId: json['tmdbId'] as int? ?? 0,
        mediaType: json['mediaType'] as String? ?? 'movie',
        title: json['title'] as String? ?? '',
        posterPath: json['posterPath'] as String?,
        season: json['season'] as int?,
        episode: json['episode'] as int?,
        episodeTitle: json['episodeTitle'] as String?,
        downloadedAt: json['downloadedAt'] as int? ?? 0,
        quality: json['quality'] as String?,
        fileSizeLabel: json['fileSizeLabel'] as String?,
        torrentHash: json['torrentHash'] as String?,
        magnetUri: json['magnetUri'] as String?,
        localFilePath: json['localFilePath'] as String?,
        totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
        downloadedBytes: (json['downloadedBytes'] as num?)?.toInt() ?? 0,
        downloadSpeed: (json['downloadSpeed'] as num?)?.toDouble() ?? 0,
        peers: (json['peers'] as num?)?.toInt() ?? 0,
        status: json['status'] as String? ?? 'completed',
        errorMessage: json['errorMessage'] as String?,
        sourceUrl: json['sourceUrl'] as String?,
        sourceProvider: json['sourceProvider'] as String?,
        etag: json['etag'] as String?,
        integrity: json['integrity'] as String?,
        downloadedSubtitles: (json['downloadedSubtitles'] as List?)?.cast<String>() ?? const [],
        subtitleFilePaths: (json['subtitleFilePaths'] as Map?)?.cast<String, String>() ?? const {},
      );
}
