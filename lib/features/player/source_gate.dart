/// Plays a source natively when its embed can be resolved over plain HTTP.
///
/// Two sources work this way today — VidZee and Hexa. Both are WebView embeds
/// whose real API answers a direct HLS URL, so keeping a browser on screen for
/// them would be pure waste.
///
/// The fallback matters as much as the win: if an API changes shape, the gate
/// returns the original embed screen, so a stale extractor costs a slower start
/// and never playback.
library;

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/play_sources.dart';
import '../../data/scrapers/stream_scraper.dart';
import '../../data/tmdb_api.dart';
import '../../shared/logger.dart';
import 'direct_player_screen.dart';

class NativeSourceGate extends StatefulWidget {
  const NativeSourceGate({
    super.key,
    required this.itemId,
    required this.itemType,
    required this.scraper,
    required this.fallbackSource,
    this.season = 1,
    this.episode = 1,
    this.imdbResolver,
  });

  final int itemId;
  final String itemType;
  final int season;
  final int episode;

  /// Called only when [scraper] needs an imdb id and the caller did not have
  /// one available; keeps the TMDB lookup out of every other source's path.
  final Future<String?> Function()? imdbResolver;

  /// The extractor to try.
  final StreamScraper scraper;

  /// The embed to fall back to when the extractor finds nothing.
  final PlaySource fallbackSource;

  @override
  State<NativeSourceGate> createState() => _NativeSourceGateState();
}

class _NativeSourceGateState extends State<NativeSourceGate> {
  late final Future<List<ScrapedSource>> _resolved = _resolve();

  Future<List<ScrapedSource>> _resolve() async {
    final scraper = widget.scraper;
    try {
      String? imdb;
      if (scraper.needsImdb) {
        imdb = await widget.imdbResolver?.call() ?? await _resolveImdb();
        if (imdb == null || imdb.isEmpty) {
          log('${scraper.id} gate: no imdb id for ${widget.itemId}, '
              'falling back to the embed');
          return const [];
        }
      }
      final found = await scraper.scrape(ScrapeRequest(
        tmdbId: widget.itemId,
        type: widget.itemType,
        season: widget.season,
        episode: widget.episode,
        imdbId: imdb,
      ));
      log('${scraper.id} gate: ${found.length} source(s) for '
          '${widget.itemId}/${widget.itemType}');
      return found;
    } catch (e) {
      log('${widget.scraper.id} gate: $e');
      return const [];
    }
  }

  /// Fallback lookup for callers that cannot hand in a resolver (the static
  /// `PlayerScreen.route` has no `ProviderScope` access).
  Future<String?> _resolveImdb() => TmdbApi(TmdbApi.createDio())
      .getImdbId(widget.itemType, widget.itemId);

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<ScrapedSource>>(
      future: _resolved,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Scaffold(
            backgroundColor: kBackgroundDark,
            body: Center(child: CircularProgressIndicator()),
          );
        }
        final found = snap.data ?? const <ScrapedSource>[];
        final best = found.isEmpty ? null : found.first;
        if (best == null) {
          // Nothing extractable from this source. Do NOT jump to its WebView:
          // the registry has 35 more sources, and the embed is supposed to be
          // the last resort. The direct player scrapes everything, and only
          // opens the embed if every one of them is dead.
          log('${widget.scraper.id} gate: nothing extractable — handing over to '
              'the registry before the embed');
          return DirectPlayerScreen(
            itemId: widget.itemId,
            itemType: widget.itemType,
            season: widget.season,
            episode: widget.episode,
            embedFallbackSource: widget.fallbackSource,
          );
        }
        return DirectPlayerScreen(
          itemId: widget.itemId,
          itemType: widget.itemType,
          season: widget.season,
          episode: widget.episode,
          torrentUrl: best.url,
          torrentLabel: best.displayTitle,
          pinnedHeaders: best.headers,
          // Names the source under the loading spinner ("VidZee · 1 of 32")
          // instead of the transport ("HLS").
          embedFallbackSource: widget.fallbackSource,
        );
      },
    );
  }
}
