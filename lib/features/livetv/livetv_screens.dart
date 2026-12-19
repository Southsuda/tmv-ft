/// Live TV screens: home, portal list, channels hub, portal browser.
///
/// One file because these four views are one state machine
/// (`IptvController.view`) and splitting them across files would only obscure
/// that. Back is an enum transition, so it can never disagree with what is on
/// screen — the classic failure when navigation is a mix of routes and flags.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/providers.dart';
import '../../models/iptv/iptv_models.dart';
import '../../models/iptv/m3u_models.dart';
import '../../services/iptv/hardcoded_channels.dart';
import '../../services/iptv/iptv_network.dart';
import '../../services/iptv/iptv_scraper.dart';
import 'iptv_controller.dart';
import 'live_player_screen.dart';
import 'tv_livetv_screen.dart';

class LiveTvScreen extends ConsumerWidget {
  const LiveTvScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // TV: two-pane groups/channels over the same controller. The phone hub
    // below is untouched.
    if (ref.watch(isTvProvider)) return const TvLiveTvScreen();
    final state = ref.watch(iptvControllerProvider);
    final controller = ref.read(iptvControllerProvider.notifier);

    return Scaffold(
      appBar: AppBar(
        title: Text(_titleFor(state.view)),
        leading: state.view == IptvView.home
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: () => context.pop(),
              )
            : IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: controller.back,
              ),
        actions: [
          IconButton(
            tooltip: 'More',
            icon: const Icon(Icons.more_vert),
            onPressed: () => _showLiveTvMenu(context, state, controller),
          ),
        ],
      ),
      body: switch (state.view) {
        IptvView.home => _Home(state: state, controller: controller),
        IptvView.portalList => _PortalList(state: state, controller: controller),
        IptvView.channelsHub => _ChannelsHub(state: state, controller: controller),
        IptvView.channelResults => _ChannelResults(state: state, controller: controller),
        IptvView.sectionPick => _SectionPicker(state: state, controller: controller),
        IptvView.browser => _PortalBrowser(state: state, controller: controller),
        IptvView.episodeList => _EpisodeList(state: state, controller: controller),
        IptvView.m3uPlaylists => _Playlists(state: state, controller: controller),
      },
    );
  }

  static void _showLiveTvMenu(
      BuildContext context, IptvState state, IptvController controller) {
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      backgroundColor: kBackgroundCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(kRadiusSheet)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              if (state.view == IptvView.browser &&
                  state.activeSection == IptvSection.live)
                ListTile(
                  leading: const Icon(Icons.network_check),
                  title: const Text('Check which work'),
                  enabled: !state.isCheckingAlive,
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    unawaited(controller.checkAlive());
                  },
                ),
              if (state.view != IptvView.m3uPlaylists)
                ListTile(
                  leading: const Icon(Icons.playlist_play),
                  title: const Text('M3U playlists'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    controller.openPlaylists();
                  },
                ),
              if (state.view != IptvView.portalList)
                ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: const Text('Portals'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    controller.openPortalList();
                  },
                ),
              if (state.activePortal != null &&
                  state.view != IptvView.sectionPick)
                ListTile(
                  leading: const Icon(Icons.category_outlined),
                  title: const Text('Sections'),
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    final portal = state.activePortal;
                    if (portal != null) controller.openSectionPicker(portal);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  static String _titleFor(IptvView view) => switch (view) {
        IptvView.home => 'Live TV',
        IptvView.portalList => 'Portals',
        IptvView.channelsHub => 'Find a channel',
        IptvView.channelResults => 'Results',
        IptvView.sectionPick => 'Choose a section',
        IptvView.browser => 'Browse',
        IptvView.episodeList => 'Episodes',
        IptvView.m3uPlaylists => 'M3U playlists',
      };
}

// ── home ────────────────────────────────────────────────────────────────────

class _Home extends StatelessWidget {
  const _Home({required this.state, required this.controller});

  final IptvState state;
  final IptvController controller;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        ListTile(
          leading: const Icon(Icons.vpn_lock_outlined),
          title: const Text('Portals'),
          subtitle: Text(state.verified.isEmpty
              ? 'Harvest verified Xtream portals'
              : '${state.verified.length} verified'),
          trailing: const Icon(Icons.chevron_right),
          onTap: controller.openPortalList,
        ),
        ListTile(
          leading: const Icon(Icons.live_tv_outlined),
          title: const Text('Find a channel'),
          subtitle: const Text('Search every portal for one channel'),
          trailing: const Icon(Icons.chevron_right),
          onTap: controller.openChannelsHub,
        ),
        ListTile(
          leading: const Icon(Icons.playlist_play),
          title: const Text('M3U playlists'),
          subtitle: Text(state.playlists.isEmpty
              ? 'Add a playlist URL'
              : '${state.playlists.length} playlist(s)'),
          trailing: const Icon(Icons.chevron_right),
          onTap: controller.openPlaylists,
        ),
        if (state.verified.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
            child: Column(
              children: [
                const Text(
                  'No portals yet. Everything here needs at least one working '
                  'portal before it can show a channel.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: kTextMuted, fontSize: 12),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  style:
                      FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
                  onPressed: () {
                    controller.openPortalList();
                    controller.scrape();
                  },
                  child: const Text('Find portals'),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

// ── portal list ─────────────────────────────────────────────────────────────

class _PortalList extends ConsumerWidget {
  const _PortalList({required this.state, required this.controller});

  final IptvState state;
  final IptvController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: SegmentedButton<IptvCatalogSource>(
                  segments: [
                    for (final s in IptvCatalogSource.values)
                      ButtonSegment(
                        value: s,
                        label: Text(s.label),
                        tooltip: s.description,
                      ),
                  ],
                  selected: {state.scrapeSource},
                  onSelectionChanged: (sel) =>
                      controller.setScrapeSource(sel.first),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Import portals from the old browser tool',
                icon: const Icon(Icons.upload_file),
                onPressed: () => _importDialog(context, ref, controller),
              ),
              IconButton(
                tooltip: 'Add a portal by hand',
                icon: const Icon(Icons.add),
                onPressed: () => _addPortalDialog(context, ref, controller),
              ),
            ],
          ),
        ),
        if (state.statusText.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Row(
              children: [
                if (state.isScraping)
                  const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                if (state.isScraping) const SizedBox(width: 10),
                Expanded(
                  child: Text(state.statusText,
                      style: const TextStyle(
                          fontSize: 12, color: kTextMuted)),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
                onPressed: state.isScraping ? null : controller.scrape,
                child: Text(state.verified.isEmpty ? 'Find portals' : 'Find more'),
              ),
              const SizedBox(width: 8),
              if (state.canGetMore)
                OutlinedButton(
                  onPressed: state.isScraping ? null : controller.getMore,
                  child: const Text('Get more'),
                ),
              const Spacer(),
              if (state.verified.isNotEmpty)
                TextButton(
                  onPressed: state.isScraping ? null : controller.reVerifyManual,
                  child: const Text('Re-check mine'),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: state.verified.isEmpty
              ? const Center(
                  child: Text('No verified portals yet.',
                      style: TextStyle(color: kTextMuted)))
              : ListView.builder(
                  itemCount: state.verified.length,
                  itemBuilder: (context, i) {
                    final v = state.verified[i];
                    return ListTile(
                      leading: Icon(
                        controller.isFavouritePortal(v.key)
                            ? Icons.star
                            : Icons.star_border,
                        color: controller.isFavouritePortal(v.key)
                            ? kPrimaryAccent
                            : null,
                      ),
                      title: Text(v.name.isEmpty ? v.portal.url : v.name),
                      subtitle: Text(
                        '${v.portal.source} · expires ${v.expiry} · '
                        '${v.activeConnections}/${v.maxConnections} conns'
                        '${v.counts == null ? '' : ' · ${v.counts!.channels} ch'}',
                        style: const TextStyle(fontSize: 11),
                      ),
                      trailing: IconButton(
                        icon: const Icon(Icons.more_vert),
                        onPressed: () => _showPortalActions(context, controller, v),
                      ),
                      onTap: () => controller.openSectionPicker(v),
                    );
                  },
                ),
        ),
      ],
    );
  }

  void _showPortalActions(
      BuildContext context, IptvController controller, VerifiedPortal v) {
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      backgroundColor: kBackgroundCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(kRadiusSheet)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text(
                  v.name.isEmpty ? v.portal.url : v.name,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Divider(),
              ListTile(
                leading: Icon(
                  controller.isFavouritePortal(v.key)
                      ? Icons.star
                      : Icons.star_border,
                  color: controller.isFavouritePortal(v.key)
                      ? kPrimaryAccent
                      : null,
                ),
                title: Text(controller.isFavouritePortal(v.key)
                    ? 'Unfavourite'
                    : 'Favourite'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  controller.toggleFavouritePortal(v.key);
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Edit'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _editPortalDialog(context, controller, v);
                },
              ),
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.redAccent),
                title: const Text('Delete',
                    style: TextStyle(color: Colors.redAccent)),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  final confirm = await showDialog<bool>(
                    context: context,
                    useRootNavigator: true,
                    builder: (ctx) => AlertDialog(
                      backgroundColor: kBackgroundCard,
                      title: const Text('Delete portal?'),
                      content: Text(
                          'Remove "${v.name.isEmpty ? v.portal.url : v.name}"?'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(ctx).pop(false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                              backgroundColor: Colors.red),
                          onPressed: () => Navigator.of(ctx).pop(true),
                          child: const Text('Delete'),
                        ),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    await controller.deletePortals({v.key});
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editPortalDialog(
      BuildContext context, IptvController controller, VerifiedPortal v) async {
    final name = TextEditingController(text: v.name);
    final url = TextEditingController(text: v.portal.url);
    final user = TextEditingController(text: v.portal.username);
    final pass = TextEditingController(text: v.portal.password);
    final save = await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: kBackgroundCard,
        title: const Text('Edit portal'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Display name'),
              ),
              TextField(
                controller: url,
                decoration: const InputDecoration(labelText: 'Portal URL'),
              ),
              TextField(
                controller: user,
                decoration: const InputDecoration(labelText: 'Username'),
              ),
              TextField(
                controller: pass,
                decoration: const InputDecoration(labelText: 'Password'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (save == true) {
      final ok = await controller.editPortal(
        oldKey: v.key,
        name: name.text,
        url: url.text,
        username: user.text,
        password: pass.text,
      );
      if (context.mounted && !ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(controller.state.error ?? 'Edit failed')),
        );
      }
    }
  }

  Future<void> _addPortalDialog(
      BuildContext context, WidgetRef ref, IptvController controller) async {
    final url = TextEditingController();
    final user = TextEditingController();
    final pass = TextEditingController();
    final accepted = await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: kBackgroundCard,
        title: const Text('Add portal'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: url,
                decoration: const InputDecoration(labelText: 'Server URL')),
            TextField(
                controller: user,
                decoration: const InputDecoration(labelText: 'Username')),
            TextField(
                controller: pass,
                decoration: const InputDecoration(labelText: 'Password')),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Verify'),
          ),
        ],
      ),
    );
    if (accepted != true) return;

    final ok = await controller.addManual(
      url: url.text,
      username: user.text,
      password: pass.text,
    );
    if (!context.mounted) return;
    final error = ref.read(iptvControllerProvider).error;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(ok ? 'Portal added.' : (error ?? 'Could not add that portal.')),
    ));
  }

  Future<void> _importDialog(
      BuildContext context, WidgetRef ref, IptvController controller) async {
    final text = TextEditingController();
    final done = await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: kBackgroundCard,
        title: const Text('Import portals'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Paste the JSON exported by the standalone PlayTorrio IPTV '
              'Generator. The same format is accepted.',
              style: TextStyle(fontSize: 11, color: kTextMuted),
            ),
            const SizedBox(height: 12),
            TextField(
                controller: text, maxLines: 6, decoration: const InputDecoration()),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
            onPressed: () async {
              Navigator.of(dialogContext).pop(true);
              await controller.importFromJson(text.text);
            },
            child: const Text('Import'),
          ),
        ],
      ),
    );
    if (done == true && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ref.read(iptvControllerProvider).statusText)));
    }
  }
}

// ── channels hub ────────────────────────────────────────────────────────────

class _ChannelsHub extends StatelessWidget {
  const _ChannelsHub({required this.state, required this.controller});

  final IptvState state;
  final IptvController controller;

  @override
  Widget build(BuildContext context) {
    final channels = HardcodedChannels.categories;
    if (state.verified.isEmpty) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Find at least one verified portal first — that is what gets '
            'searched for these channels.',
            textAlign: TextAlign.center,
            style: TextStyle(color: kTextMuted),
          ),
        ),
      );
    }
    return ListView.builder(
      itemCount: channels.length,
      itemBuilder: (context, i) {
        final c = channels[i];
        return ListTile(
          leading: const Icon(Icons.search, color: kPrimaryAccent),
          title: Text(c.name),
          subtitle: Text(
              'looks for ${c.keywords.take(2).join(', ')} across your portals',
              style: const TextStyle(fontSize: 11)),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => controller.openChannel(c),
        );
      },
    );
  }
}

class _ChannelResults extends StatelessWidget {
  const _ChannelResults({required this.state, required this.controller});

  final IptvState state;
  final IptvController controller;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  state.channelStatus.isEmpty
                      ? state.activeChannel?.name ?? ''
                      : state.channelStatus,
                  style: const TextStyle(fontSize: 12, color: kTextMuted),
                ),
              ),
              if (state.channelIsRunning)
                TextButton(
                  onPressed: controller.stopChannelScan,
                  child: const Text('Stop'),
                )
              else
                TextButton(
                  onPressed: () =>
                      controller.runChannelScan(state.activeChannel!),
                  child: const Text('Scan more'),
                ),
            ],
          ),
        ),
        if (state.channelIsRunning) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: state.channelResults.isEmpty
              ? const Center(
                  child: Text('Nothing yet.',
                      style: TextStyle(color: kTextMuted)))
              : ListView.builder(
                  itemCount: state.channelResults.length,
                  itemBuilder: (context, i) {
                    final hit = state.channelResults[i];
                    final isFav = state.favouriteHitUrls.contains(hit.streamUrl);
                    return ListTile(
                      leading: Icon(isFav ? Icons.star : Icons.play_circle_outline,
                          color: isFav ? kPrimaryAccent : null),
                      title: Text(hit.stream.name),
                      subtitle: Text(
                          '${hit.portal.name.isEmpty ? hit.portal.portal.url : hit.portal.name}'
                          ' · ${hit.stream.containerExt}',
                          style: const TextStyle(fontSize: 11)),
                      onTap: () => _play(context, hit),
                    );
                  },
                ),
        ),
      ],
    );
  }

  void _play(BuildContext context, ChannelHit hit) {
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
      builder: (_) => LivePlayerScreen(
        title: hit.stream.name,
        streamUrl: hit.streamUrl,
        logo: hit.stream.icon,
        // Xtream panels check these, and some refuse a bare request.
        headers: const {},
      ),
    ));
  }
}

// ── section picker ──────────────────────────────────────────────────────────

class _SectionPicker extends StatelessWidget {
  const _SectionPicker({required this.state, required this.controller});

  final IptvState state;
  final IptvController controller;

  @override
  Widget build(BuildContext context) {
    final portal = state.activePortal;
    if (portal == null) return const SizedBox.shrink();
    return ListView(
      children: [
        for (final s in IptvSection.values)
          ListTile(
            leading: Icon(s == IptvSection.live
                ? Icons.live_tv
                : s == IptvSection.vod
                    ? Icons.movie
                    : Icons.tv),
            title: Text(s.label),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => controller.openSection(portal, s),
          ),
      ],
    );
  }
}

// ── portal browser ──────────────────────────────────────────────────────────

class _PortalBrowser extends ConsumerStatefulWidget {
  const _PortalBrowser({required this.state, required this.controller});

  final IptvState state;
  final IptvController controller;

  @override
  ConsumerState<_PortalBrowser> createState() => _PortalBrowserState();
}

class _PortalBrowserState extends ConsumerState<_PortalBrowser> {
  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final controller = widget.controller;

    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.error != null) {
      return Center(child: Text(state.error!, style: const TextStyle(color: kTextMuted)));
    }

    final streams = controller.visibleStreams;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: TextField(
            onChanged: controller.setSearch,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Filter channels',
              isDense: true,
            ),
          ),
        ),
        if (state.activeSection == IptvSection.live)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                if (state.isCheckingAlive)
                  Text(
                      'Checking ${state.aliveChecked}/${state.aliveTotal}…',
                      style: const TextStyle(fontSize: 11, color: kTextMuted))
                else if (state.aliveStreamIds.isNotEmpty)
                  Text('${state.aliveStreamIds.length} confirmed alive',
                      style: const TextStyle(fontSize: 11, color: kTextMuted)),
                const Spacer(),
                TextButton(
                  onPressed: state.isCheckingAlive ? null : controller.checkAlive,
                  child: Text(state.aliveStreamIds.isEmpty
                      ? 'Check which work'
                      : 'Re-check'),
                ),
              ],
            ),
          ),
        if (state.categories.length > 1)
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: [
                for (final c in state.categories)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(c.name),
                      selected: state.selectedCategoryId == c.id,
                      onSelected: (_) => controller.selectCategory(c.id),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: streams.isEmpty
              ? const Center(
                  child: Text('No channels here.',
                      style: TextStyle(color: kTextMuted)))
              : ListView.builder(
                  itemCount: streams.length,
                  itemBuilder: (context, i) {
                    final s = streams[i];
                    final dead = state.activeSection == IptvSection.live &&
                        state.aliveStreamIds.isNotEmpty &&
                        !state.aliveStreamIds.contains(s.streamId);
                    return ListTile(
                      leading: Icon(
                        s.kind == 'series'
                            ? Icons.tv
                            : dead
                                ? Icons.error_outline
                                : Icons.play_circle_outline,
                        color: dead ? Colors.white24 : null,
                        size: 22,
                      ),
                      title: Text(
                        s.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: dead ? Colors.white38 : null,
                            fontSize: 13),
                      ),
                      onTap: () {
                        if (s.kind == 'series') {
                          controller.openSeries(s);
                        } else {
                          final url =
                              IptvClient.streamUrl(state.activePortal!.portal, s);
                          if (url == null) return;
                          Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
                            builder: (_) => LivePlayerScreen(
                                title: s.name,
                                streamUrl: url,
                                logo: s.icon),
                          ));
                        }
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }
}

// ── episodes ────────────────────────────────────────────────────────────────

class _EpisodeList extends StatelessWidget {
  const _EpisodeList({required this.state, required this.controller});

  final IptvState state;
  final IptvController controller;

  @override
  Widget build(BuildContext context) {
    if (state.isLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state.episodes.isEmpty) {
      return const Center(
          child: Text('No episodes.', style: TextStyle(color: kTextMuted)));
    }
    final portal = state.activePortal;
    final s = state.activeSeries;
    return ListView.builder(
      itemCount: state.episodes.length,
      itemBuilder: (context, i) {
        final e = state.episodes[i];
        return ListTile(
          leading: Text('S${e.season}E${e.episode}',
              style: const TextStyle(color: kPrimaryAccent, fontSize: 12)),
          title: Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          onTap: portal == null
              ? null
              : () {
                    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
                      builder: (_) => LivePlayerScreen(
                        title: '${s?.stream.name ?? ""} - S${e.season}E${e.episode} ${e.title}',
                        streamUrl: IptvClient.episodeUrl(portal.portal, e),
                        logo: s?.stream.icon ?? '',
                      ),
                    ));
                },
        );
      },
    );
  }
}

// ── playlists ───────────────────────────────────────────────────────────────

class _Playlists extends ConsumerWidget {
  const _Playlists({required this.state, required this.controller});

  final IptvState state;
  final IptvController controller;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      floatingActionButton: FloatingActionButton(
        backgroundColor: kPrimaryAccent,
        onPressed: () => _addPlaylist(context, controller),
        child: const Icon(Icons.add),
      ),
      body: state.playlists.isEmpty
          ? const Center(
              child: Text('No playlists yet.',
                  style: TextStyle(color: kTextMuted)))
          : ListView.builder(
              itemCount: state.playlists.length,
              itemBuilder: (context, i) {
                final p = state.playlists[i];
                final groups = _groupCounts(p);
                return ExpansionTile(
                  title: Text(p.name),
                  subtitle: Text(
                      '${p.channels.length} channels · ${groups.length} groups',
                      style: const TextStyle(fontSize: 11)),
                  trailing: IconButton(
                    icon: const Icon(Icons.more_vert),
                    onPressed: () => _showPlaylistActions(context, controller, p),
                  ),
                  children: [
                    for (final entry in groups.entries)
                      ListTile(
                        dense: true,
                        title: Text(entry.key),
                        trailing: Text('${entry.value.length}'),
                        onTap: () => _browse(context, p, entry.key),
                      ),
                  ],
                );
              },
            ),
    );
  }

  static Map<String, List<M3uChannel>> _groupCounts(M3uPlaylist p) {
    final out = <String, List<M3uChannel>>{};
    for (final c in p.channels) {
      out.putIfAbsent(c.group.isEmpty ? 'Uncategorised' : c.group, () => []).add(c);
    }
    return out;
  }

  void _browse(BuildContext context, M3uPlaylist playlist, String group) {
    final channels = playlist.channels
        .where((c) => (c.group.isEmpty ? 'Uncategorised' : c.group) == group)
        .toList();
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        appBar: AppBar(title: Text(group)),
        body: ListView.builder(
          itemCount: channels.length,
          itemBuilder: (context, i) {
            final c = channels[i];
            return ListTile(
              leading: const Icon(Icons.play_circle_outline),
              title: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              onTap: () => Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(
                builder: (_) => LivePlayerScreen(
                    title: c.name, streamUrl: c.url, logo: c.logo),
              )),
            );
          },
        ),
      ),
    ));
  }

  void _showPlaylistActions(
      BuildContext context, IptvController controller, M3uPlaylist p) {
    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      backgroundColor: kBackgroundCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(kRadiusSheet)),
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Text(
                  p.name,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: const Text('Edit'),
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _editPlaylistDialog(context, controller, p);
                },
              ),
              if (p.sourceUrl != null && p.sourceUrl!.isNotEmpty)
                ListTile(
                  leading: const Icon(Icons.refresh),
                  title: const Text('Reload'),
                  onTap: () async {
                    Navigator.of(sheetContext).pop();
                    final ok = await controller.refreshPlaylist(p.id);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(ok
                              ? 'Playlist reloaded'
                              : (controller.state.error ?? 'Reload failed')),
                        ),
                      );
                    }
                  },
                ),
              ListTile(
                leading: const Icon(Icons.delete_outline, color: Colors.redAccent),
                title: const Text('Delete',
                    style: TextStyle(color: Colors.redAccent)),
                onTap: () async {
                  Navigator.of(sheetContext).pop();
                  final confirm = await showDialog<bool>(
                    context: context,
                    useRootNavigator: true,
                    builder: (ctx) => AlertDialog(
                      backgroundColor: kBackgroundCard,
                      title: const Text('Delete playlist?'),
                      content: Text('Remove "${p.name}"?'),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(ctx).pop(false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                              backgroundColor: Colors.red),
                          onPressed: () => Navigator.of(ctx).pop(true),
                          child: const Text('Delete'),
                        ),
                      ],
                    ),
                  );
                  if (confirm == true) {
                    await controller.deletePlaylist(p.id);
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editPlaylistDialog(
      BuildContext context, IptvController controller, M3uPlaylist p) async {
    final name = TextEditingController(text: p.name);
    final url = TextEditingController(text: p.sourceUrl ?? '');
    final save = await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: kBackgroundCard,
        title: const Text('Edit playlist'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            TextField(
              controller: url,
              decoration: InputDecoration(
                labelText: 'Playlist URL',
                hintText: p.sourceUrl == null ? 'Pasted (read-only)' : null,
              ),
              enabled: p.sourceUrl != null,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (save == true) {
      final ok = await controller.editPlaylist(
        id: p.id,
        name: name.text,
        newUrl: url.text.trim().isEmpty ? null : url.text.trim(),
      );
      if (context.mounted && !ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(controller.state.error ?? 'Edit failed')),
        );
      }
    }
  }

  Future<void> _addPlaylist(
      BuildContext context, IptvController controller) async {
    final name = TextEditingController();
    final url = TextEditingController();
    final add = await showDialog<bool>(
      context: context,
      useRootNavigator: true,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: kBackgroundCard,
        title: const Text('Add playlist'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Name')),
            TextField(
                controller: url,
                decoration:
                    const InputDecoration(labelText: 'Playlist URL')),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    if (add == true) {
      await controller.addPlaylistFromUrl(name.text, url.text.trim());
    }
  }
}