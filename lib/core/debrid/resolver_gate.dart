/// Rate limiting and caching for the resolver.
///
/// Measured 2026-09: the service returns **429 after roughly four rapid
/// requests**. This gate is therefore not an optimisation layer, it is the
/// difference between the feature working and not working. Three
/// responsibilities:
///
///   1. **Single-flight** — two concurrent requests for the same title share one
///      HTTP call.
///   2. **Spacing** — a floor on the gap between *any* two outbound calls.
///   3. **TTL cache** — repeat opens of the same title are free.
///
/// Plus 429 backoff, because the first 429 should not be the end of the run.
///
/// Two result shapes are offered from the same budget:
///  * [resolveRanked] applies the player's size/height gates;
///  * [resolveStreams] returns every raw release, which is what the download
///    picker needs so it can show all qualities and sizes.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../shared/logger.dart';
import 'release_info.dart';
import 'resolver_client.dart';
import 'source_config.dart';

class ResolverGate {
  ResolverGate({
    required ResolverClient client,
    List<int>? backoffScheduleMs,
    Future<void> Function(Duration)? sleep,
  }) : _client = client,
       _backoff = List.unmodifiable(
         backoffScheduleMs ?? defaultBackoffScheduleMs,
       ),
       _sleep = sleep ?? _defaultSleep;

  static Future<void> _defaultSleep(Duration d) => Future<void>.delayed(d);

  final ResolverClient _client;
  final List<int> _backoff;
  final Future<void> Function(Duration) _sleep;

  /// Key → (ranked result, expiry).
  final Map<String, _CacheEntry> _cache = {};

  /// Key → raw result, expiry. Kept apart from [_cache] because the download
  /// sheet requests a different `limit` and no ranking gates.
  final Map<String, _RawCacheEntry> _rawCache = {};

  /// Key → in-flight ranking future, so concurrent callers share one call.
  final Map<String, Future<List<RankedCandidate>>> _inFlight = {};

  /// Key → in-flight raw future.
  final Map<String, Future<List<ResolverStream>>> _rawInFlight = {};

  DateTime _lastRequestAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _spacingGate;

  /// Backoff schedule for 429, in milliseconds.
  static const List<int> defaultBackoffScheduleMs = [2000, 4000, 8000];

  /// Visible as the default so tests can assert the length without depending on
  /// the values.
  static int get backoffSteps => defaultBackoffScheduleMs.length;

  int _consecutiveFailures = 0;

  /// Clears every cache. Called when the remote config changes the resolver
  /// base URL, since cached candidates belong to the old host.
  void invalidate() {
    _cache.clear();
    _rawCache.clear();
    _inFlight.clear();
    _rawInFlight.clear();
    _consecutiveFailures = 0;
  }

  /// Resolve and rank candidates for [path], honouring cache, single-flight and
  /// spacing.
  ///
  /// Deliberately **not** `async`: the single-flight path has to publish the
  /// in-flight future into [_inFlight] before any caller can observe it.
  Future<List<RankedCandidate>> resolveRanked(
    SourceConfig config,
    String path, {
    RankOptions? rankOptions,
  }) {
    final options = rankOptions ?? const RankOptions();
    final cacheable = config.cacheTtl > Duration.zero;
    final now = DateTime.now();
    final key = _rankedKey(config, path, options);

    if (cacheable) {
      final hit = _cache[key];
      if (hit != null && now.isBefore(hit.expiresAt)) {
        log(
          'resolver cache hit: $path '
          '(${hit.candidates.length} candidates, '
          '${hit.expiresAt.difference(now).inSeconds}s left)',
        );
        return Future<List<RankedCandidate>>.value(hit.candidates);
      }
    }

    final pending = _inFlight[key];
    if (pending != null) {
      log('resolver single-flight join: $path');
      return pending;
    }

    final future = _fetchWithRetries(config, path)
        .then((streams) {
          final ranked = rankCandidates(streams, options);
          final rejected = ranked.where((r) => r.isRejected).length;
          if (rejected > 0) {
            log(
              'resolver ranking: ${ranked.length - rejected} playable, '
              '$rejected rejected by size/resolution gates',
            );
          }
          if (cacheable && ranked.isNotEmpty) {
            _cache[key] = _CacheEntry(ranked, now.add(config.cacheTtl));
          }
          return ranked;
        })
        .whenComplete(() {
          _inFlight.remove(key);
        });

    _inFlight[key] = future;
    return future;
  }

  /// Resolve every raw release for [path] with neither the size nor the height
  /// gate applied. Used by the download picker; the same spacing, backoff,
  /// cache TTL and rate-limit budget apply.
  Future<List<ResolverStream>> resolveStreams(
    SourceConfig config,
    String path, {
    bool forceRefresh = false,
  }) {
    final cacheable = config.cacheTtl > Duration.zero;
    final now = DateTime.now();
    final key = _rawKey(config, path);

    if (cacheable && !forceRefresh) {
      final hit = _rawCache[key];
      if (hit != null && now.isBefore(hit.expiresAt)) {
        log(
          'resolver raw cache hit: $path '
          '(${hit.streams.length} streams, '
          '${hit.expiresAt.difference(now).inSeconds}s left)',
        );
        return Future<List<ResolverStream>>.value(hit.streams);
      }
    }

    if (!forceRefresh) {
      final pending = _rawInFlight[key];
      if (pending != null) {
        log('resolver raw single-flight join: $path');
        return pending;
      }
    }

    late final Future<List<ResolverStream>> future;
    future = _fetchWithRetries(config, path)
        .then((streams) {
          if (cacheable && streams.isNotEmpty) {
            _rawCache[key] = _RawCacheEntry(streams, now.add(config.cacheTtl));
          }
          return streams;
        })
        .whenComplete(() {
          if (identical(_rawInFlight[key], future)) _rawInFlight.remove(key);
        });

    _rawInFlight[key] = future;
    return future;
  }

  Future<List<ResolverStream>> _fetchWithRetries(
    SourceConfig config,
    String path,
  ) async {
    ResolverException? last;

    for (var attempt = 0; attempt <= _backoff.length; attempt++) {
      if (attempt > 0) {
        final wait = _backoff[attempt - 1];
        log(
          'resolver retry $attempt/${_backoff.length} '
          'in ${wait}ms (was 429)',
        );
        await _sleep(Duration(milliseconds: wait));
      }

      await _respectSpacing(config.minInterval);

      try {
        final streams = await _client.resolve(config, path);
        _consecutiveFailures = 0;
        return streams;
      } on ResolverException catch (e) {
        last = e;
        _consecutiveFailures++;
        if (!e.retryable) rethrow;
        debugPrint('resolver attempt ${attempt + 1} failed: $e');
      }
    }

    throw last ?? ResolverException('resolver failed', retryable: false);
  }

  /// Blocks until at least [min] has elapsed since the previous outbound call.
  Future<void> _respectSpacing(Duration min) async {
    if (min <= Duration.zero) return;
    while (true) {
      final gap = DateTime.now().difference(_lastRequestAt);
      if (gap >= min) break;
      final wait = min - gap;
      // A timer rather than a sleep loop so dispose/cancel can interrupt it.
      final completer = Completer<void>();
      _spacingGate?.cancel();
      _spacingGate = Timer(wait, completer.complete);
      await completer.future;
      if (_spacingGate?.isActive ?? false) break;
    }
    _lastRequestAt = DateTime.now();
  }

  int get consecutiveFailures => _consecutiveFailures;

  /// Test seam: lets a unit test observe the ranked cache without a real client.
  @visibleForTesting
  int get cacheLength => _cache.length;

  @visibleForTesting
  int get rawCacheLength => _rawCache.length;

  void dispose() {
    _spacingGate?.cancel();
    _inFlight.clear();
    _rawInFlight.clear();
    _cache.clear();
    _rawCache.clear();
  }

  /// The download sheet requests a bigger `limit` than the player; the key must
  /// include the config so those results never masquerade as the player's.
  static String _configSignature(SourceConfig config) =>
      '${config.configHost}|${config.sort.wire}|${config.limit}';

  static String _rankedKey(
    SourceConfig config,
    String path,
    RankOptions options,
  ) =>
      '$path|${_configSignature(config)}|'
      '${options.maxSizeGb}|${options.maxHeight}|${options.preferHdr}';

  static String _rawKey(SourceConfig config, String path) =>
      '$path|${_configSignature(config)}|raw';
}

class _CacheEntry {
  const _CacheEntry(this.candidates, this.expiresAt);

  final List<RankedCandidate> candidates;
  final DateTime expiresAt;
}

class _RawCacheEntry {
  const _RawCacheEntry(this.streams, this.expiresAt);

  final List<ResolverStream> streams;
  final DateTime expiresAt;
}
