/// Live TV, at 10 feet: two panes — groups on the left, channels on the right —
/// over the same `IptvController` the phone uses.
///
/// The phone's Live TV is a hub (catalogue scrape → verified portals → section
/// picker → categories → channels) because a touch user browses; a TV user wants
/// the channel list on screen and the remote on the groups. So the TV surface
/// keeps the same controller and the same URL building (`IptvClient.streamUrl`)
/// and changes only the geometry:
///
/// * no active portal → a focusable portal list (the entry point);
/// * active portal → categories (left, focusable) and `visibleStreams` (right);
/// * OK on a channel → `LivePlayerScreen`, the phone's own player.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../models/iptv/iptv_models.dart';
import '../../services/iptv/iptv_network.dart';
import '../../shared/logger.dart';
import '../../shared/tv_widgets.dart';
import 'iptv_controller.dart';
import 'live_player_screen.dart';

class TvLiveTvScreen extends ConsumerStatefulWidget {
  const TvLiveTvScreen({super.key});

  @override
  ConsumerState<TvLiveTvScreen> createState() => _TvLiveTvScreenState();
}

class _TvLiveTvScreenState extends ConsumerState<TvLiveTvScreen> {
  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(iptvControllerProvider.notifier);
    final state = ref.watch(iptvControllerProvider);

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: state.activePortal == null
          ? _PortalList(state: state, controller: controller)
          : _TwoPane(state: state, controller: controller),
    );
  }
}

/// Entry point: the portals this account already has. The catalogue scrape is
/// still available from here (the phone's "Get more"), but a TV finds what it
/// already owns first.
class _PortalList extends StatelessWidget {
  const _PortalList({required this.state, required this.controller});

  final IptvState state;
  final IptvController controller;

  @override
  Widget build(BuildContext context) {
    final portals = <VerifiedPortal>[...state.verified, ...controller.manualVerified];
    final playlists = state.playlists;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('Live TV', style: TvText.section.copyWith(fontSize: 30)),
            const SizedBox(width: 14),
            if (state.isScraping)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            const Spacer(),
            TvButton(
              label: state.isScraping ? 'Looking…' : 'Find more sources',
              focusId: 'livetv:scrape',
              // §5.2: every route autofocuses its first meaningful item. With
              // nothing focused the remote appears dead — measured here: the
              // screen opened with no focus and OK did nothing at all.
              autofocus: portals.isEmpty && playlists.isEmpty,
              onSelect: state.isScraping ? () {} : () => controller.scrape(),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          state.statusText.isEmpty
              ? 'Choose a source to list its channels'
              : state.statusText,
          style: TvText.caption,
        ),
        const SizedBox(height: 16),
        Expanded(
          child: (portals.isEmpty && playlists.isEmpty)
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.live_tv_outlined,
                          size: 54, color: kTextVeryMuted),
                      const SizedBox(height: 16),
                      Text('No sources yet', style: TvText.section),
                      const SizedBox(height: 8),
                      Text(
                        'Use "Find more sources" to look for portals on this '
                        'device, or add an M3U playlist from Settings on your phone.',
                        style: TvText.caption,
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.only(bottom: 24),
                  children: [
                    for (var i = 0; i < portals.length; i++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: TvListRow(
                          autofocus: i == 0 && playlists.isEmpty,
                          title: portals[i].name,
                          subtitle: 'expires ${portals[i].expiry} · '
                              '${portals[i].activeConnections}/${portals[i].maxConnections} connections',
                          focusId: 'livetv:portal:${portals[i].name}',
                          trailing: const Icon(Icons.chevron_right,
                              color: kTextMuted),
                          onSelect: () => controller.openSection(
                              portals[i], IptvSection.live),
                        ),
                      ),
                    for (var j = 0; j < playlists.length; j++)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: TvListRow(
                          autofocus: portals.isEmpty && j == 0,
                          title: playlists[j].name,
                          subtitle:
                              '${playlists[j].channels.length} channels · M3U',
                          focusId: 'livetv:playlist:${playlists[j].name}',
                          trailing: const Icon(Icons.chevron_right,
                              color: kTextMuted),
                          // Playlists live in their own view on the phone; the
                          // TV path opens that view rather than inventing a
                          // second way to play them.
                          onSelect: controller.openPlaylists,
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

/// The 10-foot channel browser: groups left, channels right.
class _TwoPane extends StatefulWidget {
  const _TwoPane({required this.state, required this.controller});

  final IptvState state;
  final IptvController controller;

  @override
  State<_TwoPane> createState() => _TwoPaneState();
}

class _TwoPaneState extends State<_TwoPane> {
  final FocusNode _sourcesNode = FocusNode(debugLabel: 'livetv:sources');

  @override
  void dispose() {
    _sourcesNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final controller = widget.controller;
    final channels = controller.visibleStreams;
    final categories = state.categories;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        controller.goHome();
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              TvButton(
                focusNode: _sourcesNode,
                label: 'Sources',
                icon: Icons.input,
                focusId: 'livetv:back',
                onSelect: () {
                  controller.goHome();
                },
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  state.activePortal?.name ?? 'Live TV',
                  style: TvText.section.copyWith(fontSize: 26),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text('${channels.length} channels', style: TvText.caption),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.arrowUp): () {
                  _sourcesNode.requestFocus();
                },
              },
              child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // ── Groups ───────────────────────────────────────────────────
              SizedBox(
                width: 240,
                child: categories.isEmpty
                    ? const SizedBox.shrink()
                    : ListView(
                        padding: const EdgeInsets.only(bottom: 24),
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: TvListRow(
                              title: 'All channels',
                              focusId: 'livetv:cat:all',
                              subtitle: '${state.streams.length}',
                              onSelect: () => controller.selectCategory(null),
                            ),
                          ),
                          for (final c in categories)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: TvListRow(
                                title: c.name,
                                subtitle: '',
                                focusId: 'livetv:cat:${c.id}',
                                onSelect: () => controller.selectCategory(c.id),
                              ),
                            ),
                        ],
                      ),
              ),
              const SizedBox(width: 20),
              // ── Channels ─────────────────────────────────────────────────
              Expanded(
                child: state.isLoading
                    ? const Center(child: CircularProgressIndicator())
                    : channels.isEmpty
                        ? Center(
                            child: Text(
                              state.error ?? 'No channels in this group.',
                              style: TvText.muted,
                              textAlign: TextAlign.center,
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.only(bottom: 24),
                            itemCount: channels.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 2),
                            itemBuilder: (context, i) => TvListRow(
                              // The first channel takes focus: DPAD-LEFT moves
                              // into the groups, which is where a user who
                              // wants a different category goes.
                              autofocus: i == 0,
                              title: channels[i].name,
                              subtitle: channels[i].containerExt.toUpperCase(),
                              focusId: 'livetv:ch:${channels[i].streamId}',
                              trailing: const Icon(Icons.play_arrow_rounded,
                                  color: kTextMuted),
                              onSelect: () => _play(channels[i]),
                            ),
                          ),
              ),
            ],
          ),
        ),
      ),
    ],
  ),
);
  }

  void _play(IptvStream s) {
    final portal = widget.state.activePortal;
    if (portal == null) return;
    final url = IptvClient.streamUrl(portal.portal, s);
    if (url == null) {
      log('tv livetv: no url for ${s.name}');
      return;
    }
    log('tv livetv: playing ${s.name}');
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => LivePlayerScreen(
          title: s.name,
          streamUrl: url,
          logo: s.icon,
          headers: const {},
        ),
      ),
    );
  }
}
