/// Hedy/super feeds from the all-in-one RB relay API (`embed.tush.my.id`).
///
/// Why this exists: RB's `/hedy/` CDN refuses a plain player (segments answer
/// `401 Basic`) and its `/super/` playlist is only served behind a signed path,
/// so both used to need either RB's own web player or a local signing proxy.
/// The relay API already does that work server-side and hands back a **plain
/// HLS playlist** for every feed:
///
///   GET {base}/matches/{matchId}/streams?sportType=…&maxFeeds=50&relayBase={base}
///   → { "hedy": [{name, kind, relayUrl, …}], "super": […], "hls": […] }
///
/// Those `relayUrl`s play in the native engine — no WebView, no `rb-session`,
/// no CSL rewriting on the device. This service is additive: it *prepends*
/// relay feeds to whatever `RbLiveService` resolves, so the direct/web-player
/// paths stay as fallbacks when the API is unreachable.
library;

import 'dart:async';
import 'dart:convert';

import '../../models/sports/sports_models.dart';
import '../../shared/logger.dart';
import 'rblive_service.dart' show DioRbFetcher, RbFetch, languageFromName;

class RbRelayService {
  RbRelayService({RbFetch? fetch, List<String>? bases})
    : _fetch = fetch ?? DioRbFetcher().call,
      _bases = bases ?? defaultBases;

  final RbFetch _fetch;
  final List<String> _bases;

  /// Tried in order until one answers. The tunnel is token-managed, so the
  /// host may move — never pin anything below the apex.
  static const List<String> defaultBases = ['https://embed.tush.my.id'];

  /// Feed kinds in the order they are offered: the relay's own `/hedy/` and
  /// `/super/` first (they are the feeds a plain player cannot reach), then
  /// direct HLS.
  static const List<String> kinds = ['hedy', 'super', 'hls'];

  /// Resolve every relay feed of a match.
  ///
  /// Feeds the relay could not sign are skipped (the API only returns
  /// `relayUrl` after a successful resolution); feeds whose playlist does not
  /// answer are kept but marked `playable: false` with the reason, matching
  /// `RbLiveService`'s contract so the sheet can explain itself.
  Future<List<SportStreamSource>> fetchFeeds({
    required int matchId,
    required int sportType,
    int maxFeeds = 50,
  }) async {
    final payload = await _request(matchId, sportType, maxFeeds);
    if (payload == null) return const [];

    final out = <SportStreamSource>[];
    for (final kind in kinds) {
      final list = payload[kind];
      if (list is! List) continue;
      for (final raw in list) {
        if (raw is! Map) continue;
        final relayUrl = _string(raw['relayUrl']) ?? _string(raw['url']);
        if (relayUrl == null || relayUrl.isEmpty) continue;
        final feedName = _string(raw['name'])?.trim();
        out.add(
          SportStreamSource(
            name: (feedName == null || feedName.isEmpty) ? '$kind feed' : feedName,
            url: relayUrl,
            language: languageFromName(feedName ?? ''),
            matchId: matchId,
            sportType: sportType,
          ),
        );
        if (out.length >= maxFeeds) break;
      }
      if (out.length >= maxFeeds) break;
    }
    if (out.isEmpty) {
      log('sports: rbRelay match $matchId has no relay feeds');
      return const [];
    }

    final results = await _mapLimit<SportStreamSource, _Checked>(
      out,
      6,
      (s) async => _Checked(s, await _probe(s.url)),
    );

    final checked = results.whereType<_Checked>().toList(growable: false);
    final playable = checked.where((c) => c.reason == null).length;
    log(
      'sports: rbRelay match $matchId returned ${checked.length} relay feeds, '
      '$playable answering',
    );
    return checked
        .map(
          (c) => SportStreamSource(
            name: c.source.name,
            url: c.source.url,
            language: c.source.language,
            matchId: c.source.matchId,
            sportType: c.source.sportType,
            playable: c.reason == null,
            note: c.reason,
          ),
        )
        .toList(growable: false);
  }

  /// First base that answers with a decodable payload, else null.
  Future<Map<String, dynamic>?> _request(
    int matchId,
    int sportType,
    int maxFeeds,
  ) async {
    for (final base in _bases) {
      final url =
          '$base/matches/$matchId/streams?sportType=$sportType'
          '&maxFeeds=$maxFeeds&relayBase=${Uri.encodeComponent(base)}';
      try {
        final res = await _fetch(url).timeout(const Duration(seconds: 15));
        if (!res.ok) {
          log('sports: rbRelay $url -> ${res.status}');
          continue;
        }
        final decoded = jsonDecode(utf8.decode(res.body, allowMalformed: true));
        if (decoded is Map<String, dynamic>) return decoded;
        log('sports: rbRelay $url -> unexpected payload');
      } on TimeoutException {
        log('sports: rbRelay $url timed out');
      } catch (e) {
        log('sports: rbRelay $url failed: $e');
      }
    }
    return null;
  }

  /// The relay only mints a playlist after resolving the feed upstream, but the
  /// match can end between the list call and this one — a playlist-only answer
  /// is enough to call it live (segments are proxied by the same server, so
  /// they cannot disagree with the playlist the way RB's CDN does).
  Future<String?> _probe(String url) async {
    try {
      final res = await _fetch(url).timeout(const Duration(seconds: 8));
      if (!res.ok) return 'relay http ${res.status}';
      final body = utf8.decode(res.body, allowMalformed: true);
      if (!body.contains('#EXTM3U')) return 'relay not HLS';
      return null;
    } on TimeoutException {
      return 'relay timed out';
    } catch (_) {
      return 'relay unreachable';
    }
  }

  static String? _string(Object? v) => v is String ? v : null;
}

class _Checked {
  const _Checked(this.source, this.reason);
  final SportStreamSource source;
  final String? reason;
}

/// `Future.wait` with a concurrency cap (the relay fan-out is up to 50 feeds).
/// Results keep the input order — the feed list's order (hedy, super, hls) is
/// what the sheet shows — and nulls (skipped tasks) are dropped.
Future<List<R>> _mapLimit<T, R>(
  List<T> items,
  int limit,
  Future<R?> Function(T) task,
) async {
  if (items.isEmpty) return const [];
  final results = List<R?>.filled(items.length, null);
  var next = 0;

  Future<void> worker() async {
    while (true) {
      final i = next++;
      if (i >= items.length) return;
      results[i] = await task(items[i]);
    }
  }

  await Future.wait(
    List.generate(limit.clamp(1, items.length), (_) => worker()),
  );
  return results.whereType<R>().toList(growable: false);
}
