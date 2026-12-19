/// Phase 0 verification harness — the two gates that can still invalidate the
/// `Auto` source.
///
/// Run with `--dart-define=DEBRID_SELFTEST=true`. Both checks log to logcat so
/// the evidence is text, not pixels (the same rule the P1/P2 evidence scripts
/// follow).
///
/// **Gate A — can libmpv decode a range-served MKV?**
/// The resolver hands back `application/octet-stream` files up to ~29 GB. The
/// APK builds and the `Video` widget would happily render a black surface either
/// way, so the only honest test is to report the decoder's own view: does it
/// report a duration, a video track, and a position that advances? Everything
/// else about this feature rests on that.
///
/// **Gate B — do Cloud Vault portals actually authenticate?**
/// `cloud_vault_test.dart` proves the CSV *parses*, using rows taken from the
/// live database. It cannot prove any of those portals still work. This samples
/// across distinct hosts and reports the real hit rate — the number that decides
/// whether Phase 3 is worth keeping.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:media_kit/media_kit.dart';

import '../core/debrid/release_info.dart';
import '../core/debrid/resolver_client.dart';
import '../core/debrid/source_config.dart';
import '../shared/logger.dart';
import '../models/iptv/iptv_models.dart';
import '../services/iptv/cloud_vault.dart';
import '../services/iptv/iptv_network.dart';

/// How many distinct portals to try. Small on purpose: each attempt costs a
/// 6 s timeout, and a representative hit rate needs 20, not 200.
const int kPortalSample = 20;

const Duration _decodeWatch = Duration(seconds: 25);

Future<void> runDebridSelfTest(ProviderContainer container) async {
  // Gate B first: it is cheap, it is the result that decides whether Phase 3
  // ships at all, and it leaves no media player behind for the heap to trip over.
  await _gateB();

  // Gate A holds a live libmpv session; running it last means the teardown OOM
  // seen in the first run cannot take the other verdict with it.
  await _gateA(container);
}

/// Resolve a title through the real resolver and try to decode the result.
Future<void> _gateA(ProviderContainer container) async {
  log('SELFTEST [gate A] resolver -> native decode');

  const tmdbId = 278; // The Shawshank Redemption
  final client = ResolverClient();
  final config = SourceConfig.defaults;

  final path = ResolverClient.buildPath(itemType: 'movie', tmdbId: tmdbId);
  final uri = client.buildUri(config, path);
  log('SELFTEST [gate A] request: $uri');

  List<ResolverStream> streams;
  try {
    streams = await client.resolve(config, path);
  } catch (e) {
    log('SELFTEST [gate A] RESOLVE FAILED: $e');
    log('SELFTEST [gate A] VERDICT: unresolved — the resolver is not usable '
        'right now (this may be the 429 throttle, or the service moved)');
    return;
  }

  log('SELFTEST [gate A] resolver returned ${streams.length} candidate(s)');
  if (streams.isEmpty) {
    log('SELFTEST [gate A] VERDICT: no candidates — cannot test decode');
    return;
  }

  // Rank exactly as the app does, so this also exercises the gates.
  final ranked = rankCandidates(streams, const RankOptions());
  for (final r in ranked.take(5)) {
    log('SELFTEST [gate A]   ${r.isRejected ? "REJECTED" : "score ${r.score}"} '
        '| ${r.info} | ${r.stream.title}');
  }

  final playable = ranked.where((r) => !r.isRejected).toList();
  if (playable.isEmpty) {
    log('SELFTEST [gate A] every candidate was rejected by the size/resolution '
        'gates (${ranked.length} total)');
  }

  final pick = playable.isNotEmpty
      ? playable.first.stream
      // Nothing passed the gates: still try the smallest thing, because the
      // point of this gate is the decoder, not the ranking policy.
      : (ranked.length == streams.length
          ? streams.first
          : ranked.last.stream);

  log('SELFTEST [gate A] decoding: ${pick.url}');
  log('SELFTEST [gate A] title: ${pick.title}');

  // The URL carries no extension, so ask the server what it is.
  await _headReport(pick.url);

  final player = Player();
  final failures = <String>[];
  Duration? duration;
  int? width;
  int? height;
  var sawError = false;
  var sawBuffering = false;
  var firstPosition = Duration.zero;
  var lastPosition = Duration.zero;
  var ticks = 0;

  final subs = <StreamSubscription<dynamic>>[
    player.stream.duration.listen((d) {
      duration = d;
      log('SELFTEST [gate A] duration reported: ${d.inSeconds}s');
    }),
    player.stream.width.listen((w) {
      width = w;
      log('SELFTEST [gate A] video width: $w');
    }),
    player.stream.height.listen((h) {
      height = h;
      log('SELFTEST [gate A] video height: $h');
    }),
    player.stream.buffering.listen((b) {
      if (b) sawBuffering = true;
    }),
    player.stream.error.listen((e) {
      sawError = true;
      failures.add('decoder error: $e');
      log('SELFTEST [gate A] decoder error: $e');
    }),
    player.stream.position.listen((p) {
      lastPosition = p;
      if (ticks == 0) firstPosition = p;
      ticks++;
    }),
  ];

  try {
    await player.open(
      Media(pick.url, httpHeaders: {
        'User-Agent':
            'Mozilla/5.0 (Linux; Android 11) AppleWebKit/537.36 (KHTML, like Gecko) '
                'Chrome/122.0 Safari/537.36',
        'Accept': '*/*',
      }),
    );

    // Wait for the container to be indexed and the playhead to actually move.
//
// Note on what is NOT checked here: video width/height. Those only populate
// once libmpv configures an output, which needs a real `Video` surface — this
// harness is headless, so they legitimately stay null. Asserting them produced a
// false FAIL on a run that had already played 17 seconds of a correct 2h22m
// file. Dimensions belong in a screenshot check, not here.
    final deadline = DateTime.now().add(_decodeWatch);
    while (DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final hasDuration = (duration ?? Duration.zero) > Duration.zero;
      if (hasDuration && lastPosition >= const Duration(seconds: 5)) break;
    }
  } catch (e) {
    failures.add('open threw: $e');
    log('SELFTEST [gate A] open threw: $e');
  }

  for (final s in subs) {
    await s.cancel();
  }
  await player.dispose();

  final advanced = lastPosition > firstPosition;
  log('SELFTEST [gate A] buffering seen: $sawBuffering');
  log('SELFTEST [gate A] position advanced: $advanced '
      '(${firstPosition.inMilliseconds}ms -> ${lastPosition.inMilliseconds}ms over $ticks ticks)');
  log('SELFTEST [gate A] video track: ${width ?? "null"}x${height ?? "null"} '
      '(expected null here - headless harness has no render surface)');

  // The three things that together mean "this works on a phone":
  //   1. libmpv opened the range-served URL without error,
  //   2. it indexed the container (a real duration for a 2h22m film),
  //   3. the playhead moved, so bytes are arriving and being decoded.
  final hasDuration = (duration ?? Duration.zero) > Duration.zero;
  final playedSeconds = lastPosition.inSeconds;
  final actuallyPlayed = playedSeconds >= 5;

  if (hasDuration && actuallyPlayed && !sawError) {
    log('SELFTEST [gate A] VERDICT: PASS — libmpv decoded the range-served '
        'MKV: duration ${duration!.inSeconds}s, played ${playedSeconds}s, no errors');
  } else {
    if (!hasDuration) failures.add('no duration reported (container not indexed)');
    if (!actuallyPlayed) {
      failures.add('playhead only reached ${playedSeconds}s');
    }
    log('SELFTEST [gate A] VERDICT: FAIL — ${failures.join('; ')}');
    log('SELFTEST [gate A] the Auto source cannot be relied on until this passes');
  }
}

Future<void> _headReport(String url) async {
  // Range-served container: the server's own description is the cheapest way to
  // see whether it is really a container and whether it accepts seeks.
  try {
    final res = await Dio(BaseOptions(validateStatus: (_) => true))
        .get<Map<String, dynamic>>(
      url,
      options: Options(
        method: 'HEAD',
        responseType: ResponseType.json,
        headers: const {'User-Agent': 'TMovies/1.0'},
      ),
    ).timeout(const Duration(seconds: 15));
    log('SELFTEST [gate A] HEAD status ${res.statusCode} '
        'type=${res.headers.value('content-type')} '
        'acceptRanges=${res.headers.value('accept-ranges')} '
        'length=${res.headers.value('content-length')} '
        'disposition=${res.headers.value('content-disposition')}');
  } catch (e) {
    log('SELFTEST [gate A] HEAD failed: $e');
  }
}

/// Sample distinct Cloud Vault hosts and report how many authenticate.
Future<void> _gateB() async {
  log('SELFTEST [gate B] cloud vault portal hit rate (sample $kPortalSample)');

  final vault = CloudVault();
  List<IptvPortal> all;
  try {
    all = await vault.load();
  } catch (e) {
    log('SELFTEST [gate B] FAILED to load the database: $e');
    return;
  }
  if (all.isEmpty) {
    log('SELFTEST [gate B] FAILED: Cloud Vault returned nothing (both mirrors '
        'down, or the format changed)');
    return;
  }

  log('SELFTEST [gate B] database: ${all.length} portal rows after dedupe');

  // Sample across the file rather than the first N: the head of the list is
  // whatever was added most recently, which is not representative.
  final stride = (all.length / kPortalSample).floor().clamp(1, 1 << 30);
  final sample = <IptvPortal>[];
  for (var i = 0; i < all.length && sample.length < kPortalSample; i += stride) {
    sample.add(all[i]);
  }
  log('SELFTEST [gate B] sampling ${sample.length} hosts, stride $stride');

  final client = IptvClient();
  final alive = <IptvPortal>[];
  final expiryTally = <String, int>{};

  for (final portal in sample) {
    final v = await client.verify(portal);
    if (v == null) {
      log('SELFTEST [gate B]   dead  ${portal.url} (${portal.username})');
    } else {
      alive.add(portal);
      expiryTally[v.expiry] = (expiryTally[v.expiry] ?? 0) + 1;
      log('SELFTEST [gate B]   ALIVE ${portal.url} (${portal.username}) '
          'expires=${v.expiry} conns=${v.activeConnections}/${v.maxConnections}');
    }
  }

  final rate = sample.isEmpty ? 0.0 : alive.length / sample.length;
  log('SELFTEST [gate B] hit rate: ${alive.length}/${sample.length} '
      '(${(rate * 100).toStringAsFixed(0)}%)');
  if (expiryTally.isNotEmpty) {
    log('SELFTEST [gate B] expiry spread: $expiryTally');
  }

  if (alive.isEmpty) {
    log('SELFTEST [gate B] VERDICT: FAIL — no sampled portal authenticated. '
        'Phase 3 has nothing to browse and the harvester is not worth shipping '
        'until the source changes.');
  } else if (rate < 0.15) {
    log('SELFTEST [gate B] VERDICT: WEAK — $alive.length of ${sample.length} work. '
        'Usable, but expect the harvester to chew through many candidates per hit.');
  } else {
    log('SELFTEST [gate B] VERDICT: PASS — $alive/${sample.length} authenticated. '
        'Phase 3 is viable.');
  }
}
