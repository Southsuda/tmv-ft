/// Profiles, at 10 feet — redesigned to match the Netflix TV vertical
/// profile selector with a slowly panning Top-10 backdrop (`homeContentProvider`).
///
/// Preserves the cold-start `gate` contract: 4 s cloud grace window,
/// automatic `/home` fallthrough when empty, and autofocus on the active profile.
library;

import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/config.dart';
import '../../core/providers.dart';
import '../../core/settings_service.dart';
import '../../data/db/app_db.dart';
import '../../data/models/tmdb_models.dart';
import '../../data/sync/sync_payloads.dart';
import '../../shared/logger.dart';
import '../../shared/motion.dart';
import '../../shared/tv_widgets.dart';
import 'profiles_screen.dart' show kMaxProfiles;

const Map<int, String> _kGenreNames = {
  28: 'Action',
  12: 'Adventure',
  16: 'Animation',
  35: 'Comedy',
  80: 'Crime',
  99: 'Documentary',
  18: 'Drama',
  10751: 'Family',
  14: 'Fantasy',
  36: 'History',
  27: 'Horror',
  10402: 'Music',
  9648: 'Mystery',
  10749: 'Romance',
  878: 'Sci-Fi',
  53: 'Thriller',
  10752: 'War',
  37: 'Western',
  10759: 'Action & Adventure',
  10762: 'Kids',
  10763: 'News',
  10764: 'Reality',
  10765: 'Sci-Fi & Fantasy',
  10766: 'Soap',
  10767: 'Talk',
  10768: 'War & Politics',
};

class TvProfilesScreen extends ConsumerStatefulWidget {
  const TvProfilesScreen({super.key, this.gate = false});

  final bool gate;

  @override
  ConsumerState<TvProfilesScreen> createState() => _TvProfilesScreenState();
}

class _TvProfilesScreenState extends ConsumerState<TvProfilesScreen>
    with SingleTickerProviderStateMixin {
  bool _graceDone = false;
  Timer? _grace;
  bool _redirected = false;

  late final AnimationController _panCtrl = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 6),
  );
  late final Animation<Offset> _pan = Tween<Offset>(
    begin: const Offset(-0.045, 0),
    end: const Offset(0.045, 0),
  ).animate(CurvedAnimation(parent: _panCtrl, curve: Curves.linear));

  int _heroIndex = 0;
  String? _activeRowId;

  final Map<String, FocusNode> _tileNodes = {};
  final Map<String, FocusNode> _editNodes = {};

  FocusNode _tileNode(String id) =>
      _tileNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'profile:$id'));

  FocusNode _editNode(String id) => _editNodes.putIfAbsent(
        id,
        () => FocusNode(debugLabel: 'profile-edit:$id'),
      );

  @override
  void initState() {
    super.initState();
    if (widget.gate) {
      _grace = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _graceDone = true);
      });
    } else {
      _graceDone = true;
    }
    _panCtrl.addStatusListener((status) {
      if (status != AnimationStatus.completed || !mounted) return;
      setState(() => _heroIndex++);
      _panCtrl.forward(from: 0);
    });
    _panCtrl.forward();
  }

  @override
  void dispose() {
    _grace?.cancel();
    _panCtrl.dispose();
    for (final n in _tileNodes.values) {
      n.dispose();
    }
    for (final n in _editNodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  Future<void> _select(Profile p) async {
    await ref.read(settingsServiceProvider).setCurrentProfileId(p.id);
    ref.read(profileIdProvider.notifier).set(p.id);
    if (!mounted) return;
    log('tv profile: selected ${p.name}');
    if (widget.gate) {
      context.go('/home');
    } else {
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _delete(Profile p, String ownerId) async {
    final ok = await showTvDialog<bool>(
      context,
      title: 'Delete "${p.name}"?',
      message: 'Its watchlist and progress stay in the cloud.',
      actions: const [
        TvDialogAction(label: 'Keep', value: false, autofocus: true),
        TvDialogAction(label: 'Delete', value: true, primary: true),
      ],
    );
    if (ok != true) return;
    await ref.read(movieRepoProvider).deleteProfile(p.id, ownerId);
    if (!mounted) return;
    if (ref.read(profileIdProvider) == p.id) {
      final remaining = ref
          .read(profilesProvider)
          .value
          ?.where((x) => x.id != p.id)
          .toList();
      final next = (remaining == null || remaining.isEmpty)
          ? 'default'
          : remaining.first.id;
      await ref.read(settingsServiceProvider).setCurrentProfileId(next);
      ref.read(profileIdProvider.notifier).set(next);
    }
    log('tv profile: deleted ${p.name}');
  }

  Future<void> _add(String ownerId) async {
    if ((ref.read(profilesProvider).value?.length ?? 0) >= kMaxProfiles) {
      await showTvDialog<void>(
        context,
        title: 'Profile limit reached',
        message: 'An account holds $kMaxProfiles profiles.',
        actions: const [
          TvDialogAction(
              label: 'OK', value: null, autofocus: true, primary: true),
        ],
      );
      return;
    }
    await _showProfileEditorDialog(ownerId: ownerId);
  }

  Future<void> _editProfileDialog(Profile profile, String ownerId) async {
    await _showProfileEditorDialog(ownerId: ownerId, existing: profile);
  }

  Future<void> _showProfileEditorDialog({
    required String ownerId,
    Profile? existing,
  }) async {
    final isEdit = existing != null;
    final nameCtrl = TextEditingController(text: existing?.name ?? '');
    var color = existing?.avatarColor ?? kWebProfileColors['color-1']!;

    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Dialog(
          backgroundColor: kBackgroundCard,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(kRadiusSheet),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: FocusTraversalGroup(
                policy: ReadingOrderTraversalPolicy(),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isEdit ? 'Edit profile' : 'Add a profile',
                      style: TvText.section,
                    ),
                    const SizedBox(height: 16),
                    Container(
                      height: 56,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: kBackgroundDark,
                        borderRadius: BorderRadius.circular(kRadiusCard),
                      ),
                      child: TextField(
                        controller: nameCtrl,
                        autofocus: true,
                        textCapitalization: TextCapitalization.words,
                        style: const TextStyle(
                            fontSize: TvDims.body, color: kTextMain),
                        decoration: const InputDecoration(
                          border: InputBorder.none,
                          hintText: 'Name',
                          hintStyle: TextStyle(color: kTextVeryMuted),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        for (final entry in kWebProfileColors.entries)
                          TvFocusable(
                            focusId: 'avatar:${entry.key}',
                            scale: 1.0,
                            onSelect: () => setLocal(() => color = entry.value),
                            borderRadius:
                                BorderRadius.circular(TvDims.minTarget),
                            child: Container(
                              width: TvDims.minTarget,
                              height: TvDims.minTarget,
                              decoration: BoxDecoration(
                                color: Color(entry.value),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: color == entry.value
                                      ? Colors.white
                                      : Colors.transparent,
                                  width: 3,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        if (isEdit)
                          TvButton(
                            label: 'Delete',
                            focusId: 'edit:delete',
                            onSelect: () => Navigator.of(ctx).pop('delete'),
                          ),
                        const Spacer(),
                        TvButton(
                          label: 'Cancel',
                          focusId: 'add:cancel',
                          onSelect: () => Navigator.of(ctx).pop('cancel'),
                        ),
                        const SizedBox(width: 12),
                        TvButton(
                          label: isEdit ? 'Save' : 'Create',
                          primary: true,
                          focusId: 'add:create',
                          onSelect: () async {
                            final n = nameCtrl.text.trim();
                            if (n.isEmpty) return;
                            if (!isEdit) {
                              final current =
                                  ref.read(profilesProvider).value?.length ?? 0;
                              if (current >= kMaxProfiles) return;
                            }
                            final id = existing?.id ??
                                DateTime.now()
                                    .microsecondsSinceEpoch
                                    .toString();
                            await ref.read(movieRepoProvider).addProfile(
                                  id: id,
                                  ownerId: ownerId,
                                  name: n,
                                  avatarColor: color,
                                );
                            if (!isEdit) {
                              await ref
                                  .read(settingsServiceProvider)
                                  .setCurrentProfileId(id);
                              ref.read(profileIdProvider.notifier).set(id);
                            }
                            if (ctx.mounted) Navigator.of(ctx).pop('saved');
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    nameCtrl.dispose();
    if (!mounted) return;
    if (result == 'delete' && existing != null) {
      await _delete(existing, ownerId);
    } else if (result == 'saved') {
      log(isEdit ? 'tv profile: updated' : 'tv profile: created');
      if (existing != null) {
        _tileNode(existing.id).requestFocus();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final profilesAsync = ref.watch(profilesProvider);
    final profiles = profilesAsync.value ?? const <Profile>[];
    final currentId = ref.watch(profileIdProvider);
    final ownerId = ref.read(ownerIdProvider);
    final downloads = ref.watch(downloadsProvider).value ?? const [];
    final completedDownloads = downloads
        .where((d) =>
            d.isCompleted &&
            d.localFilePath != null &&
            File(d.localFilePath!).existsSync())
        .toList();

    final trending =
        ref.watch(homeContentProvider).value?.trending ?? const <TmdbItem>[];
    final heroItems = trending.take(10).toList();
    final activeHero = heroItems.isEmpty
        ? null
        : heroItems[_heroIndex % heroItems.length];
    final activeHeroRank =
        heroItems.isEmpty ? 0 : (_heroIndex % heroItems.length) + 1;

    if (widget.gate && profiles.isEmpty && _graceDone && !_redirected) {
      if (completedDownloads.isEmpty) {
        _redirected = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            log('tv gate: no profiles — going Home');
            context.go('/home');
          }
        });
      }
    }

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // ── Full-Bleed Panning Top-10 Backdrop ───────────────────────────
          _PanningTopTenHero(
            item: activeHero,
            slideKey: '${activeHero?.id ?? 0}-$_heroIndex',
            pan: _pan,
          ),

          // ── Left Brand + Vertical Profile Column ─────────────────────────
          Positioned(
            left: 48,
            top: 24,
            bottom: 24,
            width: 360,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(left: 40),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'TMOVIES',
                        style: TextStyle(
                          fontFamily: 'SFProDisplay',
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.4,
                          color: kPrimaryAccent,
                          height: 1.0,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        'Choose a Profile',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFFD8D8D8),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Expanded(
                  child: _buildLeftBody(
                    profilesAsync: profilesAsync,
                    profiles: profiles,
                    currentId: currentId,
                    ownerId: ownerId,
                    completedDownloads: completedDownloads,
                  ),
                ),
              ],
            ),
          ),

          // ── Bottom-Right Top-10 Title Showcase ───────────────────────────
          if (activeHero != null)
            Positioned(
              right: 36,
              bottom: 24,
              child: CrossSlideSwitcher(
                duration: const Duration(milliseconds: 300),
                slideOffset: const Offset(0, 0.04),
                child: KeyedSubtree(
                  key: ValueKey('${activeHero.id}-$_heroIndex'),
                  child: _TopTenOverlay(
                    item: activeHero,
                    rank: activeHeroRank,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLeftBody({
    required AsyncValue<List<Profile>> profilesAsync,
    required List<Profile> profiles,
    required String currentId,
    required String ownerId,
    required List<dynamic> completedDownloads,
  }) {
    if (profilesAsync.isLoading && profiles.isEmpty) {
      return const Padding(
        padding: EdgeInsets.only(left: 48, top: 40),
        child: CircularProgressIndicator(),
      );
    }

    if (profiles.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(left: 40, top: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'No profiles on this device yet',
              style: TvText.section.copyWith(fontSize: 20),
            ),
            const SizedBox(height: 8),
            Text(
              'Create a profile or continue to your downloads.',
              style: TvText.caption,
            ),
            const SizedBox(height: 18),
            Row(
              children: [
                TvButton(
                  label: 'Create Profile',
                  icon: Icons.add_rounded,
                  primary: true,
                  autofocus: true,
                  focusId: 'profile:create-empty',
                  onSelect: () => _add(ownerId),
                ),
                const SizedBox(width: 12),
                TvButton(
                  label: completedDownloads.isNotEmpty
                      ? 'Downloads (${completedDownloads.length})'
                      : 'Downloads',
                  focusId: 'offline:downloads',
                  onSelect: () => context.go('/downloads'),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final hasCurrent = profiles.any((p) => p.id == currentId);
    final showAddTile = profiles.length < kMaxProfiles;

    return FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          for (var i = 0; i < profiles.length; i++) ...[
            _VerticalProfileRow(
              profile: profiles[i],
              tileNode: _tileNode(profiles[i].id),
              editNode: _editNode(profiles[i].id),
              autofocus: profiles[i].id == currentId || (i == 0 && !hasCurrent),
              isRowActive: _activeRowId == profiles[i].id,
              onRowActive: (active) {
                if (active && _activeRowId != profiles[i].id) {
                  setState(() => _activeRowId = profiles[i].id);
                }
              },
              onSelect: () => _select(profiles[i]),
              onEdit: () => _editProfileDialog(profiles[i], ownerId),
            ),
            const SizedBox(height: 12),
          ],
          if (showAddTile)
            _AddProfileRow(
              tileNode: _tileNode('__add__'),
              isRowActive: _activeRowId == '__add__',
              onRowActive: (active) {
                if (active && _activeRowId != '__add__') {
                  setState(() => _activeRowId = '__add__');
                }
              },
              onSelect: () => _add(ownerId),
            ),
        ],
      ),
    );
  }
}

class _PanningTopTenHero extends StatelessWidget {
  const _PanningTopTenHero({
    required this.item,
    required this.slideKey,
    required this.pan,
  });

  final TmdbItem? item;
  final String slideKey;
  final Animation<Offset> pan;

  @override
  Widget build(BuildContext context) {
    final backdrop = item?.backdropPath;
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 550),
            child: (backdrop == null || backdrop.isEmpty)
                ? Container(
                    key: ValueKey('empty-$slideKey'),
                    color: kBackgroundDark,
                  )
                : AnimatedBuilder(
                    key: ValueKey(slideKey),
                    animation: pan,
                    builder: (context, child) => Transform.scale(
                      scale: 1.14,
                      child: FractionalTranslation(
                        translation: pan.value,
                        child: child,
                      ),
                    ),
                    child: CachedNetworkImage(
                      imageUrl: AppConfig.backdrop(backdrop),
                      memCacheWidth: tvImagePx(context, 960),
                      fit: BoxFit.cover,
                      alignment: Alignment.center,
                      placeholder: (_, __) => Container(color: kBackgroundDark),
                      errorWidget: (_, __, ___) =>
                          Container(color: kBackgroundDark),
                    ),
                  ),
          ),
          // Left-to-right dark fade behind vertical profile stack.
          const Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.centerLeft,
                    end: Alignment.centerRight,
                    colors: [
                      Color(0xFF000000),
                      Color(0xD8000000),
                      Color(0x00000000),
                    ],
                    stops: [0.0, 0.34, 0.62],
                  ),
                ),
              ),
            ),
          ),
          // Bottom-to-top vignette behind bottom-right Top-10 info.
          const Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Color(0xE6000000),
                      Color(0x66000000),
                      Color(0x00000000),
                    ],
                    stops: [0.0, 0.26, 0.52],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _VerticalProfileRow extends StatelessWidget {
  const _VerticalProfileRow({
    required this.profile,
    required this.tileNode,
    required this.editNode,
    required this.autofocus,
    required this.isRowActive,
    required this.onRowActive,
    required this.onSelect,
    required this.onEdit,
  });

  final Profile profile;
  final FocusNode tileNode;
  final FocusNode editNode;
  final bool autofocus;
  final bool isRowActive;
  final ValueChanged<bool> onRowActive;
  final VoidCallback onSelect;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final initial = profile.name.trim().isEmpty
        ? '?'
        : profile.name.trim()[0].toUpperCase();
    final size = isRowActive ? 86.0 : 54.0;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        SizedBox(
          width: 40,
          child: isRowActive
              ? CallbackShortcuts(
                  bindings: {
                    const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                        tileNode.requestFocus(),
                  },
                  child: Center(
                    child: TvFocusable(
                      focusNode: editNode,
                      focusId: 'profile-edit:${profile.id}',
                      allowFocus: isRowActive,
                      focusColor: TvDims.focusBorderColor,
                      scale: 1.0,
                      borderRadius: BorderRadius.circular(20),
                      onFocusChange: (f) {
                        if (f) onRowActive(true);
                      },
                      onSelect: onEdit,
                      child: const SizedBox(
                        width: 34,
                        height: 34,
                        child: Icon(
                          Icons.edit_outlined,
                          size: 19,
                          color: Colors.white70,
                        ),
                      ),
                    ),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
              if (isRowActive) editNode.requestFocus();
            },
          },
          child: TvFocusable(
            focusNode: tileNode,
            focusId: 'profile:${profile.id}',
            autofocus: autofocus,
            focusColor: TvDims.focusBorderColor,
            scale: 1.0,
            borderRadius: BorderRadius.circular(5),
            onFocusChange: (f) {
              if (f) onRowActive(true);
            },
            onSelect: onSelect,
            child: AnimatedContainer(
              duration: TvDims.revealAnim,
              curve: Curves.easeOut,
              width: size,
              height: size,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: Color(profile.avatarColor),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Text(
                initial,
                style: TextStyle(
                  fontFamily: 'SFProDisplay',
                  fontSize: isRowActive ? 34 : 22,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
        if (isRowActive) ...[
          const SizedBox(width: 18),
          Expanded(
            child: Text(
              profile.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: 'SFProDisplay',
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                shadows: [
                  Shadow(color: Colors.black87, blurRadius: 8),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _AddProfileRow extends StatelessWidget {
  const _AddProfileRow({
    required this.tileNode,
    required this.isRowActive,
    required this.onRowActive,
    required this.onSelect,
  });

  final FocusNode tileNode;
  final bool isRowActive;
  final ValueChanged<bool> onRowActive;
  final VoidCallback onSelect;

  @override
  Widget build(BuildContext context) {
    final size = isRowActive ? 72.0 : 54.0;
    return Row(
      children: [
        const SizedBox(width: 40),
        TvFocusable(
          focusNode: tileNode,
          focusId: 'profile:add',
          focusColor: TvDims.focusBorderColor,
          scale: 1.0,
          borderRadius: BorderRadius.circular(5),
          onFocusChange: (f) {
            if (f) onRowActive(true);
          },
          onSelect: onSelect,
          child: AnimatedContainer(
            duration: TvDims.revealAnim,
            curve: Curves.easeOut,
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: const Color(0xFF242424),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Icon(
              Icons.add_rounded,
              size: isRowActive ? 34 : 26,
              color: Colors.white,
            ),
          ),
        ),
        if (isRowActive) ...[
          const SizedBox(width: 18),
          const Text(
            'Add Profile',
            style: TextStyle(
              fontFamily: 'SFProDisplay',
              fontSize: 17,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ],
      ],
    );
  }
}

class _TopTenOverlay extends StatelessWidget {
  const _TopTenOverlay({
    required this.item,
    required this.rank,
  });

  final TmdbItem item;
  final int rank;

  @override
  Widget build(BuildContext context) {
    final genres = item.genreIds
        .map((id) => _kGenreNames[id])
        .whereType<String>()
        .take(3)
        .toList();
    final rankScope =
        item.resolvedMediaType == 'tv' ? 'TV Shows Today' : 'Movies Today';

    return IgnorePointer(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          mainAxisSize: MainAxisSize.min,
          children: [
            TvTitleLogo(
              itemId: item.id,
              mediaType: item.resolvedMediaType,
              fallbackTitle: item.displayTitle,
              height: 48,
              maxWidth: 260,
              alignment: Alignment.bottomRight,
              fallbackStyle: const TextStyle(
                fontFamily: 'SFProDisplay',
                fontSize: 24,
                fontWeight: FontWeight.w900,
                color: Colors.white,
                height: 1.05,
                shadows: [
                  Shadow(color: Colors.black87, blurRadius: 10),
                ],
              ),
            ),
            if (genres.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                genres.join('   ·   '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFFEAEAEA),
                  shadows: [
                    Shadow(color: Colors.black87, blurRadius: 6),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 8),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: kPrimaryAccent,
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: const Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        'TOP',
                        style: TextStyle(
                          fontSize: 6.5,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                          height: 0.9,
                        ),
                      ),
                      Text(
                        '10',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          color: Colors.white,
                          height: 0.95,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '#$rank in $rankScope',
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: Colors.white,
                    shadows: [
                      Shadow(color: Colors.black87, blurRadius: 8),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
