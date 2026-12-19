/// The rate-limit gate: cache, single-flight, spacing and 429 backoff.
///
/// The service 429s after roughly four rapid requests (measured 2026-09), and
/// PlayTorrio's own scraper ships `limit=3` plus a ten-minute cache for the same
/// reason. So these are not micro-optimisations — they are the difference
/// between `Auto` working and `Auto` looking broken.
///
/// Everything runs against a fake client, so no test here touches the network
/// and the backoff schedule is exercised with a shortened timer budget.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/debrid/release_info.dart';
import 'package:tmovies_flutter/core/debrid/resolver_client.dart';
import 'package:tmovies_flutter/core/debrid/resolver_gate.dart';
import 'package:tmovies_flutter/core/debrid/source_config.dart';

/// Counts calls and can be scripted to fail with a 429 a fixed number of times.
class FakeResolverClient extends ResolverClient {
  FakeResolverClient({List<ResolverStream>? streams, this.failWith429 = 0})
    : streams = streams ?? const [];

  /// Mutable so a test can simulate a result arriving late.
  List<ResolverStream> streams;

  /// Number of upcoming calls that should throw a retryable 429.
  int failWith429;

  int calls = 0;
  final List<String> paths = [];

  @override
  Future<List<ResolverStream>> resolve(SourceConfig config, String path) async {
    calls++;
    paths.add(path);
    if (failWith429 > 0) {
      failWith429--;
      throw ResolverException('rate limited', retryable: true, statusCode: 429);
    }
    return streams;
  }
}

/// One plausible, gate-passing candidate. Tests that assert caching need a
/// non-empty result, because an empty one is deliberately not cached (see the
/// "empty result is not cached" case) — caching a miss would pin it for the
/// whole TTL.
ResolverStream playable([
  String title = 'Movie.2024.1080p.HEVC.mkv [a11 2.0 GB]',
]) => ResolverStream(title: title, url: 'https://pool.example/d/x');

/// A gate whose backoff resolves instantly, so retry-shape tests do not pay the
/// real 2s+4s+8s schedule.
ResolverGate fastGate(ResolverClient client) => ResolverGate(
  client: client,
  backoffScheduleMs: const [1, 1, 1],
  sleep: (Duration _) => Future<void>.value(),
);

SourceConfig configWith({int minIntervalMs = 0, int cacheTtlMinutes = 10}) =>
    SourceConfig.defaults.copyWith(
      minIntervalMs: minIntervalMs,
      cacheTtlMinutes: cacheTtlMinutes,
    );

void main() {
  group('TTL cache', () {
    test('a repeat resolve for the same path hits the client once', () async {
      final client = FakeResolverClient(streams: [playable()]);
      final gate = fastGate(client);
      final config = configWith();

      await gate.resolveRanked(config, 'stream/movie/tmdb:278.json');
      await gate.resolveRanked(config, 'stream/movie/tmdb:278.json');
      await gate.resolveRanked(config, 'stream/movie/tmdb:278.json');

      expect(client.calls, 1);
      expect(gate.cacheLength, 1);
    });

    test('different paths are cached separately', () async {
      final client = FakeResolverClient(streams: [playable()]);
      final gate = fastGate(client);
      final config = configWith();

      await gate.resolveRanked(config, 'stream/movie/tmdb:278.json');
      await gate.resolveRanked(config, 'stream/series/tmdb:1396:1:1.json');

      expect(client.calls, 2);
    });

    test('cacheTtlMinutes 0 disables caching entirely', () async {
      final client = FakeResolverClient(streams: [playable()]);
      final gate = fastGate(client);
      final config = configWith(cacheTtlMinutes: 0);

      await gate.resolveRanked(config, 'stream/movie/tmdb:278.json');
      await gate.resolveRanked(config, 'stream/movie/tmdb:278.json');

      expect(client.calls, 2);
      expect(gate.cacheLength, 0);
    });

    test('an empty result is not cached, so a retry can succeed', () async {
      // Caching "nothing here" would pin a transient miss for the whole TTL.
      final client = FakeResolverClient();
      final gate = fastGate(client);
      final config = configWith();

      await gate.resolveRanked(config, 'stream/movie/tmdb:278.json');
      client.streams = [playable('Movie.2024.1080p.mkv [a11 2.0 GB]')];
      final second = await gate.resolveRanked(
        config,
        'stream/movie/tmdb:278.json',
      );

      expect(client.calls, 2);
      expect(second, hasLength(1));
    });

    test('invalidate() clears the cache', () async {
      final client = FakeResolverClient(streams: [playable()]);
      final gate = fastGate(client);
      final config = configWith();

      await gate.resolveRanked(config, 'stream/movie/tmdb:278.json');
      gate.invalidate();
      await gate.resolveRanked(config, 'stream/movie/tmdb:278.json');

      expect(client.calls, 2);
    });
  });

  group('single-flight', () {
    test(
      'concurrent resolves of one path share a single client call',
      () async {
        final client = FakeResolverClient(streams: [playable()]);
        final gate = fastGate(client);
        final config = configWith();

        final results = await Future.wait([
          gate.resolveRanked(config, 'stream/movie/tmdb:278.json'),
          gate.resolveRanked(config, 'stream/movie/tmdb:278.json'),
          gate.resolveRanked(config, 'stream/movie/tmdb:278.json'),
        ]);

        expect(client.calls, 1);
        expect(results, hasLength(3));
      },
    );

    test(
      'the in-flight entry is released so a later call re-queries',
      () async {
        final client = FakeResolverClient(streams: [playable()]);
        final gate = fastGate(client);
        final config = configWith(cacheTtlMinutes: 0);

        await Future.wait([
          gate.resolveRanked(config, 'p'),
          gate.resolveRanked(config, 'p'),
        ]);
        expect(client.calls, 1);

        await gate.resolveRanked(config, 'p');
        expect(client.calls, 2, reason: 'no in-flight leak after completion');
      },
    );
  });

  group('429 backoff', () {
    test('a single 429 is retried and then succeeds', () async {
      final client = FakeResolverClient(streams: [playable()], failWith429: 1);
      final gate = fastGate(client);

      final ranked = await gate.resolveRanked(configWith(), 'p');

      expect(client.calls, 2);
      expect(ranked, isNotNull);
    });

    test('gives up after the schedule is exhausted and rethrows', () async {
      final client = FakeResolverClient(failWith429: 99);
      final gate = fastGate(client);

      await expectLater(
        gate.resolveRanked(configWith(), 'p'),
        throwsA(
          isA<ResolverException>().having(
            (e) => e.isRateLimited,
            'isRateLimited',
            isTrue,
          ),
        ),
      );
      // One initial attempt plus one per backoff step.
      expect(client.calls, ResolverGate.backoffSteps + 1);
    });

    test('a non-retryable failure is not retried', () async {
      final client = _NonRetryableClient();
      final gate = fastGate(client);

      await expectLater(
        gate.resolveRanked(configWith(), 'p'),
        throwsA(isA<ResolverException>()),
      );
      expect(client.calls, 1);
    });

    test('consecutiveFailures resets after a success', () async {
      final client = FakeResolverClient(failWith429: 1);
      final gate = fastGate(client);

      await gate.resolveRanked(configWith(), 'p');
      expect(gate.consecutiveFailures, 0);
    });
  });

  group('raw streams for downloads', () {
    test('returns every release without the size/height gates', () async {
      final client = FakeResolverClient(
        streams: [
          ResolverStream(
            title: 'Movie.2024.REMUX.AVC-GRP.mkv [a11 29.3 GB]',
            url: 'https://pool.example/d/big',
          ),
          ResolverStream(
            title: 'Movie.2024.2160p.HEVC.mkv [a11 9.7 GB]',
            url: 'https://pool.example/d/4k',
          ),
          ResolverStream(
            title: 'Movie.2024.1080p.HEVC.WEB-DL.mkv [a11 2.0 GB]',
            url: 'https://pool.example/d/small',
          ),
        ],
      );
      final gate = fastGate(client);

      final raw = await gate.resolveStreams(configWith(), 'p');

      expect(raw, hasLength(3));
      expect(raw.map((s) => s.url), contains('https://pool.example/d/big'));
    });

    test('raw and ranked caches do not share entries', () async {
      final client = FakeResolverClient(streams: [playable()]);
      final gate = fastGate(client);

      await gate.resolveStreams(configWith(), 'p');
      await gate.resolveRanked(configWith(), 'p');
      await gate.resolveStreams(configWith(), 'p');
      await gate.resolveRanked(configWith(), 'p');

      expect(client.calls, 2, reason: 'one raw call + one ranked call');
      expect(gate.rawCacheLength, 1);
      expect(gate.cacheLength, 1);
    });

    test('the resolver config signature is part of the raw key', () async {
      final client = FakeResolverClient(streams: [playable()]);
      final gate = fastGate(client);

      await gate.resolveStreams(configWith().copyWith(limit: 8), 'p');
      await gate.resolveStreams(configWith().copyWith(limit: 25), 'p');

      expect(client.calls, 2, reason: 'limit changes the result set');
    });

    test('forceRefresh bypasses the cached list for a dead URL', () async {
      final client = FakeResolverClient(
        streams: [
          ResolverStream(
            title: 'Movie.2024.1080p.HEVC.mkv [a11 2.0 GB]',
            url: 'https://pool-a.example/d/old',
          ),
        ],
      );
      final gate = fastGate(client);

      await gate.resolveStreams(configWith(), 'p');
      expect(client.calls, 1);

      client.streams = [
        ResolverStream(
          title: 'Movie.2024.1080p.HEVC.mkv [a11 2.0 GB]',
          url: 'https://pool-b.example/d/fresh',
        ),
      ];
      final refreshed = await gate.resolveStreams(
        configWith(),
        'p',
        forceRefresh: true,
      );

      expect(client.calls, 2);
      expect(refreshed.single.url, 'https://pool-b.example/d/fresh');
    });
  });

  group('ranking is applied by the gate', () {
    test('candidates are ranked, and oversized ones rejected', () async {
      final client = FakeResolverClient(
        streams: [
          ResolverStream(
            title: 'Movie.2024.REMUX.AVC-GRP.mkv [a11 29.3 GB]',
            url: 'https://pool.example/d/big',
          ),
          ResolverStream(
            title: 'Movie.2024.1080p.HEVC.WEB-DL.mkv [a11 2.0 GB]',
            url: 'https://pool.example/d/small',
          ),
        ],
      );
      final gate = fastGate(client);

      final ranked = await gate.resolveRanked(
        configWith(),
        'p',
        rankOptions: const RankOptions(maxSizeGb: 12, maxHeight: 1080),
      );

      expect(ranked, hasLength(2));
      expect(ranked.first.isRejected, isFalse);
      expect(ranked.last.isRejected, isTrue);
    });
  });
}

class _NonRetryableClient extends ResolverClient {
  int calls = 0;

  @override
  Future<List<ResolverStream>> resolve(SourceConfig config, String path) async {
    calls++;
    throw ResolverException('HTTP 404', retryable: false, statusCode: 404);
  }
}
