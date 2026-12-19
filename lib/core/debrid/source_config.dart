/// Remote-configurable settings for the debrid resolver ("Auto" source).
///
/// This is the P4 item from `FLUTTER_PLAN_MOVIES_TV.md` — "a dead host is a
/// config change, not a release" — which the plan flagged after `vidsuper.net`
/// went NXDOMAIN and could not be fixed without shipping an APK. The resolver
/// is a third-party service that can rotate or vanish the same way, so its
/// base URL, its pool config and the sane-default limits all live here rather
/// than as literals in the scraper.
///
/// Precedence, lowest to highest:
///   1. [SourceConfig.defaults]      — compiled in, always valid
///   2. Firebase `playtorrio/source_config`
///   3. the user's own Settings choices
///
/// Every field is parsed defensively: a malformed or partial remote document
/// degrades to the default for the fields it gets wrong and keeps the rest. A
/// bad config write must never be able to brick playback.
library;

import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/foundation.dart';

import '../../shared/logger.dart';

/// Sort orders the resolver understands. Anything else is silently ignored
/// *by the service*, so we validate here to avoid shipping a config that looks
/// applied but is not.
enum ResolverSort {
  fileAsc('file-asc'),
  fileDesc('file-desc'),
  seedDesc('seed-desc'),
  none('none');

  const ResolverSort(this.wire);
  final String wire;

  static ResolverSort parse(Object? raw) {
    final s = raw?.toString().toLowerCase().trim();
    for (final v in values) {
      if (v.wire == s) return v;
    }
    return ResolverSort.fileAsc;
  }
}

class SourceConfig {
  const SourceConfig({
    required this.resolverBaseUrl,
    required this.configHost,
    required this.sort,
    required this.limit,
    required this.maxSizeGb,
    required this.maxHeight,
    required this.minIntervalMs,
    required this.cacheTtlMinutes,
    required this.vidvaultBaseUrl,
    required this.vidvaultEnabled,
    this.loadedFromRemote = false,
  });

  /// Stremio-style resolver that takes the base64url config path.
  final String resolverBaseUrl;

  /// The file host encoded *into* that config string.
  final String configHost;

  final ResolverSort sort;
  final int limit;

  /// Hard ceiling. The service's own default sort is largest-first, so without
  /// this the naive call returns a 29 GB Remux as the first result — a footgun,
  /// not a preference.
  final int maxSizeGb;

  /// Resolution ceiling. libmpv software-decodes 2160p HEVC/AV1 on Android and
  /// stutters, so 1080p is the shipped default.
  final int maxHeight;

  /// Floor on the gap between resolver calls. The service 429s after roughly
  /// four rapid requests (measured 2026-09; PlayTorrio's own scraper comments
  /// admit the same limit and ship `limit=3` plus a 10-minute cache).
  final int minIntervalMs;

  final int cacheTtlMinutes;

  /// Direct-download host (VidVault). Kept in remote config so a dead domain is
  /// a data change, not an APK release.
  final String vidvaultBaseUrl;

  /// Kill switch for the direct download source.
  final bool vidvaultEnabled;

  final bool loadedFromRemote;

  static const SourceConfig defaults = SourceConfig(
    resolverBaseUrl: 'https://st.111477.xyz',
    configHost: 'https://a.111477.xyz',
    sort: ResolverSort.fileAsc,
    limit: 8,
    maxSizeGb: 12,
    maxHeight: 1080,
    minIntervalMs: 1500,
    cacheTtlMinutes: 10,
    vidvaultBaseUrl: 'https://vidvault.to',
    vidvaultEnabled: true,
  );

  Duration get minInterval => Duration(milliseconds: minIntervalMs);
  Duration get cacheTtl => Duration(minutes: cacheTtlMinutes);

  /// A copy with individual fields replaced. Used by tests and by
  /// [invalidate]-style emergency overrides.
  SourceConfig copyWith({
    String? resolverBaseUrl,
    String? configHost,
    ResolverSort? sort,
    int? limit,
    int? maxSizeGb,
    int? maxHeight,
    int? minIntervalMs,
    int? cacheTtlMinutes,
    String? vidvaultBaseUrl,
    bool? vidvaultEnabled,
    bool? loadedFromRemote,
  }) =>
      SourceConfig(
        resolverBaseUrl: resolverBaseUrl ?? this.resolverBaseUrl,
        configHost: configHost ?? this.configHost,
        sort: sort ?? this.sort,
        limit: limit ?? this.limit,
        maxSizeGb: maxSizeGb ?? this.maxSizeGb,
        maxHeight: maxHeight ?? this.maxHeight,
        minIntervalMs: minIntervalMs ?? this.minIntervalMs,
        cacheTtlMinutes: cacheTtlMinutes ?? this.cacheTtlMinutes,
        vidvaultBaseUrl: vidvaultBaseUrl ?? this.vidvaultBaseUrl,
        vidvaultEnabled: vidvaultEnabled ?? this.vidvaultEnabled,
        loadedFromRemote: loadedFromRemote ?? this.loadedFromRemote,
      );

  /// A copy with the user's Settings choices applied on top.
  SourceConfig withUserOverrides({
    ResolverSort? sort,
    int? maxSizeGb,
    int? maxHeight,
  }) =>
      SourceConfig(
        resolverBaseUrl: resolverBaseUrl,
        configHost: configHost,
        sort: sort ?? this.sort,
        limit: limit,
        maxSizeGb: maxSizeGb ?? this.maxSizeGb,
        maxHeight: maxHeight ?? this.maxHeight,
        minIntervalMs: minIntervalMs,
        cacheTtlMinutes: cacheTtlMinutes,
        vidvaultBaseUrl: vidvaultBaseUrl,
        vidvaultEnabled: vidvaultEnabled,
        loadedFromRemote: loadedFromRemote,
      );

  /// Tolerant parse of a remote document. Unknown or malformed fields fall back
  /// to [defaults] individually rather than rejecting the whole document.
  factory SourceConfig.fromRemote(Map<Object?, Object?> raw) {
    // Always returns a usable value: an unusable field falls back to its own
    // default rather than rejecting the whole document.
    int intOr(Object? v, int fallback, {int? min, int? max}) {
      final n = switch (v) {
        final num n => n.toInt(),
        final String s => int.tryParse(s.trim()),
        _ => null,
      };
      if (n == null) return fallback;
      if (min != null && n < min) return min;
      if (max != null && n > max) return max;
      return n;
    }

    bool boolOr(Object? v, bool fallback) {
      return switch (v) {
        final bool b => b,
        final String s => s.trim().toLowerCase() == 'true',
        _ => fallback,
      };
    }

    String urlOr(Object? v, String fallback) {
      final s = v?.toString().trim() ?? '';
      if (s.isEmpty) return fallback;
      final u = Uri.tryParse(s);
      // Only http(s), and no embedded credentials — this string ends up in a
      // URL that carries portal content, so it must not be able to smuggle
      // `user:pass@` into it.
      if (u == null || !u.hasScheme || !u.isAbsolute) return fallback;
      if (u.scheme != 'https' && u.scheme != 'http') return fallback;
      if (u.userInfo.isNotEmpty) return fallback;
      return s;
    }

    return SourceConfig(
      resolverBaseUrl: urlOr(raw['resolverBaseUrl'], defaults.resolverBaseUrl),
      configHost: urlOr(raw['configHost'], defaults.configHost),
      sort: raw.containsKey('sort')
          ? ResolverSort.parse(raw['sort'])
          : defaults.sort,
      limit: intOr(raw['limit'], defaults.limit, min: 1, max: 25),
      maxSizeGb: intOr(raw['maxSizeGb'], defaults.maxSizeGb, min: 1, max: 200),
      maxHeight:
          intOr(raw['maxHeight'], defaults.maxHeight, min: 240, max: 4320),
      minIntervalMs:
          intOr(raw['minIntervalMs'], defaults.minIntervalMs, min: 250, max: 30000),
      cacheTtlMinutes:
          intOr(raw['cacheTtlMinutes'], defaults.cacheTtlMinutes, min: 0, max: 1440),
      vidvaultBaseUrl:
          urlOr(raw['vidvaultBaseUrl'], defaults.vidvaultBaseUrl),
      vidvaultEnabled:
          boolOr(raw['vidvaultEnabled'], defaults.vidvaultEnabled),
      loadedFromRemote: true,
    );
  }
}

/// Reads the remote document once per app run and keeps it in memory.
///
/// Deliberately *not* on the play path's critical section in a blocking sense:
/// [load] is awaited once when the resolver is first used, and every later call
/// is a synchronous cache hit. Firebase being unreachable degrades to
/// [SourceConfig.defaults] with no user-visible error — this is tuning, not
/// function.
class SourceConfigService {
  SourceConfigService({DatabaseReference? ref}) : _ref = ref;

  static const String path = 'playtorrio/source_config';

  final DatabaseReference? _ref;

  SourceConfig? _cached;
  Future<SourceConfig>? _inFlight;

  SourceConfig? get cached => _cached;

  Future<SourceConfig> load() {
    final hit = _cached;
    if (hit != null) return Future.value(hit);
    return _inFlight ??= _fetch()
        .then((c) {
          _cached = c;
          return c;
        })
        .whenComplete(() => _inFlight = null);
  }

  Future<SourceConfig> _fetch() async {
    try {
      final ref = _ref;
      if (ref == null) {
        debugPrint('source config: no database reference, using defaults');
        return SourceConfig.defaults;
      }
      final snap = await ref.child(path).get().timeout(
            const Duration(seconds: 6),
          );
      final value = snap.value;
      if (value is! Map) {
        debugPrint('source config: no document at $path, using defaults');
        return SourceConfig.defaults;
      }
      final parsed = SourceConfig.fromRemote(value.cast<Object?, Object?>());
      debugPrint('source config: loaded from remote '
          '(resolver=${parsed.resolverBaseUrl} sort=${parsed.sort.wire} '
          'limit=${parsed.limit} maxSize=${parsed.maxSizeGb}GB '
          'maxHeight=${parsed.maxHeight}p)');
      log('source config loaded from firebase: $path');
      return parsed;
    } catch (e) {
      // Never surface this — a tuning document must not be able to break play.
      debugPrint('source config: load failed ($e), using defaults');
      log('source config load failed, using defaults: $e');
      return SourceConfig.defaults;
    }
  }

  void invalidate() {
    _cached = null;
    _inFlight = null;
  }
}
