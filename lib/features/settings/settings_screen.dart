/// Settings — the movies/TV subset of `ui/screens/settings/SettingsScreen.kt`.
///
/// Same key names and defaults as `SettingsManager.kt` (via [SettingsService]),
/// so the values are interchangeable with the shipping Android app. Profile and
/// account management live on their own screens (P3's identity half).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/dns/dns_service.dart';
import '../../core/play_sources.dart';
import '../../core/providers.dart';
import '../../core/settings_service.dart';
import '../../core/tv_abi.dart';
import '../../data/torrent/torrent_release.dart';
import '../../services/app_update_service.dart';
import '../../services/display_channel.dart';
import '../../services/pairing_service.dart';
import '../../shared/logger.dart';
import '../../shared/tv_widgets.dart';
import '../livetv/iptv_controller.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(playbackSettingsProvider);
    final auth = ref.watch(authStateProvider).value;
    final service = ref.read(settingsServiceProvider);
    // Selected rather than watched whole: Settings only needs the count, and
    // rebuilding the whole screen whenever a scan reports progress would be
    // pointless churn.
    final portalCount = ref.watch(
      iptvControllerProvider.select((s) => s.verified.length),
    );

    Future<void> update(PlaybackSettings next) async {
      final s = ref.read(playbackSettingsProvider.notifier);
      // Persist under the same keys the Android app uses, then re-read.
      if (next.autoplay != settings.autoplay) await service.setAutoplay(next.autoplay);
      if (next.showTitle != settings.showTitle) await service.setShowTitle(next.showTitle);
      if (next.hideServer != settings.hideServer) await service.setHideServer(next.hideServer);
      if (next.nextButton != settings.nextButton) await service.setNextButton(next.nextButton);
      if (next.autoNext != settings.autoNext) await service.setAutoNext(next.autoNext);
      if (next.subtitleLang != settings.subtitleLang) {
        await service.setSubtitleLang(next.subtitleLang);
      }
      if (next.resumeBehavior != settings.resumeBehavior) {
        await service.setResumeBehavior(next.resumeBehavior);
      }
      if (next.localVideoEngine != settings.localVideoEngine) {
        await service.setLocalVideoEngine(next.localVideoEngine);
      }
      if (next.localDecodeMode != settings.localDecodeMode) {
        await service.setLocalDecodeMode(next.localDecodeMode);
      }
      if (next.preferredSource != settings.preferredSource) {
        await service.setPreferredSource(next.preferredSource);
      }
      if (next.preferredServer != settings.preferredServer) {
        await service.setPreferredServer(next.preferredServer);
      }
      if (next.preferredVidcoreServer != settings.preferredVidcoreServer) {
        await service.setPreferredVidcoreServer(next.preferredVidcoreServer);
      }
      if (next.videoResizeMode != settings.videoResizeMode) {
        await service.setVideoResizeMode(next.videoResizeMode);
      }
      if (next.streamQuality != settings.streamQuality) {
        await service.setStreamQuality(next.streamQuality);
      }
      if (next.maxSizeGb != settings.maxSizeGb) {
        await service.setMaxSizeGb(next.maxSizeGb);
      }
      if (next.maxHeight != settings.maxHeight) {
        await service.setMaxHeight(next.maxHeight);
      }
      if (next.resolverSort != settings.resolverSort) {
        await service.setResolverSort(next.resolverSort);
      }
      if (next.torrentEnabled != settings.torrentEnabled) {
        await service.setTorrentEnabled(next.torrentEnabled);
      }
      if (next.torrentAcknowledged != settings.torrentAcknowledged) {
        await service.setTorrentAcknowledged(next.torrentAcknowledged);
      }
      if (next.torrentMinSeeders != settings.torrentMinSeeders) {
        await service.setTorrentMinSeeders(next.torrentMinSeeders);
      }
      if (next.torrentSort != settings.torrentSort) {
        await service.setTorrentSort(next.torrentSort);
      }
      if (next.torrentScope != settings.torrentScope) {
        await service.setTorrentScope(next.torrentScope);
      }
      if (next.navHaptics != settings.navHaptics) {
        await service.setNavHaptics(next.navHaptics);
      }
      if (next.highRefreshRate != settings.highRefreshRate) {
        await service.setHighRefreshRate(next.highRefreshRate);
      }
      if (next.reducedAnimations != settings.reducedAnimations) {
        await service.setReducedAnimations(next.reducedAnimations);
      }
      if (next.showPlayerDebugInfo != settings.showPlayerDebugInfo) {
        await service.setShowPlayerDebugInfo(next.showPlayerDebugInfo);
      }
      if (next.skipIntro != settings.skipIntro) {
        await service.setSkipIntro(next.skipIntro);
      }
      if (next.skipRecap != settings.skipRecap) {
        await service.setSkipRecap(next.skipRecap);
      }
      if (next.skipCredits != settings.skipCredits) {
        await service.setSkipCredits(next.skipCredits);
      }
      if (next.skipPreview != settings.skipPreview) {
        await service.setSkipPreview(next.skipPreview);
      }
      if (next.customDnsProvider != settings.customDnsProvider) {
        await service.setCustomDnsProvider(next.customDnsProvider);
        DnsService.instance.setProvider(next.customDnsProvider);
      }
      s.set(service.playback);
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          // ── account ───────────────────────────────────────────────────────
          _Section('Account'),
          ListTile(
            leading: const Icon(Icons.system_update_rounded),
            title: const Text('Check for updates'),
            subtitle: Text('Current version: ${AppUpdateService.currentVersion}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              final info = await AppUpdateService().checkUpdate();
              if (!context.mounted) return;
              if (info != null && info.hasUpdate) {
                await AppUpdateService.showUpdateDialog(context, info);
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(info == null
                        ? 'Could not connect to update server'
                        : 'You are on the latest version (${AppUpdateService.currentVersion})'),
                  ),
                );
              }
            },
          ),
          ListTile(
            leading: const Icon(Icons.tv_outlined),
            title: Text(auth?.isSignedIn == true
                ? (auth!.email ?? auth.uid!)
                : 'Not signed in (guest)'),
            subtitle: Text(auth?.isSignedIn == true
                ? (auth!.isAnonymous
                    ? 'Anonymous session — local only'
                    : 'Synced with your TMovies account')
                : 'Watchlist and progress stay on this device'),
            trailing: auth?.isSignedIn == true
                ? TextButton(
                    onPressed: () async {
                      await ref.read(authServiceProvider)?.signOut();
                      await service.setCurrentProfileId('');
                      ref.read(profileIdProvider.notifier).set('default');
                    },
                    child: const Text('Sign out'),
                  )
                : FilledButton(
                    onPressed: () => context.push('/auth'),
                    child: const Text('Sign in'),
                  ),
          ),
          // The other half of the TV's pairing code (§P6). The TV shows six
          // characters; the phone types them here and writes its owner id to
          // `pairing/{code}`. Only meaningful while signed in — the owner id is
          // what gets transferred.
          ListTile(
            leading: const Icon(Icons.tv_outlined),
            title: const Text('Approve a TV'),
            subtitle: const Text('Type the code shown on your television'),
            trailing: const Icon(Icons.chevron_right),
            enabled: auth?.canSync == true,
            onTap: () => _approveTv(context, ref, auth?.ownerId),
          ),
          ListTile(
            leading: const Icon(Icons.people_outline),
            title: const Text('Profiles'),
            subtitle: Text('Manage who this library belongs to'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/profiles'),
          ),

          // ── playback ──────────────────────────────────────────────────────
          _Section('Interface'),
          SwitchListTile(
            title: const Text('Navigation haptics'),
            subtitle: const Text(
                'Vibrate when the bottom bar changes tab or opens search'),
            value: settings.navHaptics,
            onChanged: (v) {
              update(settings.copyWith(navHaptics: v));
              // Feel the change immediately, but only when turning it on —
              // otherwise "off" would be the last thing that buzzed.
              if (v) HapticFeedback.selectionClick();
            },
          ),
          SwitchListTile(
            title: const Text('High refresh rate'),
            subtitle: const Text(
                'Prefer the fastest display mode (90/120Hz) while the app '
                'is open. No effect on 60Hz panels or battery savers.'),
            value: settings.highRefreshRate,
            onChanged: (v) async {
              update(settings.copyWith(highRefreshRate: v));
              // Apply immediately (no app restart) — the channel speaks to
              // the current window, and is a no-op without the plugin.
              final rate = await DisplayChannel.setHighRefreshRate(v);
              if (context.mounted && rate != null) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(v
                        ? 'High refresh rate on (${rate.toStringAsFixed(0)}Hz)'
                        : 'High refresh rate off'),
                  ),
                );
              }
            },
          ),
          SwitchListTile(
            title: const Text('Reduced animations'),
            subtitle: const Text(
                'Minimize screen transitions, scaling, and motion effects.'),
            value: settings.reducedAnimations,
            onChanged: (v) => update(settings.copyWith(reducedAnimations: v)),
          ),
          _Section('Playback'),
          SwitchListTile(
            title: const Text('Player debug info'),
            subtitle: const Text(
                'Show buffer, decoder, and FPS stats in the bottom-right corner.'),
            value: settings.showPlayerDebugInfo,
            onChanged: (v) => update(settings.copyWith(showPlayerDebugInfo: v)),
          ),
          SwitchListTile(
            title: const Text('Autoplay'),
            subtitle: const Text('Start playing as soon as the player loads'),
            value: settings.autoplay,
            onChanged: (v) => update(settings.copyWith(autoplay: v)),
          ),
          SwitchListTile(
            title: const Text('Show title'),
            subtitle: const Text('Pass the title overlay to the embed'),
            value: settings.showTitle,
            onChanged: (v) => update(settings.copyWith(showTitle: v)),
          ),
          SwitchListTile(
            title: const Text('Hide server'),
            subtitle: const Text('Ask the embed to hide its server switcher'),
            value: settings.hideServer,
            onChanged: (v) => update(settings.copyWith(hideServer: v)),
          ),
          SwitchListTile(
            title: const Text('Next button'),
            subtitle: const Text('Show the embed next-episode button'),
            value: settings.nextButton,
            onChanged: (v) => update(settings.copyWith(nextButton: v)),
          ),
          SwitchListTile(
            title: const Text('Auto next'),
            subtitle: const Text('Advance to the next episode when one ends'),
            value: settings.autoNext,
            onChanged: (v) => update(settings.copyWith(autoNext: v)),
          ),
          _ChoiceSetting(
            label: 'Resume behaviour',
            value: settings.resumeBehavior,
            options: const {
              'Ask': 'Ask Every Time',
              'Always': 'Always Resume',
              'Never': 'Always Start Over',
            },
            onSelect: (v) => update(settings.copyWith(resumeBehavior: v)),
          ),
          _ChoiceSetting(
            label: 'Downloaded video player',
            value: settings.localVideoEngine,
            options: const {
              'auto': 'Auto (HDR in Media3, everything else in mpv)',
              'media3': 'Media3 (ExoPlayer)',
              'mpv': 'mpv (Flutter controls)',
              'compat': 'Compatibility (software decode, like VLC)',
            },
            onSelect: (v) => update(settings.copyWith(localVideoEngine: v)),
          ),
          _ChoiceSetting(
            label: 'Local video decode',
            value: settings.localDecodeMode,
            options: const {
              'auto': 'Auto (hardware for HDR, software for SDR)',
              'software': 'Software (correct colour, may stutter on weak phones)',
              'mediacodec': 'Hardware (smooth, colour may look washed)',
              'mediacodec-copy': 'Hardware copy-back',
            },
            onSelect: (v) => update(settings.copyWith(localDecodeMode: v)),
          ),
          _ChoiceSetting(
            label: 'Subtitles',
            value: settings.subtitleLang,
            options: {
              for (final lang in kSubtitleCodes.keys) lang: lang,
            },
            onSelect: (v) => update(settings.copyWith(subtitleLang: v)),
          ),
          _ChoiceSetting(
            label: 'Video scale',
            value: settings.videoResizeMode,
            options: const {
              'Fit': 'Fit (Recommended)',
              'Fill': 'Fill',
              'Zoom': 'Zoom',
            },
            onSelect: (v) => update(settings.copyWith(videoResizeMode: v)),
          ),
          _ChoiceSetting(
            label: 'Stream quality',
            value: settings.streamQuality,
            options: const {'Auto': 'Auto', 'High': 'High', 'Low': 'Low'},
            onSelect: (v) => update(settings.copyWith(streamQuality: v)),
          ),
          _ChoiceSetting(
            label: 'Skip intro',
            value: settings.skipIntro,
            options: const {
              'Prompt': 'Show Skip Button',
              'Auto': 'Auto Skip',
              'Off': 'Off',
            },
            onSelect: (v) => update(settings.copyWith(skipIntro: v)),
          ),
          _ChoiceSetting(
            label: 'Skip recap',
            value: settings.skipRecap,
            options: const {
              'Prompt': 'Show Skip Button',
              'Auto': 'Auto Skip',
              'Off': 'Off',
            },
            onSelect: (v) => update(settings.copyWith(skipRecap: v)),
          ),
          _ChoiceSetting(
            label: 'Skip credits',
            value: settings.skipCredits,
            options: const {
              'Prompt': 'Show Skip Button',
              'Auto': 'Auto Skip',
              'Off': 'Off',
            },
            onSelect: (v) => update(settings.copyWith(skipCredits: v)),
          ),
          _ChoiceSetting(
            label: 'Skip preview',
            value: settings.skipPreview,
            options: const {
              'Prompt': 'Show Skip Button',
              'Auto': 'Auto Skip',
              'Off': 'Off',
            },
            onSelect: (v) => update(settings.copyWith(skipPreview: v)),
          ),

          // ── torrent source ────────────────────────────────────────────────
          _Section('Torrent source'),
          if (ref.watch(torrentEngineBlockedProvider))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: TvUnavailableNote(
                title: 'Torrent engine unavailable on this device',
                reason: torrentUnavailableReason(ref.watch(deviceAbiProvider)),
                icon: Icons.cloud_off,
              ),
            ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              'Plays from peer-to-peer swarms. Off by default: your IP address is '
              'visible to the other peers, and your ISP may send notices about '
              'what you download.',
              style: TextStyle(fontSize: 11, color: kTextVeryMuted),
            ),
          ),
          SwitchListTile(
            title: const Text('Torrent streaming'),
            subtitle: Text(
              settings.torrentReady
                  ? 'On — Play opens the torrent picker'
                  : 'Off — streams only',
              style: const TextStyle(fontSize: 12),
            ),
            value: settings.torrentEnabled,
            onChanged: (v) async {
              if (!v) {
                final ok = await _confirmTorrentOff(context);
                if (ok == true) {
                  await update(settings.copyWith(torrentEnabled: false));
                }
                return;
              }
              if (settings.torrentAcknowledged) {
                await update(settings.copyWith(torrentEnabled: true));
                return;
              }
              final accepted = await _showTorrentWarning(context);
              if (accepted == true) {
                await update(settings.copyWith(
                  torrentEnabled: true,
                  torrentAcknowledged: true,
                ));
              }
            },
          ),
          if (settings.torrentEnabled)
            _ChoiceSetting(
              label: 'Torrent usage scope',
              value: switch (settings.torrentScope) {
                'downloads' => 'Downloads only',
                'player' => 'Player streaming only',
                _ => 'Both (Player & Downloads)',
              },
              options: const {
                'both': 'Both (Player & Downloads)',
                'downloads': 'Downloads only',
                'player': 'Player streaming only',
              },
              onSelect: (v) => update(settings.copyWith(torrentScope: v)),
            ),
          _ChoiceSetting(
            label: 'Minimum seeders',
            value: '${settings.torrentMinSeeders}',
            options: const {
              '0': 'Any (includes dead)',
              '5': '5+',
              '20': '20+',
              '100': '100+',
            },
            onSelect: (v) =>
                update(settings.copyWith(torrentMinSeeders: int.parse(v))),
          ),
          _ChoiceSetting(
            label: 'Torrent order',
            value: kTorrentSortLabels[
                    _torrentSortFrom(settings.torrentSort)] ??
                'Seeders',
            options: {
              for (final e in kTorrentSortLabels.entries)
                kTorrentSortLabels[e.key]!: kTorrentSortLabels[e.key]!,
            },
            onSelect: (v) {
              final match = kTorrentSortLabels.entries
                  .firstWhere((e) => e.value == v)
                  .key;
              update(settings.copyWith(torrentSort: _torrentSortKey(match)));
            },
          ),

          // ── sources ───────────────────────────────────────────────────────
          _Section('P2P playback'),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              'Some sports feeds block direct playback: the channel list works '
              'but the video segments need authorisation the app does not have. '
              'The P2P engine fetches those segments from other viewers instead. '
              'While a P2P stream is open your device also uploads to them, which '
              'uses data and battery. Off by default.\n\n'
              'Experimental: the engine mirrors RBTV+\'s swarm configuration (same '
              'token, region signals, playlist sharing, iframe headers). Whether it '
              'finds peers is not yet verified on device, so such feeds still fall '
              'back after 30 seconds.',
              style: TextStyle(fontSize: 11, color: kTextVeryMuted),
            ),
          ),
          _Section('Sources'),
          _ChoiceSetting(
            label: 'Preferred source',
            value: settings.preferredSource,
            options: {
              for (final s in PlaySource.values.where((s) => s.enabled))
                s.label: s.label,
            },
            onSelect: (v) => update(settings.copyWith(preferredSource: v)),
          ),
          _ChoiceSetting(
            label: 'Vidfast server',
            value: settings.preferredServer,
            options: {
              for (final s in PlayCatalog.serversFor(PlaySource.vidfast))
                s.name: s.name,
            },
            onSelect: (v) => update(settings.copyWith(preferredServer: v)),
          ),
          _ChoiceSetting(
            label: 'Vidcore server',
            value: settings.preferredVidcoreServer,
            options: {
              for (final s in PlayCatalog.serversFor(PlaySource.vidcore))
                s.name: s.name,
            },
            onSelect: (v) => update(settings.copyWith(preferredVidcoreServer: v)),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Text(
              'Vidsuper stays in the model but is disabled: the domain no longer '
              'resolves.',
              style: TextStyle(fontSize: 11, color: kTextVeryMuted),
            ),
          ),

          // ── Auto (direct/debrid) ─────────────────────────────────────────
          // Only meaningful for the `Auto` source, which resolves whole
          // releases instead of picking between named CDN servers.
          _Section('Auto source'),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(
              'Auto searches indexed releases and plays the best match directly. '
              'These limits decide what counts as playable — raising them trades '
              'data for quality.',
              style: TextStyle(fontSize: 11, color: kTextVeryMuted),
            ),
          ),
          _ChoiceSetting(
            label: 'Max file size',
            value: '${settings.maxSizeGb} GB',
            options: {
              for (final gb in const [4, 8, 12, 20, 40, 80])
                '$gb GB': '$gb GB',
            },
            onSelect: (v) => update(settings.copyWith(maxSizeGb: int.parse(v.split(' ').first))),
          ),
          _ChoiceSetting(
            label: 'Max resolution',
            value: '${settings.maxHeight}p',
            options: const {
              '480p': '480p',
              '720p': '720p',
              '1080p': '1080p',
              '2160p': '2160p',
            },
            onSelect: (v) => update(settings.copyWith(maxHeight: int.parse(v.replaceAll('p', '')))),
          ),
          _ChoiceSetting(
            label: 'Result order',
            value: settings.resolverSort,
            options: {
              for (final o in SettingsService.resolverSortOptions) o: o,
            },
            onSelect: (v) => update(settings.copyWith(resolverSort: v)),
          ),

          // ── Network / DNS ────────────────────────────────────────────────
          _Section('Network & DNS'),
          _ChoiceSetting(
            label: 'Private DNS (App-Only)',
            value: settings.customDnsProvider,
            options: {
              for (final p in DnsProvider.values)
                p.label: '${p.label} — ${p.subtitle}',
            },
            onSelect: (v) => update(settings.copyWith(customDnsProvider: v)),
          ),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('Test DNS resolution'),
            subtitle: Text(
              'Verify ${settings.customDnsProvider} connectivity inside app',
            ),
            onTap: () async {
              final result = await DnsService.instance.testConnection();
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(result.detail)),
              );
            },
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(
              'Routes app APIs, scrapers, images, subtitles, and ExoPlayer video '
              'streams through encrypted DNS-over-HTTPS without changing system '
              'settings. AdGuard also blocks known ad and tracker domains.',
              style: TextStyle(fontSize: 11, color: kTextVeryMuted),
            ),
          ),
        ],
      ),
    );
  }
}

/// Sort key ↔ enum, kept as strings in settings so `core/play_sources.dart`
/// never imports `data/torrent`.
TorrentSort _torrentSortFrom(String raw) => switch (raw) {
      'sizeAsc' => TorrentSort.sizeAsc,
      'sizeDesc' => TorrentSort.sizeDesc,
      'quality' => TorrentSort.quality,
      _ => TorrentSort.seeders,
    };

String _torrentSortKey(TorrentSort sort) => switch (sort) {
      TorrentSort.sizeAsc => 'sizeAsc',
      TorrentSort.sizeDesc => 'sizeDesc',
      TorrentSort.quality => 'quality',
      TorrentSort.seeders => 'seeders',
    };

/// The ISP/P2P warning. This is the one gate in the app that must not be
/// dismissible by a stray tap: [Enable] stays disabled until the checkbox is
/// ticked, and saying no leaves the source off.
Future<bool?> _showTorrentWarning(BuildContext context) {
  var understood = false;
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: kBackgroundCard,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheetState) => Padding(
        padding: EdgeInsets.fromLTRB(
            20, 20, 20, 20 + MediaQuery.of(ctx).viewPadding.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.warning_amber_rounded,
                    color: Colors.orangeAccent, size: 20),
                const SizedBox(width: 8),
                Text('Turn on torrent streaming?',
                    style: Theme.of(ctx).textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 14),
            const Text(
              'This is peer-to-peer BitTorrent, not a streaming site.',
              style: TextStyle(fontSize: 13, color: Colors.white),
            ),
            const SizedBox(height: 10),
            const Text(
              '• Your IP address is visible to every peer in the swarm.\n'
              '• Your ISP can see that you are torrenting and may send you '
              'copyright notices for what you download.\n'
              '• The files come from strangers, not from this app. Nobody '
              'checks them.\n'
              '• It uses more data, storage and battery than a stream, and it '
              'stops when you leave the player.',
              style: TextStyle(fontSize: 12, color: kTextMuted, height: 1.5),
            ),
            const SizedBox(height: 14),
            CheckboxListTile(
              value: understood,
              onChanged: (v) => setSheetState(() => understood = v ?? false),
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('I understand, and it is my call',
                  style: TextStyle(fontSize: 12.5)),
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: const Text('Cancel'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed:
                      understood ? () => Navigator.of(ctx).pop(true) : null,
                  child: const Text('Enable'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

/// Mirrors PlayTorrio's own "turn the P2P source off?" prompt, minus the
/// branding: turning it off stops anything currently playing from a swarm.
Future<bool?> _showP2pWarning(BuildContext context) {
  bool checked = false;
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AlertDialog(
        backgroundColor: kBackgroundCard,
        title: const Text('P2P playback'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'To play feeds the CDN refuses, this app joins a peer-to-peer '
              'swarm and downloads the video from other viewers.\n\n'
              'While a P2P stream is open, your device also uploads parts of '
              'that stream to others. That uses your data and battery, and '
              'your IP address is visible to the other peers.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            CheckboxListTile(
              value: checked,
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text(
                'I understand my device uploads to other viewers',
                style: TextStyle(fontSize: 12),
              ),
              onChanged: (v) => setDialogState(() => checked = v ?? false),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: checked ? () => Navigator.of(dialogContext).pop(true) : null,
            child: const Text('Enable'),
          ),
        ],
      ),
    ),
  );
}

Future<bool?> _confirmTorrentOff(BuildContext context) => showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kBackgroundCard,
        title: const Text('Turn off torrent streaming?'),
        content: const Text(
            'Play will go back to direct HTTP streams only, and any torrent '
            'that is playing now will stop.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Keep it on'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Turn off'),
          ),
        ],
      ),
    );


  /// Phone side of pairing: enter the code, approve it for this owner.
  Future<void> _approveTv(
      BuildContext context, WidgetRef ref, String? ownerId) async {
    void toast(String m) => ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(m)));

    if (ownerId == null || ownerId.isEmpty) {
      toast('Sign in first — the code transfers your account.');
      return;
    }
    final code = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kBackgroundCard,
        title: const Text('Approve a TV'),
        content: TextField(
          controller: code,
          autofocus: true,
          autocorrect: false,
          textCapitalization: TextCapitalization.characters,
          maxLength: 6,
          style: const TextStyle(
              letterSpacing: 6, fontSize: 22, fontWeight: FontWeight.w700),
          decoration: const InputDecoration(
            hintText: 'ABC123',
            helperText: 'The six characters on the TV',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Approve'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    final approved = await PairingService().approve(code.text, ownerId);
    log('phone: approve TV -> ${approved ? 'ok' : 'code not found'}');
    toast(approved
        ? 'TV approved — it will sign in on its own.'
        : 'That code was not found (typo, or it expired).');
  }

class _Section extends StatelessWidget {
  const _Section(this.title);
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
        child: Text(
          title.toUpperCase(),
          style: const TextStyle(
              fontSize: 11,
              letterSpacing: 0.8,
              fontWeight: FontWeight.w700,
              color: kTextVeryMuted),
        ),
      );
}

/// A labelled one-of-N choice, rendered as a list tile plus a dropdown so the
/// current value is always visible (the Android screen pops a dialog instead).
class _ChoiceSetting extends StatelessWidget {
  const _ChoiceSetting({
    required this.label,
    required this.value,
    required this.options,
    required this.onSelect,
  });

  final String label;
  final String value;
  final Map<String, String> options;
  final void Function(String value) onSelect;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text(label),
      subtitle: Text(options[value] ?? value,
          style: const TextStyle(color: kTextMuted)),
      trailing: PopupMenuButton<String>(
        color: kBackgroundCard,
        icon: const Icon(Icons.arrow_drop_down),
        onSelected: onSelect,
        itemBuilder: (_) => [
          for (final e in options.entries)
            PopupMenuItem(
              value: e.key,
              child: Row(
                children: [
                  if (e.key == value)
                    const Icon(Icons.check, size: 16, color: kPrimaryAccent),
                  const SizedBox(width: 6),
                  Text(e.value),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
