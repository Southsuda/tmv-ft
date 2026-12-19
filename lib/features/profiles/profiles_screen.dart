/// Profiles — Netflix-shaped picker.
///
/// The top half is a rotating Top-10 still: each title zooms 1.0 → 1.2 across
/// the five seconds it is on screen, then the next one takes over and the zoom
/// starts again. Its logo sits over the artwork, with one caption line beneath.
/// Below that: "Choose Your Profile" and a three-column grid. An account holds
/// at most [kMaxProfiles] (6) profiles, so the Add tile disappears once full.
///
/// `gate` turns this into the launch screen: no back button, and picking a
/// profile goes straight to Home.
library;

import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/config.dart';
import '../../core/providers.dart';
import '../../core/settings_service.dart';
import '../../data/db/app_db.dart';
import '../../data/models/tmdb_models.dart';
import '../../data/sync/sync_payloads.dart';
import '../../shared/widgets.dart';
import 'tv_profiles_screen.dart';

/// Netflix allows six profiles per account; so do we.
const int kMaxProfiles = 6;

class ProfilesScreen extends ConsumerStatefulWidget {
  const ProfilesScreen({super.key, this.gate = false});

  /// When true this is the launch gate: no back button, and picking a profile
  /// goes straight to Home. An empty list (a local account that never made a
  /// profile) falls through to Home instead of blocking the app.
  final bool gate;

  @override
  ConsumerState<ProfilesScreen> createState() => _ProfilesScreenState();
}

class _ProfilesScreenState extends ConsumerState<ProfilesScreen>
    with SingleTickerProviderStateMixin {
  bool _editing = false;

  /// Grace period for the cloud pull to deliver profiles on a cold start.
  Timer? _grace;
  bool _graceDone = false;
  bool _redirected = false;

  /// One 5 s cycle per slide: the still zooms 1.0 → 1.2 across the same time it
  /// is on screen, then the next Top-10 title takes over.
  late final AnimationController _hero =
      AnimationController(vsync: this, duration: const Duration(seconds: 5));
  late final Animation<double> _zoom = Tween<double>(begin: 1.0, end: 1.2)
      .animate(CurvedAnimation(parent: _hero, curve: Curves.linear));
  int _heroIndex = 0;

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
    _hero.addStatusListener((status) {
      if (status != AnimationStatus.completed) return;
      setState(() => _heroIndex++);
      _hero.forward(from: 0);
    });
    _hero.forward();
  }

  @override
  void dispose() {
    _grace?.cancel();
    _hero.dispose();
    super.dispose();
  }

  Future<void> _select(Profile p) async {
    await ref.read(settingsServiceProvider).setCurrentProfileId(p.id);
    ref.read(profileIdProvider.notifier).set(p.id);
    if (!mounted) return;
    if (widget.gate) {
      context.go('/home');
    } else {
      Navigator.of(context).maybePop();
    }
  }

  Future<void> _delete(Profile p, String ownerId) async {
    await ref.read(movieRepoProvider).deleteProfile(p.id, ownerId);
    if (!mounted) return;
    // Deleting the active profile leaves the app pointing at a missing row.
    if (ref.read(profileIdProvider) == p.id) {
      final remaining =
          ref.read(profilesProvider).value?.where((x) => x.id != p.id);
      final next = (remaining == null || remaining.isEmpty)
          ? 'default'
          : remaining.first.id;
      await ref.read(settingsServiceProvider).setCurrentProfileId(next);
      ref.read(profileIdProvider.notifier).set(next);
    }
  }

  Future<void> _confirmDelete(Profile p, String ownerId) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: kBackgroundCard,
        title: Text('Delete "${p.name}"?'),
        content: const Text('Its watchlist and progress stay in the cloud.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) await _delete(p, ownerId);
  }

  Future<void> _showCreateSheet(String ownerId) async {
    if ((ref.read(profilesProvider).value?.length ?? 0) >= kMaxProfiles) {
      _toast('Profile limit reached — an account holds $kMaxProfiles.');
      return;
    }
    final name = TextEditingController();
    var color = kWebProfileColors['color-1']!;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: kBackgroundCard,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(kRadiusSheet)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          Future<void> create() async {
            final n = name.text.trim();
            if (n.isEmpty) return;
            final current = ref.read(profilesProvider).value?.length ?? 0;
            if (current >= kMaxProfiles) {
              _toast(
                  'Profile limit reached — an account holds $kMaxProfiles.');
              return;
            }
            // Timestamp id, same shape the Kotlin sync invents for bootstrap.
            final id = DateTime.now().microsecondsSinceEpoch.toString();
            await ref.read(movieRepoProvider).addProfile(
                  id: id,
                  ownerId: ownerId,
                  name: n,
                  avatarColor: color,
                );
            await ref.read(settingsServiceProvider).setCurrentProfileId(id);
            ref.read(profileIdProvider.notifier).set(id);
            if (sheetContext.mounted) Navigator.pop(sheetContext);
          }

          return Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 18,
              bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 20,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Add a profile',
                    style: TextStyle(
                        fontFamily: 'SFProDisplay',
                        fontSize: 20,
                        fontWeight: FontWeight.w700)),
                const SizedBox(height: 14),
                TextField(
                  controller: name,
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                  style: const TextStyle(color: kTextMain),
                  decoration: InputDecoration(
                    hintText: 'Name',
                    hintStyle: const TextStyle(color: kTextVeryMuted),
                    filled: true,
                    fillColor: kBackgroundDark,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(4),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    for (final entry in kWebProfileColors.entries)
                      Padding(
                        padding: const EdgeInsets.only(right: 12),
                        child: GestureDetector(
                          onTap: () =>
                              setSheetState(() => color = entry.value),
                          child: Container(
                            width: 34,
                            height: 34,
                            decoration: BoxDecoration(
                              color: Color(entry.value),
                              borderRadius: BorderRadius.circular(4),
                              border: Border.all(
                                color: color == entry.value
                                    ? Colors.white
                                    : Colors.transparent,
                                width: 2,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                SizedBox(
                  width: double.infinity,
                  height: 46,
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: Colors.black,
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(4)),
                    ),
                    onPressed: create,
                    child: const Text('Continue',
                        style: TextStyle(fontWeight: FontWeight.w700)),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        backgroundColor: kBackgroundCard,
        behavior: SnackBarBehavior.floating,
      ));
  }

  @override
  Widget build(BuildContext context) {
    // TV gets its own surface; the phone screen below is untouched.
    if (ref.watch(isTvProvider)) return TvProfilesScreen(gate: widget.gate);

    final profiles = ref.watch(profilesProvider);
    final current = ref.watch(profileIdProvider);
    final ownerId = ref.watch(ownerIdProvider);
    final auth = ref.watch(authStateProvider).value;
    final signedIn = auth?.canSync ?? false;
    final downloads = ref.watch(downloadsProvider).value ?? const [];
    final completedDownloads = downloads
        .where((d) =>
            d.isCompleted &&
            d.localFilePath != null &&
            File(d.localFilePath!).existsSync())
        .toList();

    if (widget.gate) {
      final list = profiles.value;
      // No profiles and nothing to wait for: fall through to Home. A signed-in
      // account gets the grace window because the cloud pull populates the
      // list a moment after launch.
      if (list != null && list.isEmpty && (_graceDone || !signedIn)) {
        if (!_redirected) {
          if (completedDownloads.isEmpty) {
            _redirected = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) context.go('/home');
            });
          }
        }
      }
    }

    final list = profiles.value ?? const <Profile>[];
    final heroItems =
        ref.watch(homeContentProvider).value?.trending ?? const <TmdbItem>[];
    final heroHeight = (MediaQuery.of(context).size.height * 0.34)
        .clamp(200.0, 380.0)
        .toDouble();

    return Scaffold(
      backgroundColor: kBackgroundDark,
      body: SafeArea(
        top: false,
        child: Stack(
          children: [
            ListView(
              padding: const EdgeInsets.only(bottom: 40),
              children: [
                _Hero(
                  items: heroItems,
                  index: _heroIndex,
                  zoom: _zoom,
                  height: heroHeight,
                ),
                const SizedBox(height: 16),
                const Center(
                  child: Text(
                    'Choose Your Profile',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFBFBFBF),
                      letterSpacing: 0.1,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                if (profiles.isLoading && list.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 32,
                          height: 32,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                        const SizedBox(height: 18),
                        const Text(
                          'Fetching profiles…',
                          style: TextStyle(color: Colors.white70, fontSize: 13),
                        ),
                        const SizedBox(height: 14),
                        OutlinedButton.icon(
                          icon: const Icon(Icons.download_for_offline_rounded, size: 18),
                          label: Text(completedDownloads.isNotEmpty
                              ? 'Watch Downloads (${completedDownloads.length})'
                              : 'Go to Downloads'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            side: const BorderSide(color: Colors.white30),
                          ),
                          onPressed: () => context.push('/downloads'),
                        ),
                      ],
                    ),
                  )
                else if (list.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
                    child: Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: const Color(0xFF1F1F23),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            signedIn
                                ? Icons.person_add_alt_1_rounded
                                : Icons.cloud_off_rounded,
                            size: 40,
                            color: Colors.white60,
                          ),
                          const SizedBox(height: 10),
                          Text(
                            // An empty list is not the same thing as being
                            // offline: the profiles live in this device's
                            // database, so a guest install or a fresh account
                            // has none however good the connection is.
                            signedIn ? 'No profiles yet' : "You're not signed in",
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            signedIn
                                ? 'Create a profile to keep your watchlist and '
                                    'progress separate. Your downloads work '
                                    'either way.'
                                : 'Your profiles live in the cloud, so they '
                                    'need an account. Downloads still play '
                                    'without signing in.',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 16),
                          FilledButton.icon(
                            icon: const Icon(Icons.play_circle_fill, size: 20),
                            label: Text(completedDownloads.isNotEmpty
                                ? 'Watch Downloads (${completedDownloads.length})'
                                : 'Go to Downloads'),
                            style: FilledButton.styleFrom(
                              backgroundColor: kPrimaryAccent,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                            ),
                            onPressed: () => context.push('/downloads'),
                          ),
                          const SizedBox(height: 8),
                          if (!signedIn)
                            OutlinedButton.icon(
                              icon: const Icon(Icons.login_rounded, size: 18),
                              label: const Text('Sign in'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: const BorderSide(color: Colors.white30),
                              ),
                              onPressed: () => context.push('/auth'),
                            )
                          else
                            OutlinedButton.icon(
                              icon: const Icon(Icons.add_rounded, size: 18),
                              label: const Text('Create profile'),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: Colors.white,
                                side: const BorderSide(color: Colors.white30),
                              ),
                              onPressed: () => _showCreateSheet(ownerId),
                            ),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: () {
                              ref.read(profileIdProvider.notifier).set('guest');
                              context.go('/home');
                            },
                            child: const Text('Continue to App as Guest',
                                style: TextStyle(color: Colors.white60)),
                          ),
                        ],
                      ),
                    ),
                  )
                else ...[
                  _ProfileGrid(
                    profiles: list,
                    currentId: current,
                    editing: _editing,
                    onTap: (p) =>
                        _editing ? _confirmDelete(p, ownerId) : _select(p),
                    onLongPress: () => setState(() => _editing = true),
                    onAdd: list.length < kMaxProfiles
                        ? () => _showCreateSheet(ownerId)
                        : null,
                  ),
                  const SizedBox(height: 22),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 22),
                    child: SizedBox(
                      height: 44,
                      child: OutlinedButton(
                        onPressed: () =>
                            setState(() => _editing = !_editing),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.35)),
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(4)),
                          textStyle: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.4),
                        ),
                        child: Text(_editing ? 'Done' : 'Manage Profiles'),
                      ),
                    ),
                  ),
                ],
                if (list.length >= kMaxProfiles)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(24, 16, 24, 0),
                    child: Text(
                      '$kMaxProfiles of $kMaxProfiles profiles used — delete one '
                      'to make room.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 11.5, color: kTextVeryMuted),
                    ),
                  ),
              ],
            ),
            if (!widget.gate && !_editing)
              Positioned(
                left: 6,
                top: MediaQuery.of(context).padding.top + 4,
                child: _GlassIconButton(
                  icon: Icons.arrow_back,
                  onTap: () => Navigator.of(context).maybePop(),
                ),
              ),
            if (!_editing)
              Positioned(
                right: 16,
                top: MediaQuery.of(context).padding.top + 4,
                child: GestureDetector(
                  onTap: () => context.push('/downloads'),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.download_done_rounded,
                            color: Colors.white, size: 18),
                        const SizedBox(width: 6),
                        Text(
                          completedDownloads.isNotEmpty
                              ? 'Downloads (${completedDownloads.length})'
                              : 'Downloads',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Rotating Top-10 still: a slow zoom across the five seconds each title shows,
/// its logo over the artwork, and one caption line underneath.
class _Hero extends StatelessWidget {
  const _Hero({
    required this.items,
    required this.index,
    required this.zoom,
    required this.height,
  });

  final List<TmdbItem> items;
  final int index;
  final Animation<double> zoom;
  final double height;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return SizedBox(
        height: height,
        child: const Center(
          child: Text('TMovies',
              style: TextStyle(
                  fontFamily: 'SFProDisplay',
                  fontSize: 30,
                  fontWeight: FontWeight.w800)),
        ),
      );
    }
    final item = items[index % items.length];
    final caption = _caption(item);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: height,
          child: Stack(
            fit: StackFit.expand,
            children: [
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 450),
                child: ScaleTransition(
                  key: ValueKey('${item.id}-$index'),
                  scale: zoom,
                  child: item.backdropPath == null
                      ? Container(color: kBackgroundCard)
                      : CachedNetworkImage(
                          imageUrl: AppConfig.backdrop(item.backdropPath),
                          fit: BoxFit.cover,
                          placeholder: (_, _) =>
                              Container(color: kBackgroundCard),
                          errorWidget: (_, _, _) =>
                              Container(color: kBackgroundCard),
                        ),
                ),
              ),
              const Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: [0.45, 1.0],
                      colors: [Colors.transparent, kBackgroundDark],
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 24,
                right: 24,
                bottom: 18,
                child: Center(
                  child: TitleLogo(
                    type: item.resolvedMediaType,
                    id: item.id,
                    height: 46,
                    maxWidth: 240,
                    fallback: Text(
                      item.displayTitle.toUpperCase(),
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'SFProDisplay',
                        fontSize: 26,
                        height: 1.05,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.0,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (caption.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
            child: Text(
              caption,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13.5,
                height: 1.35,
                color: Color(0xFFD8D8D8),
              ),
            ),
          ),
      ],
    );
  }

  /// Netflix puts a news line here; we have no newsroom, so the title's own
  /// blurb is the closest honest equivalent.
  String _caption(TmdbItem item) {
    final overview = item.overview?.trim() ?? '';
    if (overview.isEmpty) return '';
    final stop = overview.indexOf('. ');
    return stop > 0 ? overview.substring(0, stop + 1) : overview;
  }
}

class _ProfileGrid extends StatelessWidget {
  const _ProfileGrid({
    required this.profiles,
    required this.currentId,
    required this.editing,
    required this.onTap,
    required this.onLongPress,
    required this.onAdd,
  });

  final List<Profile> profiles;
  final String currentId;
  final bool editing;
  final void Function(Profile) onTap;
  final VoidCallback onLongPress;
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22),
      child: GridView.count(
        crossAxisCount: 3,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 20,
        crossAxisSpacing: 16,
        // Cell = square tile + 9 dp gap + the name line. At 3 columns a fixed
        // 0.80 left the label 4 px outside the cell.
        childAspectRatio: 0.74,
        children: [
          for (final p in profiles)
            _ProfileTile(
              profile: p,
              active: p.id == currentId,
              editing: editing,
              onTap: () => onTap(p),
              onLongPress: onLongPress,
            ),
          if (!editing && onAdd != null)
            _ActionTile(icon: Icons.add, label: 'Add', onTap: onAdd!),
        ],
      ),
    );
  }
}

class _ProfileTile extends StatelessWidget {
  const _ProfileTile({
    required this.profile,
    required this.active,
    required this.editing,
    required this.onTap,
    required this.onLongPress,
  });

  final Profile profile;
  final bool active;
  final bool editing;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final initial =
        profile.name.isEmpty ? '?' : profile.name[0].toUpperCase();
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Container(
                  decoration: BoxDecoration(
                    color: Color(profile.avatarColor),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: active && !editing
                          ? Colors.white
                          : Colors.transparent,
                      width: 2,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        initial,
                        style: const TextStyle(
                          fontFamily: 'SFProDisplay',
                          fontSize: 44,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
                if (editing)
                  Positioned.fill(
                    child: Container(
                      decoration: BoxDecoration(
                        color: Colors.black45,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      alignment: Alignment.center,
                      child: Container(
                        width: 30,
                        height: 30,
                        decoration: const BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.close,
                            size: 18, color: Colors.white),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 9),
          Text(
            profile.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              color: active ? Colors.white : const Color(0xFFBFBFBF),
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AspectRatio(
            aspectRatio: 1,
            child: Container(
              decoration: BoxDecoration(
                color: const Color(0xFF3A3A3A),
                borderRadius: BorderRadius.circular(10),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 30, color: const Color(0xFFCFCFCF)),
            ),
          ),
          const SizedBox(height: 9),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, color: Color(0xFFBFBFBF)),
          ),
        ],
      ),
    );
  }
}

class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black38,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(icon, color: Colors.white, size: 22),
        ),
      ),
    );
  }
}
