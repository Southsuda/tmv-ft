/// Direct-download picker with two sources:
///
///  * **VidVault** — pre-converted 360p/720p/1080p MKVs; qualities the site has
///    not converted are hidden.
///  * **111477** — the same resolver the player uses, but with the player's
///    size/height gates removed. Every release and size is shown, and a local
///    quality/size filter narrows the list.
///
/// The app keeps exactly one local copy per movie/episode across VidVault,
/// 111477, mirrors and torrents, so any existing copy locks both tabs until it
/// is deleted.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/providers.dart';
import '../../data/download/mirror_download_source.dart';
import '../../data/download/resolver_download_source.dart';
import '../../data/download/vidvault_client.dart';
import '../../data/models/download_item.dart';
import '../../services/download_coordinator.dart';

Future<bool?> showDirectDownloadSheet({
  required BuildContext context,
  required int itemId,
  required String itemType,
  String? title,
  String? posterPath,
  int? season,
  int? episode,
  String? episodeTitle,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: const Color(0xFF1E1E1E),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (_) => DirectDownloadSheet(
      itemId: itemId,
      itemType: itemType,
      title: title,
      posterPath: posterPath,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle,
    ),
  );
}

/// Backwards-compatible alias for the old VidVault-only entry point.
Future<bool?> showVidVaultDownloadSheet({
  required BuildContext context,
  required int itemId,
  required String itemType,
  String? title,
  String? posterPath,
  int? season,
  int? episode,
  String? episodeTitle,
}) =>
    showDirectDownloadSheet(
      context: context,
      itemId: itemId,
      itemType: itemType,
      title: title,
      posterPath: posterPath,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle,
    );

enum _DirectSource { vidvault, resolver, mirrors }

enum _SortMode { quality, sizeAsc, sizeDesc }

class DirectDownloadSheet extends ConsumerStatefulWidget {
  const DirectDownloadSheet({
    super.key,
    required this.itemId,
    required this.itemType,
    this.title,
    this.posterPath,
    this.season,
    this.episode,
    this.episodeTitle,
  });

  final int itemId;
  final String itemType;
  final String? title;
  final String? posterPath;
  final int? season;
  final int? episode;
  final String? episodeTitle;

  @override
  ConsumerState<DirectDownloadSheet> createState() =>
      _DirectDownloadSheetState();
}

class _DirectDownloadSheetState extends ConsumerState<DirectDownloadSheet> {
  _DirectSource _source = _DirectSource.vidvault;

  List<VidVaultQuality> _vidvaultQualities = const [];
  bool _vidvaultLoading = true;
  String? _vidvaultError;

  List<ResolverRelease> _resolverReleases = const [];
  bool _resolverLoading = false;
  String? _resolverError;
  bool _resolverLoaded = false;

  List<MirrorRelease> _mirrorReleases = const [];
  bool _mirrorLoading = false;
  String? _mirrorError;
  bool _mirrorLoaded = false;
  String? _resolvingMirrorUrl;

  String _qualityFilter = 'all';
  int? _maxSizeMb;
  _SortMode _sort = _SortMode.quality;

  bool _starting = false;

  bool get _isTv => widget.itemType == 'tv';

  int? get _season => _isTv ? (widget.season ?? 1) : null;
  int? get _episode => _isTv ? (widget.episode ?? 1) : null;

  @override
  void initState() {
    super.initState();
    Future<void>.microtask(_loadVidVault);
  }

  Future<void> _loadVidVault() async {
    setState(() {
      _vidvaultLoading = true;
      _vidvaultError = null;
    });
    try {
      final qualities = await ref.read(vidvaultClientProvider).listQualities(
            tmdbId: widget.itemId,
            type: widget.itemType,
            season: _season,
            episode: _episode,
          );
      if (!mounted) return;
      setState(() {
        _vidvaultQualities = qualities;
        _vidvaultLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _vidvaultLoading = false;
        _vidvaultError = 'Could not load download options.';
      });
    }
  }

  Future<void> _loadResolver() async {
    if (_resolverLoading) return;
    setState(() {
      _resolverLoading = true;
      _resolverError = null;
    });
    try {
      final releases = await ref.read(resolverDownloadSourceProvider).list(
            tmdbId: widget.itemId,
            type: widget.itemType,
            season: _season,
            episode: _episode,
          );
      if (!mounted) return;
      setState(() {
        _resolverReleases = releases;
        _resolverLoading = false;
        _resolverLoaded = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _resolverLoading = false;
        _resolverError = 'Could not reach the 111477 resolver.';
      });
    }
  }

  Future<void> _loadMirrors() async {
    if (_mirrorLoading) return;
    setState(() {
      _mirrorLoading = true;
      _mirrorError = null;
    });

    final releases = await ref.read(mirrorListLoaderProvider)(
      context,
      widget.itemId,
      widget.itemType,
      _season,
      _episode,
    );
    if (!mounted) return;

    setState(() {
      _mirrorLoading = false;
      if (releases != null) {
        _mirrorReleases = releases;
        _mirrorLoaded = true;
        _mirrorError = null;
      } else {
        _mirrorLoaded = false;
        _mirrorError = 'Mirror sources were not loaded.';
      }
    });
  }

  void _selectSource(_DirectSource source) {
    if (_source == source) return;
    setState(() {
      _source = source;
      _qualityFilter = 'all';
    });
    if (source == _DirectSource.resolver && !_resolverLoaded) {
      Future<void>.microtask(_loadResolver);
    }
    if (source == _DirectSource.mirrors && !_mirrorLoaded) {
      Future<void>.microtask(_loadMirrors);
    }
  }

  Future<void> _confirmDelete(DownloadedItem item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text(
          'Delete existing download?',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        content: Text(
          'To download a different version, remove the current copy '
          '(${DownloadCoordinator.sourceLabel(item)}'
          '${item.quality == null ? '' : ' · ${item.quality}'}) first.',
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text(
              'Cancel',
              style: TextStyle(color: Colors.white60),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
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
    if (ok == true) {
      await ref.read(downloadCoordinatorProvider).delete(item);
    }
  }

  Future<void> _retry(DownloadedItem item) async {
    await ref.read(downloadCoordinatorProvider).resume(item);
  }

  bool get _locked {
    final coordinator = ref.read(downloadCoordinatorProvider);
    return coordinator.existingFor(
          tmdbId: widget.itemId,
          mediaType: widget.itemType,
          season: _season,
          episode: _episode,
        ) !=
        null;
  }

  DownloadedItem _baseItem({
    required String quality,
    String? sizeLabel,
    String? sourceUrl,
    required String sourceProvider,
  }) =>
      DownloadedItem(
        id: DownloadCoordinator.buildId(
          tmdbId: widget.itemId,
          mediaType: widget.itemType,
          season: _season,
          episode: _episode,
        ),
        tmdbId: widget.itemId,
        mediaType: widget.itemType,
        title: (widget.title?.isNotEmpty ?? false)
            ? widget.title!
            : 'Media ${widget.itemId}',
        posterPath: widget.posterPath,
        season: _season,
        episode: _episode,
        episodeTitle: widget.episodeTitle,
        downloadedAt: DateTime.now().millisecondsSinceEpoch,
        quality: quality,
        fileSizeLabel: sizeLabel,
        sourceUrl: sourceUrl,
        sourceProvider: sourceProvider,
        status: 'queued',
      );

  Future<void> _startVidVault(VidVaultQuality quality) async {
    if (_starting || _locked) return;
    setState(() => _starting = true);
    final item = _baseItem(
      quality: quality.quality,
      sizeLabel: quality.sizeLabel,
      sourceProvider: 'vidvault',
    );
    await ref
        .read(httpDownloadManagerProvider)
        .startDownload(item, quality: quality.quality);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Future<void> _startResolver(ResolverRelease release) async {
    if (_starting || _locked) return;
    setState(() => _starting = true);
    final item = _baseItem(
      quality: release.quality,
      sizeLabel: release.sizeLabel == 'Size unknown' ? null : release.sizeLabel,
      sourceUrl: release.url,
      sourceProvider: '111477',
    );
    await ref
        .read(httpDownloadManagerProvider)
        .startDownload(item, quality: release.quality);
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  Future<void> _startMirror(MirrorRelease release) async {
    if (_starting || _locked || _resolvingMirrorUrl != null) return;
    setState(() => _resolvingMirrorUrl = release.pageUrl);
    try {
      final resolved =
          await ref.read(mirrorDownloadSourceProvider).resolve(release);
      if (!mounted) return;
      if (resolved == null) {
        setState(() => _resolvingMirrorUrl = null);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${release.provider} link could not be resolved.'),
            duration: const Duration(seconds: 2),
          ),
        );
        return;
      }

      setState(() {
        _resolvingMirrorUrl = null;
        _starting = true;
      });
      final item = _baseItem(
        quality: release.quality,
        sizeLabel:
            release.sizeLabel == 'Size unknown' ? null : release.sizeLabel,
        sourceUrl: resolved.url,
        sourceProvider: resolved.provider,
      );
      await ref
          .read(httpDownloadManagerProvider)
          .startDownload(item, quality: release.quality);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _resolvingMirrorUrl = null;
        _starting = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not start this mirror download.'),
          duration: Duration(seconds: 2),
        ),
      );
    }
  }

  List<ResolverRelease> get _visibleReleases {
    final list = _resolverReleases.where((release) {
      if (!_matchesHeight(release.height)) return false;
      if (_maxSizeMb != null &&
          release.sizeMb != null &&
          release.sizeMb! > _maxSizeMb!) {
        return false;
      }
      return true;
    }).toList();

    switch (_sort) {
      case _SortMode.quality:
        break; // ResolverDownloadSource already sorts best-first.
      case _SortMode.sizeAsc:
        list.sort((a, b) =>
            (a.sizeMb ?? 1 << 30).compareTo(b.sizeMb ?? 1 << 30));
      case _SortMode.sizeDesc:
        list.sort((a, b) =>
            (b.sizeMb ?? -1).compareTo(a.sizeMb ?? -1));
    }
    return list;
  }

  List<MirrorRelease> get _visibleMirrors {
    final list = _mirrorReleases.where((release) {
      if (!_matchesHeight(release.height)) return false;
      if (_maxSizeMb != null &&
          release.sizeMb != null &&
          release.sizeMb! > _maxSizeMb!) {
        return false;
      }
      return true;
    }).toList();

    switch (_sort) {
      case _SortMode.quality:
        break;
      case _SortMode.sizeAsc:
        list.sort((a, b) =>
            (a.sizeMb ?? 1 << 30).compareTo(b.sizeMb ?? 1 << 30));
      case _SortMode.sizeDesc:
        list.sort((a, b) => (b.sizeMb ?? -1).compareTo(a.sizeMb ?? -1));
    }
    return list;
  }

  bool _matchesHeight(int? height) {
    switch (_qualityFilter) {
      case '2160p':
        return height == 2160 || height == 4320;
      case '1440p':
        return height == 1440;
      case '1080p':
        return height == 1080;
      case '720p':
        return height == 720;
      case '480p':
        return height == 480;
      case 'other':
        return !{2160, 4320, 1440, 1080, 720, 480}.contains(height);
      default:
        return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(downloadsProvider);
    final coordinator = ref.read(downloadCoordinatorProvider);
    final existing = coordinator.existingFor(
      tmdbId: widget.itemId,
      mediaType: widget.itemType,
      season: _season,
      episode: _episode,
    );
    final locked = existing != null;

    final vidvaultEnabled = ref
            .read(sourceConfigProvider)
            .asData
            ?.value
            .vidvaultEnabled ??
        true;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.84,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 36,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              _header(),
              const SizedBox(height: 12),
              _sourceTabs(vidvaultEnabled),
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (existing != null) ...[
                        _ExistingCopyCard(
                          item: existing,
                          onDelete: () => _confirmDelete(existing),
                          onRetry: (existing.isFailed || existing.isPaused)
                              ? () => _retry(existing)
                              : null,
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          'Delete the existing copy to download a different version.',
                          style: TextStyle(
                            color: Colors.orangeAccent,
                            fontSize: 12,
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],
                      if (_source == _DirectSource.vidvault)
                        _vidvaultBody(locked)
                      else if (_source == _DirectSource.resolver)
                        _resolverBody(locked)
                      else
                        _mirrorBody(locked),
                      const SizedBox(height: 8),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    final isLoading = switch (_source) {
      _DirectSource.vidvault => _vidvaultLoading,
      _DirectSource.resolver => _resolverLoading,
      _DirectSource.mirrors => _mirrorLoading,
    };
    final subtitle = switch (_source) {
      _DirectSource.vidvault => 'VidVault · converted MKV files',
      _DirectSource.resolver => '111477 · original releases · all sizes',
      _DirectSource.mirrors => '1shows mirrors · verified hosts only',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.bolt, color: kPrimaryAccent, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _isTv
                    ? 'Direct download · S${widget.season ?? 1}:E${widget.episode ?? 1}'
                    : 'Direct download',
                style: const TextStyle(
                  color: Colors.white,
                  fontFamily: 'SFProDisplay',
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (isLoading)
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: const TextStyle(color: kTextMuted, fontSize: 11.5),
        ),
      ],
    );
  }

  Widget _sourceTabs(bool vidvaultEnabled) {
    if (!vidvaultEnabled) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: const Color(0xFF262626),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          _sourceTab('VidVault', _DirectSource.vidvault),
          _sourceTab('111477', _DirectSource.resolver),
          _sourceTab('Mirrors', _DirectSource.mirrors),
        ],
      ),
    );
  }

  Widget _sourceTab(String label, _DirectSource source) {
    final selected = _source == source;
    return Expanded(
      child: GestureDetector(
        onTap: () => _selectSource(source),
        behavior: HitTestBehavior.opaque,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            color: selected ? kPrimaryAccent.withValues(alpha: 0.16) : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: selected ? kPrimaryAccent : kTextMuted,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }

  Widget _vidvaultBody(bool locked) {
    if (_vidvaultLoading) return const _LoadingBlock('Checking available qualities…');
    if (_vidvaultError != null) {
      return _ErrorBlock(message: _vidvaultError!, onRetry: _loadVidVault);
    }
    if (_vidvaultQualities.isEmpty) {
      return const _EmptyBlock('No direct download available for this title.');
    }
    return Column(
      children: [
        for (final quality in _vidvaultQualities)
          _QualityRow(
            key: ValueKey('vidvault-quality-${quality.quality}'),
            quality: quality,
            locked: locked,
            onTap: () => _startVidVault(quality),
          ),
      ],
    );
  }

  Widget _resolverBody(bool locked) {
    if (_resolverLoading) {
      return const _LoadingBlock('Loading 111477 releases…');
    }
    if (_resolverError != null) {
      return _ErrorBlock(message: _resolverError!, onRetry: _loadResolver);
    }
    if (_resolverReleases.isEmpty) {
      return const _EmptyBlock('No 111477 releases for this title.');
    }

    final visible = _visibleReleases;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _filters(),
        const SizedBox(height: 6),
        Text(
          '${visible.length} of ${_resolverReleases.length} releases',
          style: const TextStyle(color: kTextMuted, fontSize: 11),
        ),
        const SizedBox(height: 2),
        if (visible.isEmpty)
          const _EmptyBlock('No releases match this filter.')
        else
          for (final group in _groupByHeight(visible, (r) => r.height))
            ...[
              _groupHeader(
                group.value.first.info.qualityGroup,
                group.value.length,
              ),
              for (final release in group.value)
                _ReleaseRow(
                  key: ValueKey('resolver-release-${release.url}'),
                  release: release,
                  locked: locked,
                  onTap: () => _startResolver(release),
                ),
            ],
      ],
    );
  }

  /// Highest resolution first, preserving the sort inside each group.
  static List<MapEntry<int?, List<T>>> _groupByHeight<T>(
    List<T> items,
    int? Function(T) heightOf,
  ) {
    final groups = <int?, List<T>>{};
    for (final item in items) {
      groups.putIfAbsent(heightOf(item), () => []).add(item);
    }
    final keys = groups.keys.toList()..sort((a, b) => (b ?? 0).compareTo(a ?? 0));
    return [for (final key in keys) MapEntry(key, groups[key]!)];
  }

  Widget _groupHeader(String label, int count) => Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 4),
        child: Row(
          children: [
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$count file${count == 1 ? '' : 's'}',
              style: const TextStyle(color: kTextMuted, fontSize: 11),
            ),
          ],
        ),
      );

  Widget _mirrorBody(bool locked) {
    if (_mirrorLoading) {
      return const _LoadingBlock('Loading mirror sources…');
    }
    if (_mirrorError != null) {
      return _ErrorBlock(message: _mirrorError!, onRetry: _loadMirrors);
    }
    if (_mirrorReleases.isEmpty) {
      return const _EmptyBlock('No supported mirror hosts for this title.');
    }

    final visible = _visibleMirrors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _filters(),
        const SizedBox(height: 6),
        Text(
          '${visible.length} of ${_mirrorReleases.length} mirrors',
          style: const TextStyle(color: kTextMuted, fontSize: 11),
        ),
        const SizedBox(height: 6),
        if (visible.isEmpty)
          const _EmptyBlock('No mirrors match this filter.')
        else
          for (final group in _groupByHeight(visible, (r) => r.height))
            ...[
              _groupHeader(
                group.value.first.info.qualityGroup,
                group.value.length,
              ),
              for (final release in group.value)
                _MirrorRow(
                  key: ValueKey('mirror-release-${release.pageUrl}'),
                  release: release,
                  locked: locked,
                  resolving: _resolvingMirrorUrl == release.pageUrl,
                  onTap: () => _startMirror(release),
                ),
            ],
      ],
    );
  }

  Widget _filters() {
    final heights = <int?>{
      if (_source == _DirectSource.resolver)
        ..._resolverReleases.map((r) => r.height),
      if (_source == _DirectSource.mirrors)
        ..._mirrorReleases.map((r) => r.height),
    };
    final chips = <(String, String)>[('all', 'All')];
    if (heights.any((h) => h == 2160 || h == 4320)) {
      chips.add(('2160p', '4K'));
    }
    if (heights.contains(1440)) chips.add(('1440p', '1440p'));
    if (heights.contains(1080)) chips.add(('1080p', '1080p'));
    if (heights.contains(720)) chips.add(('720p', '720p'));
    if (heights.contains(480)) chips.add(('480p', '480p'));
    if (heights.any(
      (h) => h == null || !{2160, 4320, 1440, 1080, 720, 480}.contains(h),
    )) {
      chips.add(('other', 'Other'));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (final entry in chips)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text(entry.$2, style: const TextStyle(fontSize: 11)),
                    selected: _qualityFilter == entry.$1,
                    onSelected: (_) =>
                        setState(() => _qualityFilter = entry.$1),
                    visualDensity: VisualDensity.compact,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            _menu<String>(
              label: _maxSizeMb == null ? 'Any size' : '≤ ${_sizeLabel(_maxSizeMb!)}',
              items: const [
                ('all', 'Any size'),
                ('2048', '≤ 2 GB'),
                ('5120', '≤ 5 GB'),
                ('10240', '≤ 10 GB'),
                ('25600', '≤ 25 GB'),
                ('51200', '≤ 50 GB'),
              ],
              onSelected: (value) => setState(() {
                _maxSizeMb = value == 'all' ? null : int.parse(value);
              }),
            ),
            const SizedBox(width: 8),
            _menu<_SortMode>(
              label: switch (_sort) {
                _SortMode.quality => 'Quality',
                _SortMode.sizeAsc => 'Smallest',
                _SortMode.sizeDesc => 'Largest',
              },
              items: const [
                (_SortMode.quality, 'Quality'),
                (_SortMode.sizeAsc, 'Smallest'),
                (_SortMode.sizeDesc, 'Largest'),
              ],
              onSelected: (value) => setState(() => _sort = value),
            ),
          ],
        ),
      ],
    );
  }

  static String _sizeLabel(int mb) {
    if (mb >= 1024) return '${(mb / 1024).toStringAsFixed(0)} GB';
    return '$mb MB';
  }

  Widget _menu<T>({
    required String label,
    required List<(T, String)> items,
    required ValueChanged<T> onSelected,
  }) {
    return PopupMenuButton<T>(
      color: const Color(0xFF262626),
      onSelected: onSelected,
      itemBuilder: (_) => [
        for (final item in items)
          PopupMenuItem<T>(
            value: item.$1,
            child: Text(item.$2, style: const TextStyle(fontSize: 12)),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFF262626),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label, style: const TextStyle(color: Colors.white70, fontSize: 11)),
            const SizedBox(width: 4),
            const Icon(Icons.arrow_drop_down, color: kTextMuted, size: 18),
          ],
        ),
      ),
    );
  }
}

Color _tagColor(String tag) {
  const hdr = {'HDR', 'HDR10+', 'DV', 'IMAX'};
  const source = {
    'REMUX',
    'PROPER',
    'REPACK',
    'Blu-ray',
    'WEB-DL',
    'WEBRip',
    'HDTV',
    'DVD',
    'HDRip',
    'CAM/TS',
    'HEVC',
    'AVC',
    'AV1',
    'VP9',
    'XviD',
    'DivX',
  };
  if (hdr.contains(tag)) return Colors.orangeAccent;
  if (source.contains(tag) || tag.endsWith('-bit')) {
    return Colors.white54;
  }
  return kTextMuted;
}

class _QualityRow extends StatelessWidget {
  const _QualityRow({
    super.key,
    required this.quality,
    required this.locked,
    required this.onTap,
  });

  final VidVaultQuality quality;
  final bool locked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: const Color(0xFF262626),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: locked ? null : onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
            child: Row(
              children: [
                Icon(
                  locked ? Icons.lock_outline : Icons.download_rounded,
                  color: locked ? kTextMuted : kPrimaryAccent,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Text(
                  quality.quality,
                  style: TextStyle(
                    color: locked ? kTextMuted : Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                if (quality.sizeLabel != null)
                  Text(
                    quality.sizeLabel!,
                    style: const TextStyle(color: kTextMuted, fontSize: 12),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ReleaseRow extends StatelessWidget {
  const _ReleaseRow({
    super.key,
    required this.release,
    required this.locked,
    required this.onTap,
  });

  final ResolverRelease release;
  final bool locked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: const Color(0xFF262626),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: locked ? null : onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  locked ? Icons.lock_outline : Icons.download_rounded,
                  color: locked ? kTextMuted : kPrimaryAccent,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _badge(release.quality, kPrimaryAccent),
                          for (final tag in release.info.tags)
                            _badge(tag, _tagColor(tag)),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        release.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: locked ? kTextMuted : Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  release.sizeLabel,
                  style: const TextStyle(color: kTextMuted, fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _badge(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: color,
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
}

class _MirrorRow extends StatelessWidget {
  const _MirrorRow({
    super.key,
    required this.release,
    required this.locked,
    required this.resolving,
    required this.onTap,
  });

  final MirrorRelease release;
  final bool locked;
  final bool resolving;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: const Color(0xFF262626),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: locked || resolving ? null : onTap,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (resolving)
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  Icon(
                    locked ? Icons.lock_outline : Icons.download_rounded,
                    color: locked ? kTextMuted : kPrimaryAccent,
                    size: 20,
                  ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 5,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _badge(release.provider.toUpperCase(), kPrimaryAccent),
                          _badge(release.quality, Colors.white54),
                          for (final tag in release.info.tags)
                            _badge(tag, _tagColor(tag)),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        release.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: locked ? kTextMuted : Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  release.sizeLabel,
                  style: const TextStyle(color: kTextMuted, fontSize: 11),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _badge(String text, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: color,
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
}

class _ExistingCopyCard extends StatelessWidget {
  const _ExistingCopyCard({
    required this.item,
    required this.onDelete,
    required this.onRetry,
  });

  final DownloadedItem item;
  final VoidCallback onDelete;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final status = switch (item.status) {
      'completed' => 'Downloaded',
      'downloading' => 'Downloading',
      'queued' || 'starting' => 'Queued',
      'paused' => 'Paused',
      'error' => 'Failed',
      _ => item.status,
    };
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF262626),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Row(
        children: [
          const Icon(Icons.download_done, color: kPrimaryAccent, size: 20),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${DownloadCoordinator.sourceLabel(item)}'
                  '${item.quality == null ? '' : ' · ${item.quality}'}',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  status,
                  style: TextStyle(
                    color: item.isFailed ? Colors.redAccent : kTextMuted,
                    fontSize: 11.5,
                  ),
                ),
              ],
            ),
          ),
          if (onRetry != null)
            TextButton(
              onPressed: onRetry,
              child: const Text('Retry', style: TextStyle(fontSize: 12)),
            ),
          TextButton(
            onPressed: onDelete,
            child: const Text(
              'Delete',
              style: TextStyle(color: Colors.redAccent, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}

class _LoadingBlock extends StatelessWidget {
  const _LoadingBlock(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 22),
        child: Center(
          child: Text(
            text,
            style: const TextStyle(color: kTextMuted, fontSize: 12),
          ),
        ),
      );
}

class _EmptyBlock extends StatelessWidget {
  const _EmptyBlock(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 22),
        child: Center(
          child: Text(
            text,
            style: const TextStyle(color: kTextMuted, fontSize: 12.5),
            textAlign: TextAlign.center,
          ),
        ),
      );
}

class _ErrorBlock extends StatelessWidget {
  const _ErrorBlock({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Column(
        children: [
          Text(
            message,
            style: const TextStyle(color: Colors.white70, fontSize: 12.5),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          TextButton(onPressed: onRetry, child: const Text('Retry')),
        ],
      ),
    );
  }
}
