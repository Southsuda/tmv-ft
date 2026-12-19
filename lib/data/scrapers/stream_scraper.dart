/// A provider scraper, the way PlayTorrio has one per source.
///
/// PlayTorrio ships ~13 independent scrapers (Cinejoy, VidSrc, Videasy, 4KHDHub,
/// 111477 …), runs them concurrently, and lets every one of them contribute as
/// many streams as it can find. Its `Auto` resolver is one provider among many,
/// not the whole pipeline. This is the same shape: each provider is its own
/// class, [ScraperRegistry] fans them out together, and whatever comes back is
/// merged and ranked by the existing [rankCandidates] gates.
library;

import 'dart:async';

import '../../core/debrid/release_info.dart';
import '../../core/debrid/resolver_client.dart';
import '../../shared/logger.dart';

/// What a scraper needs to look a title up.
class ScrapeRequest {
  const ScrapeRequest({
    required this.tmdbId,
    required this.type,
    this.season,
    this.episode,
    this.imdbId,

    /// Already known to the caller (the player has both). Providers that
    /// otherwise spend a round trip looking them up — movy asks its metadata
    /// host for title/year before it can even build a seed request — can skip
    /// that call when these are set.
    this.title,
    this.year,
  });

  final int tmdbId;

  /// `movie` or `tv`.
  final String type;
  final int? season;
  final int? episode;

  /// Resolved by the caller once and shared by every scraper that wants it,
  /// so a lookup failure costs one TMDB call instead of one per provider.
  final String? imdbId;
  final String? title;
  final String? year;

  bool get isTv => type == 'tv';
}

/// One playable link a scraper found. The title keeps the provider's own
/// release name so the existing parser can read quality and size out of it.
class ScrapedSource {
  const ScrapedSource({
    required this.provider,
    required this.title,
    required this.url,
    this.headers,
    this.mimeType,
    this.scraperId = '',
    this.subtitles = const [],
  });

  final String provider;
  final String title;
  final String url;
  final Map<String, String>? headers;
  final String? mimeType;

  /// Subtitle files the provider attached to this stream, if any. Merged
  /// into the player's subtitle menu like the embed player does.
  final List<({String lang, String url})> subtitles;

  /// Id of the scraper that produced this row (`cinejoy`, `cinemaos`, …),
  /// stamped by [ScraperRegistry] at merge time. Pickers order provider
  /// sections by the canonical (embed-server) fetch order using this —
  /// the display [provider] string alone can't be mapped back reliably.
  final String scraperId;

  ScrapedSource withScraperId(String id) => scraperId == id
      ? this
      : ScrapedSource(
          provider: provider,
          title: title,
          url: url,
          headers: headers,
          mimeType: mimeType,
          scraperId: id,
          subtitles: subtitles,
        );

  /// Name as it appears in the source picker: the provider is visible so a
  /// stream that fails is easy to blame on the right scraper.
  String get displayTitle => '$title · $provider';
}

abstract class StreamScraper {
  /// Stable id, used in logs.
  String get id;

  /// Human name shown in the source list.
  String get label;

  /// Provider keys on an imdb id rather than a tmdb id, so the caller has to
  /// resolve [ScrapeRequest.imdbId] before calling [scrape].
  bool get needsImdb => false;

  Future<List<ScrapedSource>> scrape(ScrapeRequest request);
}

/// Splits a provider's own label into a badge (`4K`, `1080p`, …) and whatever
/// is left (`HDR`, `English`, a release name). Providers label quality
/// inconsistently — `4K HDR`, `1080p | Hindi`, `dcloud` — so the menu needs a
/// single normalised token before it can show an indicator.
({String? badge, String label}) splitQuality(String raw) {
  // CNO labels its servers with raw dimensions — `3832x1604`, `3840x2160`.
  // The height alone is misleading (a 2.39:1 crop is 1604 tall but full 4K),
  // so classify on the width and show a normal badge.
  final dims = RegExp(r'(\d{3,4})\s*[x\u00d7]\s*(\d{3,4})').firstMatch(raw);
  if (dims != null) {
    final w = int.tryParse(dims.group(1)!) ?? 0;
    final h = int.tryParse(dims.group(2)!) ?? 0;
    // Same tiering the parser uses, so the badge and the ranking never disagree.
    final tier = qualityTierForDims(w, h);
    final tag = switch (tier) {
      >= 2160 => '4K',
      >= 1440 => '1440p',
      >= 1080 => '1080p',
      >= 720 => '720p',
      _ => 'SD',
    };
    final rest = raw
        .replaceRange(dims.start, dims.end, '')
        .replaceAll(RegExp(r'[|·]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return (badge: tag, label: rest.length > 24 ? '' : rest);
  }

  const ladder = [
    (r'\b(2160p?|4k|uhd)\b', '4K'),
    (r'\b(1440p?)\b', '1440p'),
    (r'\b(1080p?|fhd)\b', '1080p'),
    (r'\b(720p?)\b', '720p'),
    (r'\b(480p?)\b', '480p'),
    (r'\b(360p?)\b', '360p'),
  ];

  String? badge;
  var rest = raw;
  for (final (pattern, tag) in ladder) {
    final match = RegExp(pattern, caseSensitive: false).firstMatch(rest);
    if (match == null) continue;
    badge = tag;
    rest = rest.replaceRange(match.start, match.end, '');
    break;
  }

  rest = rest
      .replaceAll(RegExp(r'[|·]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  rest = rest.replaceAll(RegExp(r'^[-–—\s]+|[-–—\s]+$'), '').trim();

  // A whole release filename is not a useful second label; the badge is.
  if (rest.length > 24) rest = '';

  return (badge: badge, label: rest);
}

/// Runs every scraper at once and merges what comes back.
///
/// A provider that throws, times out or returns junk contributes nothing —
/// one dead scraper must never take the picker down with it.
class ScraperRegistry {
  /// Position of [scraperId] in the canonical fetch order ([order] is
  /// `kCanonicalScraperOrder`). Unknown/unstamped ids sort last.
  static int canonicalIndexOf(String scraperId, List<String> order) {
    final i = order.indexOf(scraperId);
    return i < 0 ? order.length : i;
  }

  /// Compare two scraper ids by canonical fetch order; ties (same scraper,
  /// or both unknown) fall back to id text for determinism.
  static int compareCanonical(String aId, String bId, List<String> order) {
    final c = canonicalIndexOf(
      aId,
      order,
    ).compareTo(canonicalIndexOf(bId, order));
    return c != 0 ? c : aId.compareTo(bId);
  }

  /// Per-scraper cap applied when the caller doesn't override `perSourceCap`.
  static int _perSourceCap(String id) {
    if (id == 'movy') return 8;
    if (id == 'cinemaos') return 1 << 30; // no practical truncation
    // The hosted embed resolve returns the server's whole walk (already
    // target-limited server-side, best-first); the default cap of 3 would
    // keep only the first provider's rows.
    if (id == 'embed') return 40;
    return 3;
  }

  ScraperRegistry(
    this.scrapers, {
    // 12 s, not 8: Hexa's chain is token → encrypted `images` → decrypt, and an
    // 8 s budget silently dropped it from every source menu.
    this.timeout = const Duration(seconds: 12),
    this.fetchOrder = const [],
  });

  final List<StreamScraper> scrapers;
  final Duration timeout;

  /// Canonical embed fetch order (`kCanonicalScraperOrder`). [rank] puts
  /// earlier scrapers first; empty (tests) keeps score order.
  final List<String> fetchOrder;

  Future<List<ScrapedSource>> scrapeAll(
    ScrapeRequest request, {
    Duration? timeout,
    int? perSourceCap,

    /// Return as soon as this long has passed *and* enough has been found —
    /// waiting for every provider is what made "Finding streams" take 10-12 s
    /// while four perfectly good rows were already in hand.
    Duration? earlyGrace,

    /// How many usable rows make an early return worthwhile.
    int? minCandidates,

    /// Only return early once a row at least this tall is in hand. Untagged
    /// HLS masters count — they are adaptive, not unknown quality.
    int? requireHeight,

    /// Called as each provider finishes (`found` may be 0), so the player can
    /// show "source 12 of 38" while it is still looking.
    void Function(String id, int found)? onSource,

    /// The full merged list, delivered once the *slowest* provider finishes.
    /// An early return must not lose those rows: movy answers at ~13 s and is
    /// the main 4K source, so its streams arrive behind the first play and are
    /// appended to the candidate list rather than dropped.
    void Function(List<ScrapedSource> all)? onLate,

    /// Ids that count as "top" sources for instant start (see
    /// [onInstant]). Effective id per row: its stamped scraperId.
    Set<String> instantSourceIds = const {},

    /// Called once when a scraper contributes the first usable row from
    /// [instantSourceIds]; scrapeAll then completes immediately with the
    /// snapshot in hand (playback can start) while the remaining scrapers
    /// keep running and deliver through [onLate] as they finish.
    void Function()? onInstant,
  }) async {
    if (scrapers.isEmpty) return const [];
    final budget = timeout ?? this.timeout;

    // Same URL twice (two providers relaying one file) is one source.
    final seen = <String>{};
    final merged = <ScrapedSource>[];
    final finished = <String>{};
    final clock = Stopwatch()..start();
    final done = Completer<List<ScrapedSource>>();
    final need = minCandidates ?? 0;
    final grace = earlyGrace ?? Duration.zero;

    void complete() {
      if (!done.isCompleted) done.complete(List<ScrapedSource>.of(merged));
    }

    bool tallEnough() {
      final floor = requireHeight;
      if (floor == null) return true;
      return merged.any(
        (s) => (ReleaseParser.parse(s.title).height ?? floor) >= floor,
      );
    }

    bool ready() => need > 0 && merged.length >= need && tallEnough();

    // The fast providers can all land inside the grace window; without this
    // the early exit would only ever be re-checked when another scraper
    // finishes, i.e. exactly when it is no longer needed.
    if (need > 0) {
      Timer(grace, () {
        if (ready()) complete();
      });
    }

    // Concurrency cap: 43 scrapers finishing in the same instant stack their
    // synchronous CPU work (JSON/b64/decrypt/regex over MB-scale bodies) on
    // the single UI isolate — that burst is what produced ANRs during the
    // searching screen ("input dispatching timed out"). Ten at a time keeps
    // the same order of arrival for the fast sources but spreads the CPU
    // chunks out; the per-scraper budget starts when its slot opens.
    var running = 0;
    final waiters = <Completer<void>>[];
    Future<void> acquire() async {
      if (running < 10) {
        running++;
        return;
      }
      final c = Completer<void>();
      waiters.add(c);
      await c.future;
      running++;
    }

    void release() {
      running--;
      if (waiters.isNotEmpty) waiters.removeAt(0).complete();
    }

    Future<void> _runOne(StreamScraper scraper) async {
      List<ScrapedSource> capped = const [];
      try {
        final found = await scraper.scrape(request).timeout(budget);
        // Per-source cap: the first hits are the best-ranked, and a chatty
        // source must not drown the picker. Movy is exempt — its value is
        // the breadth of its servers, and it pre-sorts best-first. Cinemaos
        // is exempt too: its value is breadth of per-server + per-language
        // streams (English-first); a cap of 3 only ever surfaced the first
        // server's variants.
        final cap = perSourceCap ?? _perSourceCap(scraper.id);
        capped = [
          for (final s in (found.length > cap ? found.sublist(0, cap) : found))
            // Aggregate sources (hosted embed resolve) stamp each row
            // with its true provider id; only fill in our own id when
            // the row carries none, so canonical ranking still works.
            s.scraperId.isEmpty ? s.withScraperId(scraper.id) : s,
        ];
        if (capped.isNotEmpty) {
          log('scraper ${scraper.id}: ${capped.length} stream(s)');
        }
        onSource?.call(scraper.id, capped.length);
      } on TimeoutException {
        log('scraper ${scraper.id}: timed out after ${budget.inSeconds}s');
        onSource?.call(scraper.id, 0);
      } catch (e) {
        log('scraper ${scraper.id}: failed: $e');
        onSource?.call(scraper.id, 0);
      }
      finished.add(scraper.id);
      final added = <ScrapedSource>[];
      for (final source in capped) {
        if (source.url.isEmpty || !seen.add(source.url)) continue;
        merged.add(source);
        added.add(source);
      }
      // Instant top-source start: the first usable row from a top-10
      // source completes the scrape *now* (playback starts), while the
      // stragglers keep running and arrive through onLate. Untagged
      // masters count as tall enough, same as tallEnough().
      if (!done.isCompleted && instantSourceIds.isNotEmpty) {
        final floor = requireHeight ?? 0;
        final qualifies = added.any((s) {
          if (!instantSourceIds.contains(s.scraperId)) return false;
          final h = ReleaseParser.parse(s.title).height;
          return (h ?? floor) >= floor;
        });
        if (qualifies) {
          onInstant?.call();
          complete();
          return;
        }
      }
      if (finished.length == scrapers.length) {
        if (done.isCompleted) {
          onLate?.call(List<ScrapedSource>.of(merged));
        } else {
          complete();
        }
        return;
      }
      // Early return: enough rows in hand and the grace has passed. The
      // stragglers keep running but their rows are not worth another 6 s of
      // black screen — a bad first pick is what the fallback list is for.
      if (ready() && clock.elapsed >= grace) complete();
    }

    for (final scraper in scrapers) {
      unawaited(() async {
        await acquire();
        try {
          await _runOne(scraper);
        } finally {
          release();
        }
      }());
    }

    return done.future;
  }

  /// Merge resolver results with scraped ones, applying the same gates. Used by
  /// the player so a scraped 52 GB remux is rejected exactly like a resolver
  /// one would be.
  List<RankedCandidate> rank(
    List<ScrapedSource> scraped, {
    required RankOptions options,
    Set<String> exclude = const {},
  }) {
    // A scraped URL often only plays with the provider's own Referer/Origin
    // (VidZee's CDN, Rive's mirrors, Movy's shards). `rankCandidates` works on
    // `ResolverStream`, which has no headers field, so they are carried over
    // here — dropping them made a perfectly good scraped stream answer 403 in
    // the player, which is one of the ways a source looked "broken".
    final headers = <String, Map<String, String>?>{};
    final scraperIds = <String, String>{};
    final streams = <ResolverStream>[];
    for (final s in scraped) {
      if (exclude.contains(s.url) || headers.containsKey(s.url)) continue;
      headers[s.url] = s.headers;
      scraperIds[s.url] = s.scraperId;
      streams.add(
        ResolverStream(
          title: '${s.title} [${s.provider}]',
          url: s.url,
          mimeType: s.mimeType,
          subtitles: s.subtitles,
        ),
      );
    }
    if (streams.isEmpty) return const [];
    final ranked = [
      for (final c in rankCandidates(streams, options))
        if (!c.isRejected)
          _withHeaders(
            c,
            headers[c.stream.url],
            scraperIds[c.stream.url] ?? '',
          ),
    ];
    // Fetch order first (embed priority: Cinejoy, FrameX, Movy, …), then
    // English tier, then quality tier, then the ranker's score order.
    // Without the fetch key a 2160p remux from a late source (111477 /
    // 3EyedRaven) outranked every FAST_TIER source purely on score.
    // English still leads *within* one scraper (its dubbed rows sink).
    int tierOf(RankedCandidate c) =>
        (c.info.height == null || c.info.height! >= 1080)
        ? 0
        : (c.info.height! >= 720 ? 1 : 2);
    final decorated = [for (var i = 0; i < ranked.length; i++) (i, ranked[i])];
    decorated.sort((a, b) {
      final ca = canonicalIndexOf(a.$2.scraperId, fetchOrder);
      final cb = canonicalIndexOf(b.$2.scraperId, fetchOrder);
      if (ca != cb) return ca.compareTo(cb);
      final ea = englishRankOf(a.$2.stream.title, a.$2.stream.url);
      final eb = englishRankOf(b.$2.stream.title, b.$2.stream.url);
      if (ea != eb) return ea.compareTo(eb);
      final ta = tierOf(a.$2);
      final tb = tierOf(b.$2);
      if (ta != tb) return ta.compareTo(tb);
      return a.$1.compareTo(b.$1);
    });
    return [for (final d in decorated) d.$2];
  }

  /// Dubs and single-language releases announce themselves in the label or in
  /// the file path (`The_Matrix_Hindi`, `…/tamil/…`, `[Dubbed]`). `multi` is
  /// deliberately absent: a multi-audio file usually carries English too.
  static const _dubTags = [
    'hindi', 'tamil', 'telugu', 'malayalam', 'kannada', 'bengali',
    'marathi', 'punjabi', 'urdu', 'gujarati', 'dubbed', 'italian', 'spanish',
    'french', 'german', 'russian', 'portuguese', 'turkish', 'arabic',
    // Extra single-language dub tags (safe `contains` matches):
    'korean', 'chinese', 'mandarin', 'cantonese', 'japanese', 'thai',
    'vietnamese', 'indonesian', 'malay', 'tagalog', 'filipino', 'persian',
    'hebrew', 'greek', 'ukrainian', 'polish', 'dutch', 'swedish', 'norwegian',
    'danish',
    'finnish',
    'czech',
    'hungarian',
    'romanian',
    'slovak',
    'bulgarian',
    'serbian', 'croatian', 'slovenian',
  ];

  static bool _isNonEnglish(String text) {
    final lower = text.toLowerCase();
    for (final tag in _dubTags) {
      if (lower.contains(tag)) return true;
    }
    return false;
  }

  /// Public alias for callers (pickers, scrapers) sharing the English policy.
  static bool isNonEnglish(String text) => _isNonEnglish(text);

  /// Explicitly-English tag in label or path (`English`, `(en)`, `🇺🇸`, …).
  /// Checked first so an English stream isn't dragged down by a secondary
  /// mention... but a stream tagged `English + Hindi` counts as English too.
  static bool _hasEnglishTag(String lower) {
    if (RegExp(r'\benglish\b').hasMatch(lower)) return true;
    if (RegExp(r'\(en\)|\[en\]|\ben-us\b|\ben_us\b|\ben-gb\b|\ben_gb\b|\beng\b')
        .hasMatch(lower))
      return true;
    if (lower.contains('🇺🇸') || lower.contains('🇬🇧')) return true;
    return false;
  }

  /// Language priority: `0` explicitly-English, `1` neutral (no tag),
  /// `2` non-English. Checks both title and URL, like [_isNonEnglish].
  static int englishRankOf(String title, [String url = '']) {
    final combined = '${title.toLowerCase()} ${url.toLowerCase()}';
    final nonEng = _isNonEnglish(combined);
    final expEng = _hasEnglishTag(combined);
    if (expEng) return 0; // explicitly English (pure or mixed)
    if (nonEng) return 2; // tagged non-English
    return 1; // no language tag
  }

  /// Convenience single-string form.
  static int englishRank(String text) => englishRankOf(text);

  static RankedCandidate _withHeaders(
    RankedCandidate c,
    Map<String, String>? headers,
    String scraperId,
  ) {
    final stamped = c.withScraperId(scraperId);
    if (headers == null || headers.isEmpty) return stamped;
    return RankedCandidate(
      stream: stamped.stream,
      info: stamped.info,
      score: stamped.score,
      headers: headers,
      rejectReason: stamped.rejectReason,
      overCeiling: stamped.overCeiling,
      scraperId: stamped.scraperId,
    );
  }
}

/// Quality tier for fetch-order comparisons: untagged adaptive counts top.
int fetchQualityTier(int? height) =>
    (height == null || height >= 1080) ? 0 : (height >= 720 ? 1 : 2);
