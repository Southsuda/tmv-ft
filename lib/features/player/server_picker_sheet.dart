/// The server menu as a bottom sheet matching embed-server's server selector
/// design: header with live count + Refresh/Close, horizontal quick-jump source
/// chips, grouped server rows with active checkmark / green verified dot /
/// quality & verified pills, plus available city/web/torrent fallbacks.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/debrid/release_info.dart';
import '../../data/scrapers/source_probe.dart';
import '../../data/scrapers/stream_scraper.dart';
import '../../data/source_settings.dart';

/// What the sheet returns.
sealed class ServerPick {
  const ServerPick();
}

/// Play this exact scraped row.
class ScrapedPick extends ServerPick {
  const ScrapedPick(this.source);

  final ScrapedSource source;
}

/// Resolve through the named city server.
class CityPick extends ServerPick {
  const CityPick(this.server);

  final String server;
}

/// Open the embed-only source in the WebView player.
class WebPick extends ServerPick {
  const WebPick(this.sourceName);

  final String sourceName;
}

/// Open the torrent picker for this title.
class TorrentPick extends ServerPick {
  const TorrentPick();
}

/// Re-run the whole search (bypasses the 10-minute resolve cache).
class RefreshPick extends ServerPick {
  const RefreshPick();
}

/// One city-server row, mirroring the popup menu's data.
class CityServerRow {
  const CityServerRow({
    required this.name,
    required this.available,
    this.hint,
    required this.isCurrent,
  });

  final String name;
  final bool available;
  final String? hint;
  final bool isCurrent;
}

/// One web-source row (embed-only).
class WebSourceRow {
  const WebSourceRow({required this.name, required this.label});

  final String name;
  final String label;
}

enum _RowState { checking, live, dead }

class _SourceGroup {
  _SourceGroup({
    required this.key,
    required this.label,
    required this.scraperId,
    required this.items,
  });

  final String key;
  final String label;
  final String scraperId;
  final List<ScrapedSource> items;
}

Future<ServerPick?> showServerPickerSheet(
  BuildContext context, {
  required Map<String, List<ScrapedSource>> pool,
  required Set<String> liveUrls,
  required String? currentUrl,
  required SourceProbe probe,
  required List<CityServerRow> cityServers,
  required List<WebSourceRow> webSources,
  required bool torrentReady,
  required String torrentLabel,
  Listenable? listenable,
  Map<String, List<ScrapedSource>> Function()? poolProvider,
  Set<String> Function()? verifiedUrlsProvider,
  bool Function()? isDoneProvider,
}) {
  return showModalBottomSheet<ServerPick>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _ServerPickerSheet(
      pool: pool,
      liveUrls: liveUrls,
      currentUrl: currentUrl,
      probe: probe,
      cityServers: cityServers,
      webSources: webSources,
      torrentReady: torrentReady,
      torrentLabel: torrentLabel,
      listenable: listenable,
      poolProvider: poolProvider,
      verifiedUrlsProvider: verifiedUrlsProvider,
      isDoneProvider: isDoneProvider,
    ),
  );
}

class _ServerPickerSheet extends StatefulWidget {
  const _ServerPickerSheet({
    required this.pool,
    required this.liveUrls,
    required this.currentUrl,
    required this.probe,
    required this.cityServers,
    required this.webSources,
    required this.torrentReady,
    required this.torrentLabel,
    this.listenable,
    this.poolProvider,
    this.verifiedUrlsProvider,
    this.isDoneProvider,
  });

  final Map<String, List<ScrapedSource>> pool;
  final Set<String> liveUrls;
  final String? currentUrl;
  final SourceProbe probe;
  final List<CityServerRow> cityServers;
  final List<WebSourceRow> webSources;
  final bool torrentReady;
  final String torrentLabel;
  final Listenable? listenable;
  final Map<String, List<ScrapedSource>> Function()? poolProvider;
  final Set<String> Function()? verifiedUrlsProvider;
  final bool Function()? isDoneProvider;

  @override
  State<_ServerPickerSheet> createState() => _ServerPickerSheetState();
}

class _ServerPickerSheetState extends State<_ServerPickerSheet> {
  static const _panelColor = Color(0xF214151A);
  static const _lineColor = Color(0x1AFFFFFF);
  static const _verifiedGreen = Color(0xFF7FD39A);
  static const _verifiedBadgeText = Color(0xFF9FD6A8);
  static const _verifiedBadgeBg = Color(0x1A78C88C);

  final Map<String, _RowState> _states = {};
  final Map<String, GlobalKey> _groupKeys = {};

  Map<String, List<ScrapedSource>> get _pool =>
      widget.poolProvider?.call() ?? widget.pool;

  Set<String> get _verifiedUrls =>
      widget.verifiedUrlsProvider?.call() ?? widget.liveUrls;

  bool get _isDone => widget.isDoneProvider?.call() ?? true;

  @override
  void initState() {
    super.initState();
    widget.listenable?.addListener(_onExternalUpdate);
    _syncStates();
    _probeAlternates();
  }

  @override
  void dispose() {
    widget.listenable?.removeListener(_onExternalUpdate);
    super.dispose();
  }

  void _onExternalUpdate() {
    if (!mounted) return;
    setState(() => _syncStates());
  }

  void _syncStates() {
    final verified = _verifiedUrls;
    for (final entries in _pool.values) {
      for (final s in entries) {
        if (verified.contains(s.url)) {
          _states[s.url] = _RowState.live;
        } else if (s.url.contains('/relay/')) {
          // Relay URLs are verified server-side via SSE, never probed directly.
          _states.putIfAbsent(s.url, () => _RowState.checking);
        } else {
          _states.putIfAbsent(s.url, () => _RowState.checking);
        }
      }
    }
  }

  Future<void> _probeAlternates() async {
    final jobs = <Future<void>>[];
    final verified = _verifiedUrls;
    for (final entry in _pool.entries) {
      var n = 0;
      for (final s in entry.value) {
        if (verified.contains(s.url) || s.url.contains('/relay/')) continue;
        if (n++ >= 2) break;
        jobs.add(
          widget.probe.isLive(s).then((live) {
            if (!mounted) return;
            setState(() {
              _states[s.url] = live ? _RowState.live : _RowState.dead;
            });
          }),
        );
      }
    }
    if (jobs.isNotEmpty) {
      await Future.wait(jobs);
    }
  }

  int _height(ScrapedSource s) =>
      ReleaseParser.parse(s.title).height ??
      ReleaseParser.parse(s.provider).height ??
      0;

  String _groupLabelFor(ScrapedSource s) {
    final id = s.scraperId.trim();
    if (id.isNotEmpty && id != 'embed') {
      final factory = kScraperFactories[id];
      if (factory != null) return factory().label;
      return id[0].toUpperCase() + id.substring(1);
    }
    return s.provider.isEmpty ? 'Embed Server' : s.provider;
  }

  List<_SourceGroup> _buildGroups(Set<String> verified) {
    final byKey = <String, _SourceGroup>{};
    for (final entry in _pool.entries) {
      for (final s in entry.value) {
        if (_states[s.url] == _RowState.dead) continue;
        final id = s.scraperId.trim();
        final key = (id.isNotEmpty && id != 'embed') ? id : s.provider;
        final group = byKey.putIfAbsent(
          key,
          () => _SourceGroup(
            key: key,
            label: _groupLabelFor(s),
            scraperId: id,
            items: [],
          ),
        );
        if (!group.items.any((x) => x.url == s.url)) {
          group.items.add(s);
        }
      }
    }

    for (final group in byKey.values) {
      group.items.sort((a, b) {
        final av = verified.contains(a.url) ? 1 : 0;
        final bv = verified.contains(b.url) ? 1 : 0;
        if (av != bv) return bv.compareTo(av);
        final byHeight = _height(b).compareTo(_height(a));
        if (byHeight != 0) return byHeight;
        return a.provider.compareTo(b.provider);
      });
    }

    final groups = byKey.values.toList()
      ..sort((a, b) {
        final byOrder = ScraperRegistry.compareCanonical(
          a.scraperId,
          b.scraperId,
          kCanonicalScraperOrder,
        );
        if (byOrder != 0) return byOrder;
        final aFirst = a.items.first;
        final bFirst = b.items.first;
        final aEng = ScraperRegistry.englishRankOf(
          '${a.label} ${aFirst.title}',
          aFirst.url,
        );
        final bEng = ScraperRegistry.englishRankOf(
          '${b.label} ${bFirst.title}',
          bFirst.url,
        );
        if (aEng != bEng) return aEng.compareTo(bEng);
        return a.label.compareTo(b.label);
      });
    return groups;
  }

  void _jumpToGroup(String key) {
    final ctx = _groupKeys[key]?.currentContext;
    if (ctx != null) {
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          alignment: 0.0,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final verified = _verifiedUrls;
    final groups = _buildGroups(verified);
    final totalServers = groups.fold<int>(0, (sum, g) => sum + g.items.length);
    final workingGroups = groups
        .where((g) => g.items.any((s) => verified.contains(s.url)))
        .length;
    final availableCities = widget.cityServers
        .where((c) => c.available)
        .toList();
    final activeGroupKey = groups
        .where((g) => g.items.any((s) => s.url == widget.currentUrl))
        .map((g) => g.key)
        .firstOrNull;
    final hasSecondary =
        availableCities.isNotEmpty ||
        widget.webSources.isNotEmpty ||
        widget.torrentReady;

    final subtitleText = _isDone
        ? '$totalServers ${totalServers == 1 ? 'server' : 'servers'} · $workingGroups working'
        : '$totalServers found';

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.78,
      maxChildSize: 0.94,
      builder: (context, controller) => Material(
        color: _panelColor,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
          side: BorderSide(color: _lineColor),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            // Header bar matching embed-server `.menu-head`
            Container(
              padding: const EdgeInsets.fromLTRB(16, 12, 10, 10),
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: _lineColor)),
              ),
              child: Row(
                children: [
                  const Text(
                    'Servers',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.2,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      subtitleText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: () =>
                        Navigator.of(context).pop(const RefreshPick()),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      backgroundColor: Colors.white.withValues(alpha: 0.04),
                      side: const BorderSide(color: _lineColor),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 0,
                      ),
                      minimumSize: const Size(0, 30),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    icon: const Icon(Icons.refresh, size: 14),
                    label: const Text(
                      'Refresh',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    color: Colors.white54,
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    padding: EdgeInsets.zero,
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),

            // Quick-jump source chips matching `.menu-jump`
            if (groups.isNotEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: const BoxDecoration(
                  border: Border(bottom: BorderSide(color: _lineColor)),
                ),
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (var i = 0; i < groups.length; i++) ...[
                        if (i > 0) const SizedBox(width: 6),
                        _jumpChip(
                          groups[i],
                          active: groups[i].key == activeGroupKey,
                        ),
                      ],
                    ],
                  ),
                ),
              ),

            // Grouped server list matching `.menu-list`
            Expanded(
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(8, 6, 8, 24),
                children: [
                  if (groups.isEmpty && !hasSecondary)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text(
                        'No servers yet. The sources are still being asked.',
                        style: TextStyle(color: Colors.white54, fontSize: 12.5),
                      ),
                    ),
                  for (final g in groups) ...[
                    Container(
                      key: _groupKeys.putIfAbsent(g.key, () => GlobalKey()),
                      padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
                      child: Text(
                        g.label.toUpperCase(),
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.0,
                        ),
                      ),
                    ),
                    for (final s in g.items)
                      _serverRow(context, s, verified.contains(s.url)),
                  ],
                  if (hasSecondary) ...[
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Divider(height: 1, color: _lineColor),
                    ),
                    if (widget.torrentReady) _torrentRow(context),
                    if (availableCities.isNotEmpty) ...[
                      _section('City servers'),
                      for (final c in availableCities) _cityRow(context, c),
                    ],
                    if (widget.webSources.isNotEmpty) ...[
                      _section('Web sources'),
                      for (final w in widget.webSources) _webRow(context, w),
                    ],
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _jumpChip(_SourceGroup group, {required bool active}) {
    return InkWell(
      onTap: () => _jumpToGroup(group.key),
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          color: active
              ? kPrimaryAccent.withValues(alpha: 0.14)
              : Colors.white.withValues(alpha: 0.03),
          border: Border.all(
            color: active
                ? kPrimaryAccent.withValues(alpha: 0.40)
                : _lineColor,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              group.label,
              style: TextStyle(
                color: active ? kPrimaryAccent : Colors.white70,
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
              ),
            ),
            const SizedBox(width: 5),
            Text(
              '${group.items.length}',
              style: TextStyle(
                color: active
                    ? kPrimaryAccent.withValues(alpha: 0.8)
                    : Colors.white38,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _serverRow(BuildContext context, ScrapedSource s, bool isVerified) {
    final isCurrent = s.url == widget.currentUrl;
    final q = splitQuality(s.title);
    final rawTitle = s.title.trim();
    final qualityBadge =
        q.badge ??
        (rawTitle.isNotEmpty && rawTitle.toLowerCase() != 'auto'
            ? rawTitle
            : null);
    final note = isVerified ? 'verified before playback' : 'not verified yet';

    return InkWell(
      onTap: () => Navigator.of(context).pop(ScrapedPick(s)),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          color: isCurrent
              ? kPrimaryAccent.withValues(alpha: 0.14)
              : Colors.transparent,
        ),
        child: Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: Center(
                child: isCurrent
                    ? const Icon(Icons.check, size: 15, color: kPrimaryAccent)
                    : Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isVerified ? _verifiedGreen : Colors.white24,
                          boxShadow: isVerified
                              ? const [
                                  BoxShadow(
                                    color: Color(0x247FD39A),
                                    spreadRadius: 2,
                                  ),
                                ]
                              : null,
                        ),
                      ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    s.provider,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isCurrent ? kPrimaryAccent : Colors.white,
                      fontSize: 13,
                      fontWeight: isCurrent ? FontWeight.w600 : FontWeight.w400,
                    ),
                  ),
                  const SizedBox(height: 1),
                  Text(
                    note,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white54, fontSize: 11),
                  ),
                ],
              ),
            ),
            if (qualityBadge != null || isVerified) ...[
              const SizedBox(width: 8),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (qualityBadge != null)
                    _pill(
                      qualityBadge,
                      textColor: kPrimaryAccent,
                      bgColor: kPrimaryAccent.withValues(alpha: 0.14),
                    ),
                  if (qualityBadge != null && isVerified)
                    const SizedBox(width: 4),
                  if (isVerified)
                    _pill(
                      'verified',
                      textColor: _verifiedBadgeText,
                      bgColor: _verifiedBadgeBg,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _pill(
    String text, {
    required Color textColor,
    required Color bgColor,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: textColor,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
        ),
      ),
    );
  }

  Widget _section(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
    child: Text(
      label,
      style: const TextStyle(
        color: Colors.white54,
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
        letterSpacing: 1.0,
      ),
    ),
  );

  Widget _cityRow(BuildContext context, CityServerRow c) {
    final name = c.name[0].toUpperCase() + c.name.substring(1);
    return ListTile(
      dense: true,
      enabled: c.available,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
      leading: c.isCurrent
          ? const Icon(Icons.check, size: 15, color: kPrimaryAccent)
          : const SizedBox(width: 15),
      title: Text(
        name,
        style: TextStyle(
          color: c.isCurrent ? kPrimaryAccent : Colors.white,
          fontWeight: c.isCurrent ? FontWeight.w600 : FontWeight.normal,
          fontSize: 13,
        ),
      ),
      trailing: c.hint != null
          ? Text(
              c.hint!,
              style: const TextStyle(fontSize: 10.5, color: Colors.white54),
            )
          : null,
      onTap: c.available
          ? () => Navigator.of(context).pop(CityPick(c.name))
          : null,
    );
  }

  Widget _webRow(BuildContext context, WebSourceRow w) => ListTile(
    dense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
    leading: const Icon(Icons.language, size: 15, color: Colors.white54),
    title: Text(
      w.label,
      style: const TextStyle(color: Colors.white, fontSize: 13),
    ),
    trailing: const Text(
      'embed',
      style: TextStyle(fontSize: 10.5, color: Colors.white54),
    ),
    onTap: () => Navigator.of(context).pop(WebPick(w.name)),
  );

  Widget _torrentRow(BuildContext context) => ListTile(
    dense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1),
    leading: const Icon(
      Icons.download_for_offline_outlined,
      size: 16,
      color: kPrimaryAccent,
    ),
    title: Text(
      widget.torrentLabel,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(color: Colors.white, fontSize: 13),
    ),
    onTap: () => Navigator.of(context).pop(const TorrentPick()),
  );
}
