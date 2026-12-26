/// Settings, at 10 feet: a sections list on the left, the chosen section's
/// controls on the right — and a sign-in that never asks a remote to type an
/// email address.
///
/// Every control writes through the same `SettingsService` keys the phone uses
/// (`autoplay_enabled`, `show_title_overlay`, `auto_next`, `video_resize_mode`,
/// `stream_quality`, `resume_behavior`, `preferred_source`, torrent and P2P
/// flags), so a setting changed on the TV is the setting the phone reads back.
///
/// What is deliberately different from the phone:
///
/// * **Navigation haptics is not shown** — a TV has no vibrator (§4 row 13).
/// * **Torrent section states the ABI gate** instead of offering a switch that
///   cannot work on this device (§4 row 25, wired in P4).
/// * **Switches are rows**; sliders are steppers; choice sheets are dialogs.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/dns/dns_service.dart';
import '../../core/play_sources.dart';
import '../../data/source_settings.dart';
import '../../core/providers.dart';
import '../../core/settings_service.dart';
import '../../core/tv_abi.dart';
import '../../services/app_update_service.dart';
import '../../services/pairing_service.dart';
import '../../shared/logger.dart';
import '../../shared/motion.dart';
import '../../shared/tv_widgets.dart';

enum _Section { account, playback, network, torrent, sources }

class TvSettingsScreen extends ConsumerStatefulWidget {
  const TvSettingsScreen({super.key});

  @override
  ConsumerState<TvSettingsScreen> createState() => _TvSettingsScreenState();
}

class _TvSettingsScreenState extends ConsumerState<TvSettingsScreen> {
  _Section _section = _Section.account;
  String? _dnsTestStatus;
  bool _dnsTesting = false;
  final FocusNode _rightPaneNode = FocusNode(debugLabel: 'settings:rightPane');
  late final Map<_Section, FocusNode> _sectionNodes = {
    for (final s in _Section.values)
      s: FocusNode(debugLabel: 'settings:section:${s.name}'),
  };

  @override
  void dispose() {
    _rightPaneNode.dispose();
    for (final n in _sectionNodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  void _focusRightPane() {
    _rightPaneNode.requestFocus();
  }

  void _focusSection(_Section s) {
    setState(() => _section = s);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _rightPaneNode.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(playbackSettingsProvider);
    final auth = ref.watch(authStateProvider).value;

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Sections ────────────────────────────────────────────────────
          SizedBox(
            width: 240,
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.arrowRight): _focusRightPane,
              },
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Settings', style: TvText.section.copyWith(fontSize: 28)),
                  const SizedBox(height: 14),
                  for (final s in _Section.values)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: TvListRow(
                        focusNode: _sectionNodes[s],
                        title: _title(s),
                        focusId: 'settings:section:${s.name}',
                        autofocus: s == _section,
                        trailing: s == _section
                            ? const Icon(Icons.chevron_right,
                                color: kPrimaryAccent)
                            : null,
                        onSelect: () => _focusSection(s),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 24),
          // ── Controls ────────────────────────────────────────────────────
          Expanded(
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
                  _sectionNodes[_section]?.requestFocus();
                },
              },
              child: CrossSlideSwitcher(
                duration: AppMotion.fast,
                slideOffset: const Offset(0.02, 0),
                child: SingleChildScrollView(
                  key: ValueKey(_section),
                  padding: const EdgeInsets.only(bottom: 24),
                  child: switch (_section) {
                    _Section.account => _account(settings, auth),
                    _Section.playback => _playback(settings),
                    _Section.network => _network(settings),
                    _Section.torrent => _torrent(settings),
                    _Section.sources => _sources(settings),
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _title(_Section s) => switch (s) {
        _Section.account => 'Account',
        _Section.playback => 'Playback',
        _Section.network => 'Network & DNS',
        _Section.torrent => 'Torrent source',
        _Section.sources => 'Sources',
      };

  // ── Account ────────────────────────────────────────────────────────────────

  Widget _account(PlaybackSettings settings, dynamic auth) {
    final signedIn = auth?.canSync == true;
    final label = signedIn ? 'Signed in' : 'Not signed in';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Account', style: TvText.section),
        const SizedBox(height: 12),
        TvListRow(
          focusNode: _rightPaneNode,
          title: 'Check for updates',
          subtitle: 'Current version: ${AppUpdateService.currentVersion}',
          focusId: 'settings:account:update',
          trailing: const Icon(Icons.system_update_rounded, color: kTextMuted),
          onSelect: () async {
            final info = await AppUpdateService().checkUpdate();
            if (!mounted) return;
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
        const SizedBox(height: 8),
        TvListRow(
          title: label,
          subtitle: signedIn
              ? 'Playing as ${auth?.ownerId ?? 'unknown'}'
              : 'Sign in from your phone — no typing on the remote',
          focusId: 'settings:account:status',
          onSelect: () {},
        ),
        const SizedBox(height: 8),
        if (!signedIn)
          TvListRow(
            title: 'Sign in with a code',
            subtitle: 'Show a code here, approve it on your phone',
            focusId: 'settings:account:pair',
            autofocus: true,
            trailing: const Icon(Icons.chevron_right, color: kTextMuted),
            onSelect: _startPairing,
          )
        else
          TvListRow(
            title: 'Sign out',
            focusId: 'settings:account:signout',
            autofocus: true,
            onSelect: () async {
              await ref.read(authServiceProvider)?.signOut();
              log('tv settings: signed out');
              if (mounted) setState(() {});
            },
          ),
      ],
    );
  }

  /// The pairing flow: show a code, poll for the phone's approval, then sign in
  /// and pull the cloud.
  Future<void> _startPairing() async {
    final service = PairingService();
    final code = await service.create();
    if (code == null) {
      if (!mounted) return;
      await showTvDialog<void>(
        context,
        title: 'Pairing unavailable',
        message: 'This build cannot reach the cloud, so there is no code to '
            'approve. Sign in on the phone instead.',
        actions: const [
          TvDialogAction(label: 'OK', value: null, autofocus: true, primary: true),
        ],
      );
      return;
    }
    if (!mounted) return;

    // Show the code while the phone approves it.
    final approved = await showDialog<String?>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => _PairingDialog(code: code, service: service),
    );
    log('pairing: dialog closed approved=$approved mounted=$mounted');
    if (approved == null || !mounted) return;

    // Sign in (anonymous → the shared owner bucket the phone writes) and pull.
    try {
      final auth = ref.read(authServiceProvider);
      log('pairing: signing in (service=${auth == null ? 'absent' : 'ok'})');
      await auth?.signInAnonymously();
      log('sync: paired as $approved');
      await ref.read(cloudSyncProvider).syncAllFromCloud(approved);
      ref.invalidate(profilesProvider);
      ref.invalidate(watchlistProvider);
      ref.invalidate(continueWatchingProvider);
      if (!mounted) return;
      setState(() {});
      await showTvDialog<void>(
        context,
        title: 'Paired',
        message: 'This TV now uses your account ($approved).',
        actions: const [
          TvDialogAction(label: 'OK', value: null, autofocus: true, primary: true),
        ],
      );
    } catch (e) {
      log('sync: pairing failed: $e');
      if (!mounted) return;
      await showTvDialog<void>(
        context,
        title: 'Pairing failed',
        message: '$e',
        actions: const [
          TvDialogAction(label: 'OK', value: null, autofocus: true, primary: true),
        ],
      );
    }
  }

  // ── Playback ───────────────────────────────────────────────────────────────

  Widget _playback(PlaybackSettings s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Playback', style: TvText.section),
        const SizedBox(height: 12),
        _switchRow('Autoplay', s.autoplay, 'settings:autoplay', focusNode: _rightPaneNode,
            (v) => ref.read(settingsServiceProvider).setAutoplay(v)),
        _switchRow('Show title overlay', s.showTitle, 'settings:showtitle',
            (v) => ref.read(settingsServiceProvider).setShowTitle(v)),
        _switchRow('Auto next episode', s.autoNext, 'settings:autonext',
            (v) => ref.read(settingsServiceProvider).setAutoNext(v)),
        _switchRow('Next button', s.nextButton, 'settings:nextbutton',
            (v) => ref.read(settingsServiceProvider).setNextButton(v)),
        _switchRow('Reduced animations', s.reducedAnimations, 'settings:reducedanim',
            (v) => ref.read(settingsServiceProvider).setReducedAnimations(v)),
        _switchRow('Player debug info', s.showPlayerDebugInfo, 'settings:playerdebug',
            (v) => ref.read(settingsServiceProvider).setShowPlayerDebugInfo(v)),
        const SizedBox(height: 10),
        _choiceRow(
          'Video scale',
          s.videoResizeMode,
          const ['Fit', 'Fill'],
          'settings:scale',
          (v) => ref.read(settingsServiceProvider).setVideoResizeMode(v),
        ),
        _choiceRow(
          'Stream quality',
          s.streamQuality,
          const ['Auto', 'High', 'Low'],
          'settings:quality',
          (v) => ref.read(settingsServiceProvider).setStreamQuality(v),
        ),
        _choiceRow(
          'Subtitles',
          s.subtitleLang,
          const ['English', 'Spanish', 'French', 'Hindi', 'Russian', 'None'],
          'settings:subs',
          (v) => ref.read(settingsServiceProvider).setSubtitleLang(v),
        ),
        _choiceRow(
          'Resume behaviour',
          s.resumeBehavior,
          const ['Always', 'Ask'],
          'settings:resume',
          (v) => ref.read(settingsServiceProvider).setResumeBehavior(v),
        ),
        _choiceRow(
          'Skip intro',
          s.skipIntro,
          SettingsService.kSkipBehaviorOptions,
          'settings:skipintro',
          (v) => ref.read(settingsServiceProvider).setSkipIntro(v),
        ),
        _choiceRow(
          'Skip recap',
          s.skipRecap,
          SettingsService.kSkipBehaviorOptions,
          'settings:skiprecap',
          (v) => ref.read(settingsServiceProvider).setSkipRecap(v),
        ),
        _choiceRow(
          'Skip credits',
          s.skipCredits,
          SettingsService.kSkipBehaviorOptions,
          'settings:skipcredits',
          (v) => ref.read(settingsServiceProvider).setSkipCredits(v),
        ),
        _choiceRow(
          'Skip preview',
          s.skipPreview,
          SettingsService.kSkipBehaviorOptions,
          'settings:skippreview',
          (v) => ref.read(settingsServiceProvider).setSkipPreview(v),
        ),
      ],
    );
  }

  // ── Network / DNS ──────────────────────────────────────────────────────────

  Widget _network(PlaybackSettings s) {
    final current = DnsProvider.fromLabel(s.customDnsProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Network & DNS', style: TvText.section),
        const SizedBox(height: 12),
        TvListRow(
          focusNode: _rightPaneNode,
          title: 'Private DNS (DoH)',
          subtitle: '${current.label} — ${current.subtitle}',
          focusId: 'settings:network:dns',
          trailing: const Icon(Icons.chevron_right, color: kTextMuted),
          onSelect: () async {
            final picked = await showTvChoiceDialog<String>(
              context,
              title: 'Private DNS (App-Only)',
              choices: [
                for (final p in DnsProvider.values)
                  TvChoice(
                    label: p.label,
                    subtitle: p.subtitle,
                    value: p.label,
                    selected: p == current,
                  ),
              ],
            );
            if (picked == null) return;
            final svc = ref.read(settingsServiceProvider);
            await svc.setCustomDnsProvider(picked);
            DnsService.instance.setProvider(picked);
            ref.read(playbackSettingsProvider.notifier).set(svc.playback);
            if (mounted) setState(() => _dnsTestStatus = null);
          },
        ),
        const SizedBox(height: 8),
        TvListRow(
          title: _dnsTesting ? 'Testing DNS…' : 'Test DNS resolution',
          subtitle: _dnsTestStatus ?? 'Check connectivity with ${current.label}',
          focusId: 'settings:network:testdns',
          enabled: !_dnsTesting,
          trailing: const Icon(Icons.speed_rounded, color: kTextMuted),
          onSelect: () async {
            setState(() => _dnsTesting = true);
            final result = await DnsService.instance.testConnection();
            if (!mounted) return;
            setState(() {
              _dnsTesting = false;
              _dnsTestStatus = result.detail;
            });
          },
        ),
        const SizedBox(height: 12),
        const Text(
          'Applies DNS-over-HTTPS inside TMovies only (catalog, scrapers, '
          'subtitles, images, and ExoPlayer streams) without modifying TV '
          'system settings. Choose AdGuard to block ad & tracker domains, or '
          'Cloudflare (1.1.1.1) / Google (8.8.8.8) to bypass ISP DNS blocks.',
          style: TextStyle(fontSize: 13, color: kTextMuted, height: 1.4),
        ),
      ],
    );
  }

  // ── Torrent ────────────────────────────────────────────────────────────────

  Widget _torrent(PlaybackSettings s) {
    final abi = ref.watch(deviceAbiProvider);
    final blocked = ref.watch(torrentEngineBlockedProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Torrent source', style: TvText.section),
        const SizedBox(height: 12),
        if (blocked) ...[
          TvUnavailableNote(
            title: 'Torrent engine unavailable on this device',
            reason: torrentUnavailableReason(abi),
            icon: Icons.cloud_off,
          ),
          const SizedBox(height: 12),
        ],
        _switchRow(
          'Torrent streaming',
          s.torrentReady,
          'settings:torrent',
          focusNode: _rightPaneNode,
          blocked
              ? null
              : (v) async {
                  final service = ref.read(settingsServiceProvider);
                  if (!v) {
                    await service.setTorrentEnabled(false);
                    return;
                  }
                  if (s.torrentAcknowledged) {
                    await service.setTorrentEnabled(true);
                    return;
                  }
                  // The warning is a dialog on TV, never a sheet.
                  final accepted = await showTvDialog<bool>(
                    context,
                    title: 'Turn on torrent streaming?',
                    message: 'This plays from peer-to-peer swarms: your IP '
                        'address is visible to other peers and your ISP may '
                        'send notices about what you download.',
                    actions: const [
                      TvDialogAction(label: 'Cancel', value: false, autofocus: true),
                      TvDialogAction(
                          label: 'Turn on', value: true, primary: true),
                    ],
                  );
                  if (accepted == true) {
                    await service.setTorrentEnabled(true);
                    await service.setTorrentAcknowledged(true);
                  }
                },
        ),
      ],
    );
  }

  /// Which scrapers are asked. Everything is on by default; a dead or noisy
  /// source can be switched off here without another build.
  Widget _sources(PlaybackSettings s) {
    final sources = ref.watch(sourceSettingsProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Sources', style: TvText.section),
        const SizedBox(height: 12),
        for (final id in sources.order)
          _switchRow(
            id,
            !sources.disabled.contains(id),
            'settings:src:$id',
            (v) => ref.read(sourceSettingsProvider.notifier).setEnabled(id, v),
          ),
      ],
    );
  }

  Widget _switchRow(String label, bool value, String id,
      Future<void> Function(bool)? onChange, {FocusNode? focusNode}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: TvListRow(
        focusNode: focusNode,
        title: label,
        focusId: id,
        enabled: onChange != null,
        trailing: Text(
          value ? 'On' : 'Off',
          style: TextStyle(
            fontSize: TvDims.body,
            fontWeight: FontWeight.w600,
            color: value ? kPrimaryAccent : kTextVeryMuted,
          ),
        ),
        onSelect: onChange == null
            ? null
            : () async {
                await onChange(!value);
                if (!mounted) return;
                final svc = ref.read(settingsServiceProvider);
                ref.read(playbackSettingsProvider.notifier).set(svc.playback);
              },
      ),
    );
  }

  Widget _choiceRow(String label, String value, List<String> options, String id,
      Future<void> Function(String) onPick, {FocusNode? focusNode}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: TvListRow(
        focusNode: focusNode,
        title: label,
        subtitle: value,
        focusId: id,
        trailing: const Icon(Icons.chevron_right, color: kTextMuted),
        onSelect: () async {
          final picked = await showTvChoiceDialog<String>(
            context,
            title: label,
            choices: [
              for (final o in options)
                TvChoice(label: o, value: o, selected: o == value),
            ],
          );
          if (picked != null) {
            await onPick(picked);
            final svc = ref.read(settingsServiceProvider);
            ref.read(playbackSettingsProvider.notifier).set(svc.playback);
          }
        },
      ),
    );
  }
}

/// Shows the code and waits for the phone. Owns its own poll loop so leaving the
/// dialog cancels it.
class _PairingDialog extends StatefulWidget {
  const _PairingDialog({required this.code, required this.service});

  final String code;
  final PairingService service;

  @override
  State<_PairingDialog> createState() => _PairingDialogState();
}

class _PairingDialogState extends State<_PairingDialog> {
  String? _owner;
  bool _timedOut = false;

  @override
  void initState() {
    super.initState();
    widget.service.awaitApproval(widget.code).then((owner) {
      if (!mounted) return;
      if (owner == null) {
        setState(() => _timedOut = true);
        return;
      }
      setState(() => _owner = owner);
      // Let the success frame paint before dismissing.
      Future<void>.delayed(const Duration(milliseconds: 600), () {
        if (mounted) Navigator.of(context).pop(owner);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: kBackgroundCard,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Padding(
          padding: const EdgeInsets.all(26),
          child: FocusTraversalGroup(
            policy: ReadingOrderTraversalPolicy(),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Sign in on your phone', style: TvText.section),
                const SizedBox(height: 10),
                Text(
                  'Open TMovies on your phone → Settings → Approve a TV, then '
                  'enter this code:',
                  style: TvText.muted,
                ),
                const SizedBox(height: 20),
                Center(
                  child: Text(
                    widget.code.split('').join('  '),
                    style: const TextStyle(
                      fontFamily: 'SFProDisplay',
                      fontSize: 52,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 2,
                      color: kTextMain,
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  _owner != null
                      ? 'Approved — signing in…'
                      : _timedOut
                          ? 'This code expired. Close and try again.'
                          : 'Waiting for approval…',
                  style: TvText.caption.copyWith(
                    color: _owner != null ? kGreenMatch : kTextMuted,
                  ),
                ),
                const SizedBox(height: 18),
                Align(
                  alignment: Alignment.centerRight,
                  child: TvButton(
                    label: 'Close',
                    autofocus: true,
                    focusId: 'pairing:close',
                    onSelect: () => Navigator.of(context).pop(null),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
