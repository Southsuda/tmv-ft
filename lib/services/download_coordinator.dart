/// Routes download actions between the torrent and direct (VidVault) transports.
///
/// The Downloads screen talks to one object regardless of where the bytes come
/// from, and the one-copy rule lives here so both entry points (details button
/// and torrent picker) share it: a title/episode has a single local copy no
/// matter which source produced it.
library;

import 'dart:io';

import '../data/models/download_item.dart';
import 'download_service.dart';
import 'http_download_manager.dart';
import 'torrent_download_manager.dart';

class DownloadCoordinator {
  DownloadCoordinator({
    required this.downloadService,
    required this.torrent,
    required this.http,
  });

  final DownloadService downloadService;
  final TorrentDownloadManager torrent;
  final HttpDownloadManager http;

  /// Shared id across sources: one row per movie, or per TV episode.
  static String buildId({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
  }) {
    if (mediaType == 'tv') {
      return 'tv_${tmdbId}_${season ?? 1}_${episode ?? 1}';
    }
    return 'movie_$tmdbId';
  }

  /// The existing local copy for this title/episode, whichever source made it.
  DownloadedItem? existingFor({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
  }) {
    final id = buildId(
      tmdbId: tmdbId,
      mediaType: mediaType,
      season: season,
      episode: episode,
    );
    for (final item in downloadService.currentDownloads) {
      if (item.id == id) return item;
    }
    // Fallback: match by fields in case of id variations
    for (final item in downloadService.currentDownloads) {
      final matchTmdb = item.tmdbId == tmdbId;
      final matchType = item.mediaType.toLowerCase() == mediaType.toLowerCase();
      final matchEpisode =
          mediaType != 'tv' ||
          ((item.season ?? 1) == (season ?? 1) &&
              (item.episode ?? 1) == (episode ?? 1));
      if (matchTmdb && matchType && matchEpisode) return item;
    }
    return null;
  }

  /// Path of a completed offline copy for this title/episode, if any.
  ///
  /// The player uses this before touching the network, so a downloaded movie
  /// still opens when every connection is off. Callers should also check the
  /// file still exists (the user may have deleted it outside the app).
  String? completedLocalPathFor({
    required int tmdbId,
    required String mediaType,
    int? season,
    int? episode,
  }) {
    final item = existingFor(
      tmdbId: tmdbId,
      mediaType: mediaType,
      season: season,
      episode: episode,
    );
    if (item != null && item.isCompleted) {
      final path = item.localFilePath;
      if (path != null && path.isNotEmpty) {
        final f = File(path);
        if (f.existsSync() && f.lengthSync() > 0) return path;
      }
    }
    // Also scan all downloads for any existing file on disk matching this title
    for (final it in downloadService.currentDownloads) {
      if (!it.isCompleted) continue;
      final matchTmdb = it.tmdbId == tmdbId;
      final matchType = it.mediaType.toLowerCase() == mediaType.toLowerCase();
      final matchEpisode =
          mediaType != 'tv' ||
          ((it.season ?? 1) == (season ?? 1) &&
              (it.episode ?? 1) == (episode ?? 1));
      if (matchTmdb && matchType && matchEpisode) {
        final p = it.localFilePath;
        if (p != null && p.isNotEmpty) {
          final f = File(p);
          if (f.existsSync() && f.lengthSync() > 0) return p;
        }
      }
    }
    return null;
  }

  static bool isDirect(DownloadedItem item) =>
      item.torrentHash == null || item.torrentHash!.isEmpty;

  static String sourceLabel(DownloadedItem item) {
    switch (item.sourceProvider) {
      case 'vidvault':
        return 'VidVault';
      case '111477':
        return '111477';
      case 'hubcloud':
        return 'HubCloud';
      case 'filesdl':
        return 'FilesDL';
      case 'bbupload':
        return 'BBUpload';
    }
    return isDirect(item) ? 'Direct' : 'Torrent';
  }

  bool isActive(DownloadedItem item) => isDirect(item)
      ? http.isDownloading(item.id)
      : torrent.isDownloading(item.id);

  Future<void> pause(DownloadedItem item) => isDirect(item)
      ? http.pauseDownload(item.id)
      : torrent.pauseDownload(item.id);

  Future<void> resume(DownloadedItem item) => isDirect(item)
      ? http.resumeDownload(item.id)
      : torrent.resumeDownload(item.id);

  Future<void> cancel(DownloadedItem item) => isDirect(item)
      ? http.cancelDownload(item.id)
      : torrent.cancelDownload(item.id);

  Future<void> delete(DownloadedItem item) => isDirect(item)
      ? http.deleteDownload(item.id)
      : torrent.deleteDownload(item.id);

  /// Downloads a subtitle file and attaches it to the downloaded item in storage.
  Future<bool> downloadSubtitleForItem({
    required String id,
    required String language,
    required String subUrl,
  }) => torrent.downloadSubtitleForItem(
    id: id,
    language: language,
    subUrl: subUrl,
  );

  /// Downloads every candidate for one language (English backups, etc.).
  Future<int> downloadSubtitleCandidates({
    required String id,
    required String language,
    required List<String> subUrls,
    int startIndex = 0,
  }) => torrent.downloadSubtitlesForItem(
    id: id,
    language: language,
    subUrls: subUrls,
    startIndex: startIndex,
  );
}
