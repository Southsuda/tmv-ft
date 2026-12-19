import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/config.dart';
import '../../core/providers.dart';
import '../../data/models/download_item.dart';
import '../../data/torrent/torrserver.dart';
import '../../services/download_coordinator.dart';
import '../../services/subtitles/subtitle_service.dart';
import '../player/direct_player_screen.dart';

class DownloadsScreen extends ConsumerWidget {
  const DownloadsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final downloadsAsync = ref.watch(downloadsProvider);

    return Scaffold(
      backgroundColor: kBackgroundDark,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: const [
            Text(
              'Downloads',
              style: TextStyle(
                fontFamily: 'SFProDisplay',
                fontWeight: FontWeight.bold,
                fontSize: 19,
              ),
            ),
            SizedBox(height: 1),
            Text(
              'Downloads continue in background',
              style: TextStyle(
                fontSize: 11,
                color: kTextVeryMuted,
                fontWeight: FontWeight.normal,
              ),
            ),
          ],
        ),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: downloadsAsync.when(
        loading: () =>
            const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        error: (e, _) => Center(child: Text('Error loading downloads: $e')),
        data: (items) {
          if (items.isEmpty) {
            return const _EmptyState();
          }
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 110),
            itemCount: items.length,
            separatorBuilder: (_, _) =>
                const Divider(color: Color(0xFF222222), height: 16),
            itemBuilder: (context, i) {
              final item = items[i];
              return _DownloadTile(item: item);
            },
          );
        },
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: const [
          Icon(
            Icons.download_for_offline_outlined,
            size: 64,
            color: Colors.white24,
          ),
          SizedBox(height: 16),
          Text(
            'No downloaded content yet',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: Colors.white70,
            ),
          ),
          SizedBox(height: 6),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 32),
            child: Text(
              'Movies and TV episodes you download will appear here for offline viewing.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: kTextVeryMuted),
            ),
          ),
        ],
      ),
    );
  }
}

String _cleanSubtitleLanguages(List<String> raw) {
  final seen = <String>{};
  final clean = <String>[];
  for (final s in raw) {
    final base = s.replaceAll(RegExp(r'\s*\(\d+\)$'), '').trim();
    if (base.isNotEmpty && seen.add(base.toLowerCase())) {
      clean.add(base);
    }
  }
  return clean.join(', ');
}

class _DownloadTile extends ConsumerWidget {
  const _DownloadTile({required this.item});

  final DownloadedItem item;

  void _playOffline(BuildContext context) {
    if (item.localFilePath != null && File(item.localFilePath!).existsSync()) {
      Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => DirectPlayerScreen(
            itemId: item.tmdbId,
            itemType: item.mediaType,
            title: item.title,
            season: item.season ?? 1,
            episode: item.episode ?? 1,
            localFilePath: item.localFilePath,
          ),
        ),
      );
    } else {
      context.push('/details/${item.tmdbId}/${item.mediaType}');
    }
  }

  void _showSubtitlesSheet(
    BuildContext context,
    WidgetRef ref,
    DownloadedItem item,
  ) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _SubtitlesSheet(item: item),
    );
  }

  void _confirmDelete(
    BuildContext context,
    DownloadCoordinator coordinator,
    DownloadedItem item,
  ) {
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text(
          'Delete Download?',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        content: Text(
          item.isCompleted
              ? 'This will remove the downloaded video file for "${item.title}" from your device storage.'
              : 'Cancel and remove download for "${item.title}"?',
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: Colors.white60),
            ),
          ),
          TextButton(
            onPressed: () {
              Navigator.of(dialogCtx).pop();
              coordinator.delete(item);
            },
            child: const Text(
              'Delete',
              style: TextStyle(
                color: Colors.redAccent,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final coordinator = ref.read(downloadCoordinatorProvider);

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () {
        if (item.isCompleted) {
          _playOffline(context);
        } else {
          context.push('/details/${item.tmdbId}/${item.mediaType}');
        }
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: Stack(
                children: [
                  CachedNetworkImage(
                    imageUrl: AppConfig.poster(item.posterPath),
                    width: 72,
                    height: 104,
                    fit: BoxFit.cover,
                    placeholder: (_, _) => Container(color: kBackgroundCard),
                    errorWidget: (_, _, _) => Container(
                      width: 72,
                      height: 104,
                      color: kBackgroundCard,
                      child: const Icon(
                        Icons.download_done,
                        color: kTextVeryMuted,
                      ),
                    ),
                  ),
                  if (item.isCompleted)
                    Positioned.fill(
                      child: Container(
                        color: Colors.black38,
                        child: const Center(
                          child: Icon(
                            Icons.play_circle_fill,
                            color: Colors.white,
                            size: 36,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    item.displaySubtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Colors.white60,
                    ),
                  ),
                  if (item.downloadedSubtitles.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 4,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white12,
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            'CC ${_cleanSubtitleLanguages(item.downloadedSubtitles)}',
                            style: const TextStyle(
                              fontSize: 10,
                              color: Colors.white70,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  if (item.isDownloading) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: item.progress,
                        minHeight: 4,
                        backgroundColor: const Color(0xFF333333),
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          kPrimaryAccent,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Text(
                          '${(item.progress * 100).toStringAsFixed(0)}%',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                        if (item.totalBytes > 0) ...[
                          const SizedBox(width: 6),
                          Text(
                            '· ${formatBytesLocal(item.downloadedBytes)} of ${formatBytesLocal(item.totalBytes)}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white70,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      item.isDirect
                          ? '${item.speedLabel}  ·  Direct download  ·  Background download'
                          : '${item.speedLabel}  ·  ${item.peers} peers  ·  Background download',
                      style: const TextStyle(fontSize: 10.5, color: kTextMuted),
                    ),
                  ] else if (item.isPaused) ...[
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: LinearProgressIndicator(
                        value: item.progress,
                        minHeight: 4,
                        backgroundColor: const Color(0xFF333333),
                        valueColor: const AlwaysStoppedAnimation<Color>(
                          Colors.white38,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Paused · ${(item.progress * 100).toStringAsFixed(0)}%${item.totalBytes > 0 ? ' (${formatBytesLocal(item.downloadedBytes)} / ${formatBytesLocal(item.totalBytes)})' : ''}',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Colors.orangeAccent,
                      ),
                    ),
                  ] else if (item.isQueued) ...[
                    const ClipRRect(
                      borderRadius: BorderRadius.all(Radius.circular(2)),
                      child: LinearProgressIndicator(
                        minHeight: 4,
                        backgroundColor: Color(0xFF333333),
                        valueColor: AlwaysStoppedAnimation<Color>(
                          kPrimaryAccent,
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      item.isDirect
                          ? 'Starting download…'
                          : 'Connecting to peers & starting...',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Colors.white70,
                      ),
                    ),
                  ] else if (item.isFailed) ...[
                    Text(
                      item.errorMessage ?? 'Download error',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        color: Colors.redAccent,
                      ),
                    ),
                  ] else if (item.fileSizeLabel != null ||
                      item.totalBytes > 0) ...[
                    if (item.isDirect && item.integrity == 'unverified')
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          children: const [
                            Icon(
                              Icons.info_outline,
                              color: Colors.orangeAccent,
                              size: 13,
                            ),
                            SizedBox(width: 4),
                            Text(
                              'Unverified size (server sent no length)',
                              style: TextStyle(
                                fontSize: 10.5,
                                color: Colors.orangeAccent,
                              ),
                            ),
                          ],
                        ),
                      ),
                    Row(
                      children: [
                        const Icon(
                          Icons.check_circle,
                          color: Colors.greenAccent,
                          size: 14,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Downloaded · ${item.fileSizeLabel ?? formatBytesLocal(item.totalBytes)}',
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: Colors.white70,
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (item.isDownloading)
              IconButton(
                icon: const Icon(
                  Icons.pause_circle_outline,
                  color: Colors.white,
                  size: 28,
                ),
                onPressed: () => coordinator.pause(item),
                tooltip: 'Pause download',
              )
            else if (item.isPaused || item.isFailed)
              IconButton(
                icon: const Icon(
                  Icons.play_circle_outline,
                  color: kPrimaryAccent,
                  size: 28,
                ),
                onPressed: () => coordinator.resume(item),
                tooltip: 'Continue download',
              ),
            IconButton(
              icon: const Icon(
                Icons.subtitles_outlined,
                color: Colors.white70,
                size: 22,
              ),
              onPressed: () => _showSubtitlesSheet(context, ref, item),
              tooltip: 'Download Subtitles',
            ),
            IconButton(
              icon: const Icon(
                Icons.delete_outline,
                color: Colors.white38,
                size: 22,
              ),
              onPressed: () => _confirmDelete(context, coordinator, item),
              tooltip: 'Delete download',
            ),
          ],
        ),
      ),
    );
  }
}

class _SubtitlesSheet extends ConsumerStatefulWidget {
  const _SubtitlesSheet({required this.item});

  final DownloadedItem item;

  @override
  ConsumerState<_SubtitlesSheet> createState() => _SubtitlesSheetState();
}

class _SubtitlesSheetState extends ConsumerState<_SubtitlesSheet> {
  bool _loading = true;
  String? _error;

  /// One entry per language; each holds every candidate OpenSubtitles returned
  /// for it. The UI offers one row per language and downloads the whole group
  /// as backups, so a badly synced track does not leave the episode unusable.
  List<List<SubtitleItem>> _subtitleGroups = const [];
  final Set<String> _downloadingLangs = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      String imdbId = '';
      try {
        final extIds = await ref
            .read(movieRepoProvider)
            .getExternalIds(widget.item.tmdbId, widget.item.mediaType);
        imdbId = extIds.imdbId ?? '';
      } catch (_) {}

      final subs = await SubtitleService().fetchSubtitles(
        imdbId: imdbId,
        type: widget.item.mediaType,
        season: widget.item.season ?? 1,
        episode: widget.item.episode ?? 1,
        localFilePath: widget.item.localFilePath,
      );

      final grouped = <String, List<SubtitleItem>>{};
      for (final s in subs) {
        grouped.putIfAbsent(s.language, () => []).add(s);
      }

      if (mounted) {
        setState(() {
          _subtitleGroups = grouped.values.toList();
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Failed to load subtitles';
        });
      }
    }
  }

  int _downloadedCount(DownloadedItem item, String language) {
    var count = 0;
    for (final key in item.subtitleFilePaths.keys) {
      if (key == language || key.startsWith('$language (')) count++;
    }
    return count;
  }

  Future<void> _download(List<SubtitleItem> group, int already) async {
    final language = group.first.language;
    final remaining = group.skip(already).toList();
    if (remaining.isEmpty || _downloadingLangs.contains(language)) return;

    setState(() => _downloadingLangs.add(language));
    try {
      final coordinator = ref.read(downloadCoordinatorProvider);
      final target = remaining.first;
      final ok = await coordinator.downloadSubtitleForItem(
        id: widget.item.id,
        language: language,
        subUrl: target.url,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ok
                  ? (already == 0
                        ? 'Downloaded $language subtitle'
                        : 'Downloaded $language backup subtitle')
                  : 'Failed to download subtitle',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error downloading subtitle: $e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _downloadingLangs.remove(language));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Watch downloads so downloadedSubtitles updates reactively
    final downloads = ref.watch(downloadsProvider).value ?? const [];
    final currentItem = downloads.firstWhere(
      (d) => d.id == widget.item.id,
      orElse: () => widget.item,
    );

    final height = MediaQuery.of(context).size.height * 0.65;

    return SafeArea(
      child: Container(
        height: height,
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Row(
              children: [
                const Icon(Icons.subtitles, color: kPrimaryAccent, size: 22),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Subtitles · ${currentItem.title}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontFamily: 'SFProDisplay',
                          fontWeight: FontWeight.bold,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        currentItem.mediaType == 'tv'
                            ? 'Season ${currentItem.season ?? 1} · Episode ${currentItem.episode ?? 1}'
                            : (currentItem.quality != null
                                  ? 'Quality: ${currentItem.quality}'
                                  : 'Movie'),
                        style: const TextStyle(
                          color: kTextMuted,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(
                    Icons.close,
                    color: Colors.white60,
                    size: 20,
                  ),
                  onPressed: () => Navigator.of(context).pop(),
                  tooltip: 'Close',
                ),
              ],
            ),
            const Divider(color: Colors.white12, height: 20),
            Expanded(child: _buildBody(currentItem)),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(DownloadedItem currentItem) {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: const [
            CircularProgressIndicator(strokeWidth: 2),
            SizedBox(height: 14),
            Text(
              'Searching subtitles…',
              style: TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ],
        ),
      );
    }

    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.error_outline,
              color: Colors.orangeAccent,
              size: 36,
            ),
            const SizedBox(height: 10),
            Text(
              _error!,
              style: const TextStyle(color: Colors.white70, fontSize: 13),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            FilledButton.tonal(onPressed: _load, child: const Text('Retry')),
          ],
        ),
      );
    }

    if (_subtitleGroups.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.subtitles_off_outlined,
              color: Colors.white24,
              size: 48,
            ),
            const SizedBox(height: 12),
            const Text(
              'No subtitles found for this title.',
              style: TextStyle(color: Colors.white60, fontSize: 13.5),
            ),
            const SizedBox(height: 12),
            TextButton(
              onPressed: _load,
              child: const Text(
                'Try Again',
                style: TextStyle(color: kPrimaryAccent),
              ),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      itemCount: _subtitleGroups.length,
      separatorBuilder: (context, index) =>
          const Divider(color: Colors.white10, height: 1),
      itemBuilder: (context, i) {
        final group = _subtitleGroups[i];
        final language = group.first.language;
        final total = group.length;
        final done = _downloadedCount(currentItem, language);
        final isDownloading = _downloadingLangs.contains(language);
        final complete = done >= total;

        return ListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 4,
            vertical: 2,
          ),
          title: Text(
            language,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
          subtitle: () {
            final first = group.first;
            final detail = first.hashMatch
                ? 'Exact match${first.release != null ? ' · ${first.release}' : ''}'
                : total > 1
                ? '$total versions available'
                : first.release;
            if (detail == null || detail.isEmpty) return null;
            return Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: kTextMuted, fontSize: 11),
            );
          }(),
          trailing: isDownloading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(kPrimaryAccent),
                  ),
                )
              : complete
              ? Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.check_circle,
                      color: Colors.greenAccent,
                      size: 16,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      total > 1 ? 'Downloaded ×$total' : 'Downloaded',
                      style: const TextStyle(
                        color: Colors.greenAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                )
              : TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: kPrimaryAccent,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 4,
                    ),
                  ),
                  onPressed: () => _download(group, done),
                  child: Text(
                    total == 1
                        ? 'Download'
                        : done == 0
                        ? 'Download'
                        : 'Download backup (${total - done} left)',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
        );
      },
    );
  }
}
