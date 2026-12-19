/// TMovies (Flutter) — movies & TV port.
///
/// P0: the play path (Home → Details → Player, JS progress bridge, resume).
/// P1: the full catalog surface (Search, Discover, Details extras, Watchlist).
/// P2: player hardening (source/server/subtitle switching, fallback, auto-advance).
/// P3: settings, profiles and Firebase identity/sync.
library;

import 'dart:async';
import 'dart:io';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'app/router.dart';
import 'app/theme.dart';
import 'core/config.dart';
import 'core/debrid/source_config.dart';
import 'core/dns/dns_service.dart';
import 'core/providers.dart';
import 'core/settings_service.dart';
import 'core/tv_abi.dart';
import 'core/tv_platform.dart';
import 'data/torrent/torrserver.dart';
import 'services/iptv/iptv_storage.dart';
import 'services/tv_channel.dart';
import 'services/app_update_service.dart';
import 'services/display_channel.dart';
import 'dev/debrid_selftest.dart';
import 'dev/firebase_selftest.dart';
import 'dev/live_probe.dart';
import 'features/player/direct_player_screen.dart';
import 'features/sports/sports_player_screen.dart';
import 'dev/rb_super_selftest.dart';
import 'dev/p1_selftest.dart';
import 'shared/logger.dart';

/// Runs the P3 Firebase self-check on launch (`--dart-define=FIREBASE_SELFTEST=true`).
const bool kFirebaseSelfTest = bool.fromEnvironment('FIREBASE_SELFTEST');

/// Runs the Phase 0 gates on launch (`--dart-define=DEBRID_SELFTEST=true`).
///
/// Gate A proves libmpv can decode a range-served MKV from the resolver; gate B
/// measures the real Cloud Vault portal hit rate. Both log to logcat and neither
/// touches the UI.
const bool kDebridSelfTest = bool.fromEnvironment('DEBRID_SELFTEST');

/// Mirrors every log line to `app_flutter/tmovies.log` (`--dart-define=LOG_TO_FILE=true`).
/// Needed on phones whose logcat is empty (Realme RMX3888), where a debug build
/// would otherwise be unverifiable.
const bool kLogToFile = bool.fromEnvironment('LOG_TO_FILE');

/// Runs the P2P engine self-test on launch (`--dart-define=P2P_SELFTEST=true`).
/// Starts the engine without any UI tap and logs connection state, peers and the
/// local proxy's HTTP answer — the instrument the sports-screen runs kept needing.
const bool kP2pSelfTest = bool.fromEnvironment('P2P_SELFTEST');

/// Runs the `/super/` playback self-test on launch
/// (`--dart-define=RB_SUPER_SELFTEST=true`): probe → local proxy → one decoded
/// segment, all logged, no taps.
const bool kRbSuperSelfTest = bool.fromEnvironment('RB_SUPER_SELFTEST');

/// Opens one embed URL straight in the sports player
/// (`--dart-define=OPEN_EMBED=https://…`). Debug-only instrument for sources
/// that are otherwise three taps deep in a live list.
const String kOpenEmbed = String.fromEnvironment('OPEN_EMBED');

/// Opens one URL straight in the **native** player
/// (`--dart-define=OPEN_DIRECT_URL=https://…`). Same idea as `OPEN_EMBED`, for
/// the `media_kit` side: it makes native playback deterministic instead of
/// depending on which provider answers for a title today. Used by the TV port's
/// P0 codec test and by the P3 OSD evidence runs.
const String kOpenDirectUrl = String.fromEnvironment('OPEN_DIRECT_URL');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Cold start is a measurable feature on a television: the box is slow, the
  // panel is far away, and every awaited init here is time the viewer spends
  // looking at a black screen. One timestamp per step makes that attributable
  // instead of guessed at (see the P7 evidence run).
  // Settings reports the version the installer recorded, not a constant.
  unawaited(AppUpdateService.loadInstalledVersion());

  final t0 = DateTime.now();
  void mark(String what) =>
      log('boot: $what +${DateTime.now().difference(t0).inMilliseconds}ms');

  // Firebase is started first and awaited later.
  //
  // It has nothing to do with form factor, settings or the torrent ABI, yet it
  // used to run *after* all of them and was pure serial time: 0.7-1.4 s on the
  // TV AVD, measured with the `boot:` marks below. Starting it here hides it
  // behind the MethodChannel round trips, and the await stays where the result
  // is needed, so no behaviour changes — only the order of two waits.
  final firebaseInit = Firebase.initializeApp().then(
    (_) => true,
    onError: (Object e) {
      log('firebase init failed — running local-only: $e');
      return false;
    },
  );

  // Frame budget: only measured on request (see kFrameStats) because it costs a
  // callback per frame and the log would swamp everything else.
  if (kFrameStats) {
    var samples = 0, over32 = 0, worst = Duration.zero;
    SchedulerBinding.instance.addTimingsCallback((timings) {
      for (final t in timings) {
        samples++;
        if (t.totalSpan > const Duration(milliseconds: 32)) over32++;
        if (t.totalSpan > worst) worst = t.totalSpan;
      }
      if (samples % 60 < timings.length) {
        log(
          'frames: $samples built, $over32 over 32ms, worst '
          '${worst.inMilliseconds}ms',
        );
      }
    });
  }

  // Fires after whichever runApp branch below runs, so it survives the
  // OPEN_EMBED / OPEN_DIRECT_URL demo paths too.
  WidgetsBinding.instance.addPostFrameCallback((_) => mark('first frame'));

  // Every framework error (a RenderFlex overflow, a failed image decode, a bad
  // gesture) is worth one logcat line: on a television nobody can report "the
  // yellow stripes are 2 px tall". Chains to Flutter's own presenter after
  // logging, so normal debug behaviour is unchanged.
  final previousOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    log('FLUTTER ERROR: ${details.exceptionAsString()}');
    final info =
        details.informationCollector?.call() ?? const <DiagnosticsNode>[];
    for (final line in info.take(6)) {
      log('  ${line.toString().replaceAll('\n', ' | ')}');
    }
    previousOnError?.call(details);
  };

  // Async errors and platform-channel failures never reach FlutterError; on a
  // box with no logcat this is the difference between "it crashed" and a cause.
  PlatformDispatcher.instance.onError = (error, stack) {
    log('UNCAUGHT: $error');
    log('  ${stack.toString().split('\n').take(6).join(' | ')}');
    return true;
  };

  // Form factor first: it decides the orientation lock below and, later, whether
  // the TV shell or the phone shell is mounted. One MethodChannel round trip.
  final formFactor = await TvChannel.detectFormFactor();
  mark('form factor');

  // The torrent engine is a single-ABI native binary; knowing the device's ABI
  // is what lets the UI explain itself instead of failing at spawn time.
  final abis = await TvChannel.readAbis();
  final deviceAbi = abis.isEmpty ? '' : abis.first;
  log(torrentAbiLogLine(deviceAbi));
  mark('abi');

  if (kLogToFile) {
    try {
      // External app dir first: on a TV box with provider-locked developer
      // options there is no adb, so the only way to read a crash is a file a
      // file-manager app can open (/sdcard/Android/data/<pkg>/files).
      Directory? dir;
      try {
        dir = await getExternalStorageDirectory();
      } catch (_) {}
      dir ??= await getApplicationDocumentsDirectory();
      enableFileLogging('${dir.path}/tmovies.log');
      log('file logging on: ${dir.path}/tmovies.log');
    } catch (e) {
      log('file logging unavailable: $e');
    }
  }

  // Required before any PlayerSurface exists, even for the WebView-only path —
  // it loads libmpv. Failure is non-fatal: the embed player does not need it, so
  // a broken native lib degrades to "Auto unavailable" rather than a dead app.
  var nativePlayerReady = false;
  try {
    MediaKit.ensureInitialized();
    nativePlayerReady = true;
    log('media_kit initialised (native player for the Auto source)');
    mark('media_kit');
  } catch (e) {
    log(
      'media_kit init failed — Auto source unavailable, embeds still work: $e',
    );
  }

  // Tune Flutter's in-memory image cache to prevent thrashing and stutter on high-density displays
  PaintingBinding.instance.imageCache.maximumSize = 1000;
  PaintingBinding.instance.imageCache.maximumSizeBytes = 250 << 20; // 250 MB

  // The phone app is portrait; the player takes over orientation and system
  // bars when it opens (see `core/screen_orientation.dart`). A TV never
  // rotates — it is landscape by definition, and a portrait lock there would
  // letterbox the whole UI into the middle third of the panel.
  await SystemChrome.setPreferredOrientations(
    formFactor.isTv
        ? [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]
        : [DeviceOrientation.portraitUp],
  );
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);

  final settings = await SettingsService.create();
  mark('settings');
  DnsService.instance.setProvider(settings.customDnsProvider);
  HttpOverrides.global = DnsHttpOverrides(DnsService.instance);
  if (settings.playback.highRefreshRate) {
    // Apply after the first frame: the window exists by then. Never throws —
    // a refresh-rate problem must not cost the app its first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await DisplayChannel.setHighRefreshRate(true);
      } catch (_) {}
    });
  }
  final iptvStore = await IptvStore.create();
  mark('iptv store');

  // A torrent engine left running by a previous run is invisible and still
  // attached to a swarm: kill it before anything else starts using the network.
  unawaited(TorrentEngine.cleanupOrphan());

  // Firebase is optional: with no config/network the app stays local-only, the
  // same way the Android app runs as `guest` until auth resolves.
  final firebaseReady = await firebaseInit;
  mark('firebase');
  if (firebaseReady) {
    log(
      'firebase initialised: project=${Firebase.app().options.projectId} '
      'db=${Firebase.app().options.databaseURL}',
    );
  }

  log('start route: ${AppConfig.startRoute}');
  log(
    'playback settings: source=${settings.playback.preferredSource} '
    'server=${settings.playback.preferredServer} '
    'resume=${settings.playback.resumeBehavior} '
    'sub=${settings.playback.subtitleLang} '
    'maxSize=${settings.playback.maxSizeGb}GB '
    'maxHeight=${settings.playback.maxHeight}p '
    'sort=${settings.playback.resolverSort}',
  );
  log(
    'identity: ${firebaseReady ? 'firebase available' : 'guest (local only)'}',
  );

  // The remote resolver config is fetched *without* being awaited.
  //
  // It used to be awaited here, before runApp: a network round trip sitting on
  // the critical path, worth ~2.5 s of black screen on the TV AVD (measured by
  // the `boot:` marks). `sourceConfigProvider` is a FutureProvider, so passing
  // the pending future is enough — consumers get the value when it lands, and
  // the defaults hold until then, exactly as they do offline.
  final configFuture = firebaseReady
      ? SourceConfigService(ref: FirebaseDatabase.instance.ref()).load()
      : Future<SourceConfig>.value(SourceConfig.defaults);
  unawaited(
    configFuture
        .then((c) {
          log(
            'resolver config: ${c.resolverBaseUrl} '
            'sort=${c.sort.wire} limit=${c.limit} '
            'gates=${c.maxSizeGb}GB/${c.maxHeight}p '
            'remote=${c.loadedFromRemote} '
            'nativePlayer=$nativePlayerReady',
          );
          mark('resolver config');
        })
        .catchError((Object e) {
          log('resolver config failed (defaults stand): $e');
        }),
  );

  if (kRbSuperSelfTest) {
    unawaited(runRbSuperSelfTest());
  }

  if (kOpenDirectUrl.isNotEmpty) {
    log('OPEN_DIRECT_URL: $kOpenDirectUrl');
    runApp(
      ProviderScope(
        overrides: [
          settingsServiceProvider.overrideWithValue(settings),
          sourceConfigProvider.overrideWith((ref) => configFuture),
          iptvStoreProvider.overrideWithValue(iptvStore),
          formFactorProvider.overrideWithValue(formFactor),
          deviceAbiProvider.overrideWithValue(deviceAbi),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: DirectPlayerScreen(
            itemId: 0,
            itemType: 'movie',
            torrentUrl: kOpenDirectUrl,
          ),
        ),
      ),
    );
    return;
  }

  if (kOpenEmbed.isNotEmpty) {
    log('OPEN_EMBED: $kOpenEmbed');
    runApp(
      ProviderScope(
        overrides: [
          settingsServiceProvider.overrideWithValue(settings),
          sourceConfigProvider.overrideWith((ref) => configFuture),
          iptvStoreProvider.overrideWithValue(iptvStore),
          formFactorProvider.overrideWithValue(formFactor),
          deviceAbiProvider.overrideWithValue(deviceAbi),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: SportsPlayerScreen(
            title: 'embed test',
            streamUrl: kOpenEmbed,
            streams: const [],
            initialStreamIndex: 0,
          ),
        ),
      ),
    );
    return;
  }

  runApp(
    ProviderScope(
      overrides: [
        settingsServiceProvider.overrideWithValue(settings),
        sourceConfigProvider.overrideWith((ref) => configFuture),
        iptvStoreProvider.overrideWithValue(iptvStore),
        formFactorProvider.overrideWithValue(formFactor),
        deviceAbiProvider.overrideWithValue(deviceAbi),
      ],
      child: const TMoviesApp(),
    ),
  );
}

class TMoviesApp extends ConsumerStatefulWidget {
  const TMoviesApp({super.key});

  @override
  ConsumerState<TMoviesApp> createState() => _TMoviesAppState();
}

class _TMoviesAppState extends ConsumerState<TMoviesApp> {
  static bool _selfCheckStarted = false;
  String? _lastSyncedUid;

  @override
  Widget build(BuildContext context) {
    // The sync coordinator: Kotlin's SyncRepository listens to auth changes and
    // pulls everything as soon as a user appears.
    ref.listen(authStateProvider, (previous, next) {
      final state = next.value;
      if (state == null) return;
      // Sync path uses the *owner id*, not the raw uid: Kotlin maps an
      // anonymous (admin) session to the shared `admin` bucket, so the pull has
      // to read `watchlist/admin`, not `watchlist/<anon uid>`.
      final owner = state.ownerId;
      if (state.canSync && owner != _lastSyncedUid) {
        _lastSyncedUid = owner;
        log('auth: signed in as $owner — pulling cloud state');
        unawaited(_pullCloud(owner));
      } else if (!state.canSync && previous?.value?.canSync == true) {
        _lastSyncedUid = null;
        log('auth: signed out — local guest data again');
        ref
            .read(profileIdProvider.notifier)
            .set(ref.read(settingsServiceProvider).profileId);
      }
    });

    final reducedAnimations = ref.watch(
      playbackSettingsProvider.select((s) => s.reducedAnimations),
    );

    return MaterialApp.router(
      title: 'TMovies',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      routerConfig: appRouter,
      builder: (context, child) {
        // Self-checks: run the production objects once, logging evidence to
        // logcat (see lib/dev/*_selftest.dart).
        if ((AppConfig.p1SelfTest ||
                kFirebaseSelfTest ||
                kDebridSelfTest ||
                kLiveProbe) &&
            !_selfCheckStarted) {
          _selfCheckStarted = true;
          final container = ProviderScope.containerOf(context, listen: false);
          WidgetsBinding.instance.addPostFrameCallback((_) async {
            try {
              if (AppConfig.p1SelfTest) await runP1SelfCheck(container);
              if (kFirebaseSelfTest) await runFirebaseSelfCheck(container);
              if (kDebridSelfTest) await runDebridSelfTest(container);
              if (kLiveProbe) await runLiveProbe(container);
            } catch (e) {
              log('SELFTEST crashed: $e');
            }
          });
        }
        final mq = MediaQuery.of(context);
        return MediaQuery(
          data: mq.copyWith(
            disableAnimations: mq.disableAnimations || reducedAnimations,
          ),
          child: child ?? const SizedBox.shrink(),
        );
      },
    );
  }

  Future<void> _pullCloud(String uid) async {
    try {
      // Take the sync service directly from its provider rather than through
      // `movieRepoProvider`: on a cold start the repo can still hold the
      // null-sync snapshot from before auth resolved, and the pull would then
      // no-op in a few milliseconds (observed on a fresh install).
      await ref.read(cloudSyncProvider).syncAllFromCloud(uid);
      // The pull sets `current_profile_id_v2`; mirror it into the provider and
      // refresh the streams that were built for the previous owner.
      ref
          .read(profileIdProvider.notifier)
          .set(ref.read(settingsServiceProvider).profileId);
      ref.invalidate(watchlistProvider);
      ref.invalidate(continueWatchingProvider);
      ref.invalidate(profilesProvider);
      log('auth: cloud pull finished for $uid');
    } catch (e) {
      log('auth: cloud pull failed: $e');
    }
  }
}
