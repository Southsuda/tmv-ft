import 'package:dio/dio.dart';

import '../../models/sports/sports_models.dart';
import '../../shared/logger.dart';
import 'streamfree_resolver.dart';

class SportsService {
  SportsService({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 15),
              validateStatus: (_) => true,
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36',
                'Accept': 'application/json,*/*',
              },
            ));

  final Dio _dio;

  // The site publishes its live mirror list at https://strmfree.link/api/domains;
// `strmfree.pk` was missing here, and all three answer with the same catalogue.
  static const List<String> _streamedHosts = [
    'strmfree.st',
    'strmfree.pk',
    'streamfree.top',
  ];
  static const List<String> _ppvHosts = [
    'api.ppv.st',
    'api.ppvs.pk',
    'api.ppv.bi',
    'api.ppv.ms',
  ];

  // ── StreamFree (strmfree.st) ──────────────────────────────────────────────

  Future<List<SportEventItem>> loadStreamedMatches() async {
    for (final host in _streamedHosts) {
      try {
        final res = await _dio.get<Map<String, dynamic>>('https://$host/api/v1/streams');
        if (res.statusCode != 200 || res.data == null) continue;
        final rawStreams = (res.data!['streams'] as List?) ?? const [];
        final events = <SportEventItem>[];
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

        for (final m in rawStreams) {
          if (m is! Map<String, dynamic>) continue;
          final streamKey = m['stream_key']?.toString() ?? m['id']?.toString() ?? '';
          if (streamKey.isEmpty) continue;
          final title = m['name']?.toString() ?? '';
          final category = (m['category']?.toString() ?? 'other').toLowerCase();
          final league = m['league']?.toString() ?? '';
          final timestamp = (m['match_timestamp'] as num?)?.toInt() ?? 0;
          final poster = m['thumbnail_url']?.toString();

          final team1 = m['team1'];
          final team2 = m['team2'];
          final homeTeam = team1 is Map ? team1['name']?.toString() ?? '' : '';
          final awayTeam = team2 is Map ? team2['name']?.toString() ?? '' : '';
          final homeBadge = team1 is Map ? team1['logo']?.toString() : null;
          final awayBadge = team2 is Map ? team2['logo']?.toString() : null;

          // The API moved on: `sources` / `live_sources` are empty now and the
          // playable URL is handed over ready-made in `iframe`
          // (https://strmfree.st/embed/<category>/<key><quality>). Reading only
          // the old fields is why every event resolved to zero streams.
          final iframe = m['iframe']?.toString() ?? '';
          final extraSources = (m['additional_sources'] as List?) ?? const [];
          final liveSources = (m['live_sources'] as List?) ?? const [];
          // A match is live if it started recently (up to 3 hours ago) OR if live_sources is non-empty.
          // Note: `sources` is pre-populated by StreamFree for upcoming matches, whereas `live_sources`
          // is populated ONLY when the stream is actively broadcasting live.
          final isLiveByTime = timestamp > 0 && nowSec >= (timestamp - 300) && nowSec <= (timestamp + 10800);
          final isLive = liveSources.isNotEmpty || isLiveByTime;

          events.add(SportEventItem(
            id: 'strmfree:$streamKey',
            title: title.isNotEmpty ? title : '$homeTeam vs $awayTeam',
            category: category,
            timestampSeconds: timestamp,
            homeTeam: homeTeam,
            awayTeam: awayTeam,
            homeTeamBadge: homeBadge,
            awayTeamBadge: awayBadge,
            poster: poster,
            isLive: isLive,
            league: league,
            rawSourceKey: '$host|$streamKey|$iframe',
            // Ready when the API already names the embed; otherwise the player
            // asks /api/v1/sources/<key> the way it always did.
            feedsPending: iframe.isEmpty,
            streams: [
              if (iframe.isNotEmpty)
                SportStreamSource(name: 'StreamFree', url: iframe),
              for (final extra in extraSources)
                if (extra is Map && (extra['url']?.toString().isNotEmpty ?? false))
                  SportStreamSource(
                    name: 'StreamFree (${extra['quality'] ?? 'feed'})',
                    url: extra['url'].toString(),
                  ),
            ],
          ));
        }

        if (events.isNotEmpty) {
          log('sports: loaded ${events.length} events from $host');
          return events;
        }
      } catch (e) {
        log('sports: failed loading streams from $host: $e');
      }
    }
    return const [];
  }

  Future<List<SportStreamSource>> resolveStreamedLinks(String rawSourceKey) async {
    final parts = rawSourceKey.split('|');
    final host = parts.length > 1 ? parts[0] : _streamedHosts.first;
    final streamKey = parts.length > 1 ? parts[1] : parts[0];
    final embedUrl = parts.length > 2 ? parts[2] : '';

    try {
      final res = await _dio.get<Map<String, dynamic>>(
        'https://$host/api/v1/sources/$streamKey',
      );
      if (res.statusCode == 200 && res.data != null) {
        final rawSources = (res.data!['sources'] as List?) ?? const [];
        final list = <SportStreamSource>[];
        final resolver = StreamFreeResolver(dio: _dio);

        for (var i = 0; i < rawSources.length; i++) {
          final item = rawSources[i];
          String url = '';
          String? quality;
          if (item is Map) {
            url = item['url']?.toString() ?? '';
            quality = item['quality']?.toString();
          } else if (item is String) {
            url = item;
          }
          if (url.isEmpty) continue;

          // No direct-HLS attempt here any more: StreamFree's playlists list
          // PNG decoys and the real segments sit behind signed JS endpoints.
          // The embed page is handed to the WebView player instead, which is
          // what the site itself uses.
          if (StreamFreeResolver.isStreamFree(url) && !url.contains('/embed/')) {
            final direct = await resolver.extract(url);
            if (direct != null) {
              list.add(direct);
              continue;
            }
          }

          list.add(SportStreamSource(
            name: quality != null ? 'Stream ${i + 1} ($quality)' : 'Stream ${i + 1}',
            url: url,
            quality: quality,
          ));
        }
        if (list.isNotEmpty) return list;
      }
      // Endpoint answered but carries nothing: fall back to the embed the
      // catalogue already gave us, which the WebView player can open.
      if (embedUrl.isNotEmpty) {
        log('sports: no sources from $host, using the catalogue embed');
        return [
          SportStreamSource(name: 'StreamFree', url: embedUrl),
        ];
      }
    } catch (e) {
      log('sports: error resolving stream $rawSourceKey: $e');
    }
    if (embedUrl.isNotEmpty) {
      return [SportStreamSource(name: 'StreamFree', url: embedUrl)];
    }
    return const [];
  }

  // ── PPV.st ─────────────────────────────────────────────────────────────────

  Future<List<SportEventItem>> loadPpvStreams() async {
    for (final host in _ppvHosts) {
      try {
        final res = await _dio.get<Map<String, dynamic>>(
          'https://$host/api/streams',
        );

        if (res.statusCode != 200 || res.data == null) continue;
        final root = res.data!;
        if (root['success'] != true) continue;

        final rawCategories = (root['streams'] as List?) ?? const [];
        final events = <SportEventItem>[];
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;

        for (final cat in rawCategories) {
          if (cat is! Map<String, dynamic>) continue;
          final catName = cat['category']?.toString() ?? 'Other';
          if (catName.toLowerCase().contains('24/7')) continue;

          final streamsList = (cat['streams'] as List?) ?? const [];
          for (final s in streamsList) {
            if (s is! Map<String, dynamic>) continue;
            final name = s['name']?.toString() ?? '';
            final poster = s['poster']?.toString();
            final iframe = s['iframe']?.toString() ?? '';
            final startsAt = (s['starts_at'] as num?)?.toInt() ?? 0;
            final endsAt = (s['ends_at'] as num?)?.toInt() ?? 0;
            final alwaysLive = s['always_live'] == 1 || s['always_live'] == true;

            final isLive = alwaysLive || (startsAt > 0 && nowSec >= startsAt && (endsAt == 0 || nowSec <= endsAt));

            final substreams = (s['substreams'] as List?) ?? const [];
            final streamSources = <SportStreamSource>[];
            if (iframe.isNotEmpty) {
              streamSources.add(SportStreamSource(name: 'Main Stream', url: iframe));
            }
            for (var i = 0; i < substreams.length; i++) {
              final sub = substreams[i];
              if (sub is Map<String, dynamic>) {
                final url = sub['url']?.toString();
                final subName = sub['name']?.toString() ?? 'Feed ${i + 1}';
                if (url != null && url.isNotEmpty) {
                  streamSources.add(SportStreamSource(name: subName, url: url));
                }
              }
            }

            events.add(SportEventItem(
              id: s['id']?.toString() ?? name,
              title: name,
              category: catName.toLowerCase(),
              timestampSeconds: startsAt,
              poster: poster,
              isLive: isLive,
              streams: streamSources,
            ));
          }
        }

        if (events.isNotEmpty) {
          log('sports: loaded ${events.length} PPV events from $host');
          return events;
        }
      } catch (e) {
        log('sports: failed loading PPV from $host: $e');
      }
    }
    return const [];
  }
}
