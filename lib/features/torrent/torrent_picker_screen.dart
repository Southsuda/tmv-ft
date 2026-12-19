/// The torrent picker: what Play opens when the torrent source is enabled.
///
/// Two modes, because the user asked for both behaviours:
///   * **fresh play** → search Torrentio + Knaben, list what came back, let the
///     user judge it by size / quality / seeders before committing a 20 GB
///     download's worth of bandwidth to it;
///   * **resume** (a torrent was used for this title before) → skip the list,
///     go straight back into that swarm at the saved position, with one tap out
///     to "Choose another".
///
/// The list is deliberately not auto-played even when sorted best-first: with
/// torrents the first row can be a 4K remux of a CAM, and the whole point of
/// this screen is that the user decides.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../core/providers.dart';
import '../../data/torrent/torrent_catalog.dart';
import '../../data/torrent/torrent_memory.dart';
import '../../data/models/download_item.dart';
import '../../data/torrent/torrent_release.dart';
import '../../data/torrent/torrserver.dart';
import '../../core/tv_abi.dart';
import '../../services/download_coordinator.dart';
import '../../shared/logger.dart';
import '../../shared/tv_widgets.dart';
import '../downloads/direct_download_sheet.dart';
import '../player/direct_player_screen.dart';
import '../downloads/downloads_screen.dart';

/// Debug hooks, in the same style as the other demo defines in this app so a
/// verification run can drive the torrent path from the command line:
///
///   `--dart-define=TORRENT_DEMO=true`       Play opens the picker even when the
///                                           setting is off (the warning gate is
///                                           verified by hand, once).
///   `--dart-define=TORRENT_DEMO_PICK=2160p` auto-select the first release whose
///                                           title contains this substring.
const bool kTorrentDemo = bool.fromEnvironment('TORRENT_DEMO');
const String kTorrentDemoPick = String.fromEnvironment('TORRENT_DEMO_PICK');

class TorrentPickerScreen extends ConsumerStatefulWidget {
  const TorrentPickerScreen({
    super.key,
    required this.itemId,
    required this.itemType,
    this.season = 1,
    this.episode = 1,
    this.resume,
    this.isDownloadMode = false,
    this.title,
    this.posterPath,
    this.episodeTitle,
  });

  final int itemId;
  final String itemType;
  final int season;
  final int episode;

  /// Remembered release to resume straight into. Null means "search".
  final TorrentRelease? resume;
  final bool isDownloadMode;
  final String? title;
  final String? posterPath;
  final String? episodeTitle;

  @override
  ConsumerState<TorrentPickerScreen> createState() =>
      _TorrentPickerScreenState();
}

class _TorrentPickerScreenState extends ConsumerState<TorrentPickerScreen> {
  final TorrentCatalog _catalog = TorrentCatalog();

  bool _searching = true;
  String? _error;
  List<TorrentRelease> _all = const [];
  List<String> _sources = const [];
  List<String> _failures = const [];

  String _title = '';
  String _year = '';

  TorrentSort _sort = TorrentSort.seeders;
  int _minSeeders = 5;
  bool _includeSubtitles = true;
  String _subtitleLang = 'English';

  /// The release currently being resolved (engine start → metadata → file pick).
  TorrentRelease? _resolving;
  String _progress = '';

  bool _showList = false;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(playbackSettingsProvider);
    _minSeeders = settings.torrentMinSeeders;
    _sort = _parseSort(settings.torrentSort);
    _subtitleLang = settings.subtitleLang;
    final resume = widget.resume;
    if (resume != null && !widget.isDownloadMode) {
      // Resume: straight into the swarm, list available behind one tap.
      _searching = false;
      WidgetsBinding.instance.addPostFrameCallback((_) => _resolve(resume));
    } else {
      _showList = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _search());
    }
  }

  static TorrentSort _parseSort(String raw) => switch (raw) {
        'sizeAsc' => TorrentSort.sizeAsc,
        'sizeDesc' => TorrentSort.sizeDesc,
        'quality' => TorrentSort.quality,
        _ => TorrentSort.seeders,
      };

  String? _resolvingHash;

  Future<void> _search() async {
    setState(() {
      _searching = true;
      _error = null;
    });
    final repo = ref.read(movieRepoProvider);
    var imdbId = ref.read(_imdbIdCache)[widget.itemId];
    try {
      if (_title.isEmpty && widget.title != null && widget.title!.isNotEmpty) {
        _title = widget.title!;
      }
      if (_title.isEmpty) {
        final details = await repo.getDetails(widget.itemId, widget.itemType);
        _title = details.displayTitle;
        _year = details.displayYear;
      }
      imdbId ??= await repo.getImdbId(widget.itemId, widget.itemType);
      if (imdbId != null) ref.read(_imdbIdCache)[widget.itemId] = imdbId;
    } catch (e) {
      // Details only improve the query; the search can still run on the title.
      log('torrent picker: details/imdb lookup failed: $e');
    }

    try {
      final result = await _catalog.search(
        itemType: widget.itemType,
        title: _title,
        imdbId: imdbId,
        year: _year,
        season: widget.season,
        episode: widget.episode,
      );
      if (!mounted) return;
      setState(() {
        _all = result.releases;
        _sources = result.sources;
        _failures = result.failures;
        _searching = false;
        _error = result.allFailed
            ? 'Could not reach the torrent index. ${result.failures.join(' · ')}'
            : null;
      });
      if (kTorrentDemoPick.isNotEmpty && _visible.isNotEmpty) {
        final needle = kTorrentDemoPick.toLowerCase();
        final match = _visible.firstWhere(
          (r) => '${r.displayTitle} ${r.qualityLabel ?? ''}'
              .toLowerCase()
              .contains(needle),
          orElse: () => _visible.first,
        );
        log('torrent picker: demo auto-pick "${match.displayTitle}" '
            '(${match.qualityLabel ?? '?'}, ${match.seeders ?? 0} seeders)');
        unawaited(_resolve(match));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _error = 'Torrent search failed: $e';
      });
    }
  }

  /// Engine start → magnet → metadata → file → stream URL → player.
  ///
  /// Every wait reports what it is doing: torrent metadata takes seconds and
  /// comes from strangers, so a silent spinner reads as a hang.
  Future<void> _startDownload(TorrentRelease release) async {
    final coordinator = ref.read(downloadCoordinatorProvider);
    final existing = coordinator.existingFor(
      tmdbId: widget.itemId,
      mediaType: widget.itemType,
      season: widget.itemType == 'tv' ? widget.season : null,
      episode: widget.itemType == 'tv' ? widget.episode : null,
    );
    if (existing != null) {
      if (!mounted) return;
      await _blockDuplicate(existing);
      return;
    }

    final id = DownloadCoordinator.buildId(
      tmdbId: widget.itemId,
      mediaType: widget.itemType,
      season: widget.itemType == 'tv' ? widget.season : null,
      episode: widget.itemType == 'tv' ? widget.episode : null,
    );

    final item = DownloadedItem(
      id: id,
      tmdbId: widget.itemId,
      mediaType: widget.itemType,
      title: _title.isNotEmpty ? _title : (widget.title ?? 'Media ${widget.itemId}'),
      posterPath: widget.posterPath,
      season: widget.itemType == 'tv' ? widget.season : null,
      episode: widget.itemType == 'tv' ? widget.episode : null,
      episodeTitle: widget.episodeTitle,
      downloadedAt: DateTime.now().millisecondsSinceEpoch,
      quality: release.qualityLabel,
      fileSizeLabel: release.sizeLabel,
      torrentHash: release.infoHash,
      magnetUri: release.magnetUri,
      status: 'queued',
    );

    unawaited(ref.read(torrentDownloadManagerProvider).startDownload(
      item,
      imdbId: ref.read(_imdbIdCache)[widget.itemId],
      preferredSubtitleLang: _subtitleLang,
      includeSubtitles: _includeSubtitles,
    ));

    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => const DownloadsScreen(),
      ),
    );
  }

  Future<void> _blockDuplicate(DownloadedItem existing) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text(
          'Already downloaded',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        content: Text(
          '${DownloadCoordinator.sourceLabel(existing)}'
          '${existing.quality == null ? '' : ' · ${existing.quality}'} already '
          'exists on this device. Delete it to download a different version.',
          style: const TextStyle(color: Colors.white70, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text(
              'Cancel',
              style: TextStyle(color: Colors.white60),
            ),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const DownloadsScreen(),
                ),
              );
            },
            child: const Text('Open Downloads'),
          ),
        ],
      ),
    );
  }

  Future<void> _openVidVault() async {
    final started = await showDirectDownloadSheet(
      context: context,
      itemId: widget.itemId,
      itemType: widget.itemType,
      title: _title.isNotEmpty ? _title : widget.title,
      posterPath: widget.posterPath,
      season: widget.season,
      episode: widget.episode,
      episodeTitle: widget.episodeTitle,
    );
    if (started == true && mounted) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => const DownloadsScreen(),
        ),
      );
    }
  }

  Future<void> _resolve(TorrentRelease release) async {
    setState(() {
      _resolving = release;
      _error = null;
      _progress = 'Starting torrent engine…';
    });

    final engine = TorrentEngine.instance;
    try {
      await engine.ensureStarted();
      if (!mounted) return;
      setState(() => _progress = 'Fetching torrent metadata & peers…');

      final hash = await engine.addMagnet(release.magnetUri,
          title: release.displayTitle);
      _resolvingHash = hash;
      final files = await engine.waitForFiles(
        hash,
        onProgress: (stats) {
          if (!mounted) return;
          setState(() => _progress = stats.activePeers > 0
              ? 'Connecting to swarm peers… (${stats.activePeers} active)'
              : 'Fetching torrent metadata & peers…');
        },
      );
      if (!mounted) return;

      setState(() => _progress = 'Selecting the video file…');
      final file = pickTorrentFile(
        files,
        hintName: release.fileName,
        season: widget.itemType == 'tv' ? widget.season : null,
        episode: widget.itemType == 'tv' ? widget.episode : null,
      );
      final url = engine.streamUrl(hash, file.id);
      log('torrent picker: playing $hash file #${file.id} "${file.name}" '
          '(${file.sizeLabel}) from ${release.provider}');

      final memory = await TorrentMemory.create();
      await memory.remember(
        release,
        itemType: widget.itemType,
        itemId: widget.itemId,
        season: widget.season,
        episode: widget.episode,
      );

      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(
          builder: (_) => DirectPlayerScreen(
            itemId: widget.itemId,
            itemType: widget.itemType,
            season: widget.season,
            episode: widget.episode,
            torrentUrl: url.toString(),
            torrentHash: hash,
            torrentLabel: release.qualityLabel == null
                ? 'Torrent · ${release.provider}'
                : 'Torrent · ${release.qualityLabel} · ${release.provider}',
            torrentRelease: release,
          ),
        ),
      );
    } on TorrentEngineException catch (e) {
      await TorrentEngine.instance.drop(_resolvingHash ?? '');
      if (!mounted) return;
      setState(() {
        _resolving = null;
        _error = e.message;
        _showList = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _resolving = null;
        _error = 'Could not start this torrent: $e';
        _showList = true;
      });
    }
  }

  List<TorrentRelease> get _visible {
    final filtered = applyTorrentFilters(
      _all,
      minSeeders: _minSeeders,
      maxHeight: null,
      maxSizeGb: null,
    );
    return sortReleases(filtered, _sort);
  }

  void _useStreamsInstead() {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => DirectPlayerScreen(
          itemId: widget.itemId,
          itemType: widget.itemType,
          season: widget.season,
          episode: widget.episode,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Absent, not broken: on an ABI with no TorrServer binary the picker states
    // the reason instead of trying to spawn an engine that cannot run (§4 row 25).
    if (ref.watch(torrentEngineBlockedProvider)) {
      final abi = ref.watch(deviceAbiProvider);
      return Scaffold(
        backgroundColor: kBackgroundDark,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: TvUnavailableNote(
                  title: 'Torrents are not available on this device',
                  reason: torrentUnavailableReason(abi),
                  icon: Icons.cloud_off,
                ),
              ),
            ),
          ),
        ),
      );
    }
    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _header(),
            if (_error != null) _errorBanner(_error!),
            if (_resolving != null)
              Expanded(child: _resolvingBody(_resolving!))
            else if (_searching)
              const Expanded(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      SizedBox(height: 14),
                      Text('Searching torrents…',
                          style: TextStyle(color: kTextMuted, fontSize: 13)),
                    ],
                  ),
                ),
              )
            else
              Expanded(child: _listBody()),
            _footer(),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    final subtitle = widget.itemType == 'tv'
        ? 'S${widget.season}E${widget.episode}'
        : _year;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 12, 8),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      widget.isDownloadMode ? 'DOWNLOAD TORRENT' : 'TORRENT',
                      style: TextStyle(
                        color: kPrimaryAccent,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.2,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _sources.isEmpty ? 'P2P' : _sources.join(' + '),
                      style: const TextStyle(color: kTextMuted, fontSize: 10),
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  _title.isEmpty ? 'Torrents' : '$_title${subtitle.isEmpty ? '' : '  ·  $subtitle'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontFamily: 'SFProDisplay',
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          if (!_searching && _resolving == null)
            Text(
              '${_visible.length} release${_visible.length == 1 ? '' : 's'}',
              style: const TextStyle(color: kTextMuted, fontSize: 11),
            ),
        ],
      ),
    );
  }

  Widget _errorBanner(String message) => Container(
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: Colors.orange.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(kRadiusCard),
          border: Border.all(color: Colors.orangeAccent.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            const Icon(Icons.warning_amber_rounded,
                color: Colors.orangeAccent, size: 18),
            const SizedBox(width: 10),
            Expanded(
              child: Text(message,
                  style: const TextStyle(color: Colors.white70, fontSize: 12)),
            ),
            if (!_searching)
              TextButton(
                onPressed: () => setState(() {
                  _error = null;
                  _search();
                }),
                child: const Text('Retry', style: TextStyle(fontSize: 12)),
              ),
          ],
        ),
      );

  Widget _resolvingBody(TorrentRelease release) => Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(height: 18),
              Text(
                _progress,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Text(
                release.displayTitle,
                textAlign: TextAlign.center,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: kTextMuted, fontSize: 11),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton(
                    onPressed: () {
                      unawaited(TorrentEngine.instance.drop(_resolvingHash ?? ''));
                      setState(() {
                        _resolving = null;
                        _showList = true;
                        _error = null;
                      });
                      if (_all.isEmpty) unawaited(_search());
                    },
                    child: const Text('Choose another',
                        style: TextStyle(fontSize: 12)),
                  ),
                  if (!widget.isDownloadMode) ...[
                    const SizedBox(width: 10),
                    OutlinedButton(
                      onPressed: _useStreamsInstead,
                      child:
                          const Text('Use streams', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      );

  Widget _listBody() {
    final directEnabled = ref
            .read(sourceConfigProvider)
            .asData
            ?.value
            .vidvaultEnabled ??
        true;
    if (!widget.isDownloadMode || !directEnabled) return _torrentsBody();
    return Column(
      children: [
        _vidvaultCard(),
        Expanded(child: _torrentsBody()),
      ],
    );
  }

  Widget _vidvaultCard() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
      child: Material(
        color: const Color(0xFF262626),
        borderRadius: BorderRadius.circular(kRadiusCard),
        child: InkWell(
          borderRadius: BorderRadius.circular(kRadiusCard),
          onTap: () => unawaited(_openVidVault()),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                const Icon(Icons.bolt, color: kPrimaryAccent, size: 20),
                const SizedBox(width: 10),
                const Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Direct download',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      SizedBox(height: 2),
                      Text(
                        'VidVault · 360p / 720p / 1080p',
                        style: TextStyle(color: kTextMuted, fontSize: 11),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right, color: kTextMuted, size: 20),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _torrentsBody() {
    if (_all.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.cloud_off, color: kTextMuted, size: 30),
              const SizedBox(height: 12),
              Text(
                _failures.isEmpty
                    ? 'No torrents found for this title.'
                    : 'No torrents found. ${_failures.join(' · ')}',
                textAlign: TextAlign.center,
                style: const TextStyle(color: kTextMuted, fontSize: 13),
              ),
              if (!widget.isDownloadMode) ...[
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: _useStreamsInstead,
                  child: const Text('Use streams instead'),
                ),
              ],
            ],
          ),
        ),
      );
    }

    final visible = _visible;
    return Column(
      children: [
        _filterRow(),
        if (!_showList)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Resuming from your last torrent.',
                    style: const TextStyle(color: kTextMuted, fontSize: 12),
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _showList = true),
                  child: const Text('Choose another', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
            itemCount: visible.length,
            separatorBuilder: (_, __) => const Divider(
                height: 1, thickness: 0.6, color: kDivider),
            itemBuilder: (_, i) => _row(visible[i]),
          ),
        ),
      ],
    );
  }

  Widget _subtitleChip() => InkWell(
        onTap: _pickSubtitleLanguage,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
          decoration: BoxDecoration(
            color: _includeSubtitles
                ? kPrimaryAccent.withValues(alpha: 0.18)
                : Colors.white10,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _includeSubtitles ? kPrimaryAccent : Colors.white24,
              width: 0.9,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _includeSubtitles
                    ? Icons.subtitles
                    : Icons.subtitles_off_outlined,
                size: 13,
                color: _includeSubtitles ? Colors.white : Colors.white60,
              ),
              const SizedBox(width: 5),
              Text(
                _includeSubtitles ? 'Subtitles: $_subtitleLang' : 'Subtitles: Off',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: _includeSubtitles ? Colors.white : Colors.white60,
                ),
              ),
              const SizedBox(width: 3),
              const Icon(Icons.arrow_drop_down, size: 14, color: Colors.white70),
            ],
          ),
        ),
      );

  Future<void> _pickSubtitleLanguage() async {
    const commonLanguages = [
      'English',
      'Indonesian',
      'Spanish',
      'French',
      'German',
      'Italian',
      'Portuguese',
      'Arabic',
      'Russian',
      'Hindi',
      'Chinese',
      'Japanese',
      'Korean',
      'Turkish',
      'Vietnamese',
      'Dutch',
      'Greek',
      'Polish',
    ];

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Row(
                  children: [
                    const Icon(Icons.subtitles, color: kPrimaryAccent, size: 20),
                    const SizedBox(width: 10),
                    const Text(
                      'Download Subtitles',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                    const Spacer(),
                    Switch(
                      value: _includeSubtitles,
                      activeColor: kPrimaryAccent,
                      onChanged: (val) {
                        setSheetState(() => _includeSubtitles = val);
                        setState(() => _includeSubtitles = val);
                      },
                    ),
                  ],
                ),
              ),
              const Divider(color: Colors.white12),
              if (!_includeSubtitles)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24, horizontal: 20),
                  child: Text(
                    'Subtitles will not be downloaded with this release.',
                    style: TextStyle(color: Colors.white60, fontSize: 13),
                  ),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: commonLanguages.length,
                    itemBuilder: (ctx, i) {
                      final lang = commonLanguages[i];
                      final isSelected =
                          lang.toLowerCase() == _subtitleLang.toLowerCase();
                      return ListTile(
                        dense: true,
                        title: Text(
                          lang,
                          style: TextStyle(
                            color: isSelected ? Colors.white : Colors.white70,
                            fontWeight:
                                isSelected ? FontWeight.bold : FontWeight.normal,
                          ),
                        ),
                        trailing: isSelected
                            ? const Icon(Icons.check,
                                color: kPrimaryAccent, size: 20)
                            : null,
                        onTap: () {
                          setState(() {
                            _subtitleLang = lang;
                            _includeSubtitles = true;
                          });
                          Navigator.of(ctx).pop();
                        },
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filterRow() => Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _subtitleChip(),
                    const SizedBox(width: 8),
                    for (final n in const [0, 5, 20, 100])
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text(n == 0 ? 'All' : '$n+ seeders',
                              style: const TextStyle(fontSize: 11)),
                          selected: _minSeeders == n,
                          onSelected: (_) => setState(() => _minSeeders = n),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            PopupMenuButton<TorrentSort>(
              color: kBackgroundCard,
              tooltip: 'Sort',
              initialValue: _sort,
              onSelected: (s) => setState(() => _sort = s),
              itemBuilder: (_) => [
                for (final entry in kTorrentSortLabels.entries)
                  PopupMenuItem(
                    value: entry.key,
                    child: Text(entry.value,
                        style: const TextStyle(fontSize: 13)),
                  ),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                child: Row(
                  children: [
                    const Icon(Icons.sort, color: kTextMuted, size: 16),
                    const SizedBox(width: 4),
                    Text(kTorrentSortLabels[_sort] ?? 'Sort',
                        style: const TextStyle(color: kTextMuted, fontSize: 11)),
                  ],
                ),
              ),
            ),
          ],
        ),
      );

  Widget _row(TorrentRelease r) {
    final dead = r.isDead;
    final badges = <Widget>[
      if (r.qualityLabel != null) _badge(r.qualityLabel!, kPrimaryAccent),
      if (r.hdr) _badge('HDR', kPrimaryAccent),
      if (r.dolbyVision) _badge('DV', kPrimaryAccent),
      if (r.remux) _badge('REMUX', Colors.orangeAccent),
    ];
    return Opacity(
      opacity: dead ? 0.42 : 1,
      child: InkWell(
        onTap: dead
            ? null
            : () {
                if (widget.isDownloadMode) {
                  unawaited(_startDownload(r));
                } else {
                  _resolvingHash = null;
                  unawaited(_resolve(r));
                }
              },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 62,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ...badges,
                    const SizedBox(height: 4),
                    Text(
                      r.sizeLabel,
                      style: const TextStyle(color: Colors.white70, fontSize: 10),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r.displayTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: Colors.white, fontSize: 12.5),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      dead
                          ? '${r.provider} · 0 seeders · may not start'
                          : '${r.provider} · ${r.seeders ?? '?'} seeders',
                      style: TextStyle(
                        color: dead ? Colors.orangeAccent : kTextMuted,
                        fontSize: 10.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              if (!widget.isDownloadMode)
                IconButton(
                  icon: const Icon(Icons.download_for_offline_outlined, color: Colors.white60, size: 20),
                  tooltip: 'Download offline',
                  onPressed: dead ? null : () => unawaited(_startDownload(r)),
                ),
              Icon(
                dead
                    ? Icons.block
                    : (widget.isDownloadMode
                        ? Icons.download_for_offline
                        : Icons.play_circle_outline),
                color: dead ? kTextMuted : Colors.white70,
                size: 22,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _badge(String label, Color color) => Container(
        margin: const EdgeInsets.only(bottom: 2),
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Text(label,
            style:
                TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w600)),
      );

  Widget _footer() => Container(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: kDivider, width: 0.6)),
        ),
        child: Row(
          children: [
            const Icon(Icons.warning_amber_rounded,
                color: Colors.orangeAccent, size: 14),
            const SizedBox(width: 6),
            const Expanded(
              child: Text(
                'P2P: your IP is visible to other peers and your ISP may send notices.',
                style: TextStyle(color: kTextMuted, fontSize: 10),
              ),
            ),
            if (!widget.isDownloadMode)
              TextButton(
                onPressed: _useStreamsInstead,
                child: const Text('Use streams', style: TextStyle(fontSize: 11)),
              ),
          ],
        ),
      );
}

/// IMDb-id cache for the picker. Details already fetches the id for the player;
/// re-fetching it on every picker open would add a round trip to a screen whose
/// whole job is to be fast.
final _imdbIdCache = Provider<Map<int, String>>((ref) => {});
