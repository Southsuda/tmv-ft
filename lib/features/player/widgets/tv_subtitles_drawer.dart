import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../app/theme.dart';
import '../../../services/subtitles/subtitle_service.dart';
import '../../../shared/motion.dart';
import '../../../shared/tv_widgets.dart';

/// A sleek right-side TV drawer for choosing Subtitles and Audio tracks,
/// modeled directly on the Netflix TV reference design.
///
/// Subtitle rows mirror the embed panel: embedded tracks first (when the
/// stream carries its own), then every catalogue track grouped by language
/// (English first) with its release name and provider — alternatives are
/// never collapsed away. When the style callbacks are supplied, sync /
/// size / background controls appear at the top of the Subtitles section.
class TvSubtitlesDrawer extends StatefulWidget {
  const TvSubtitlesDrawer({
    super.key,
    required this.isOpen,
    required this.availableSubtitles,
    required this.selectedSubtitle,
    required this.onSelectSubtitle,
    required this.audioTracks,
    required this.selectedAudioTrackId,
    required this.onSelectAudioTrack,
    required this.onClose,
    this.subtitleDelayMs = 0,
    this.subtitleScale = 1,
    this.subtitleBg = true,
    this.onSubtitleDelayDelta,
    this.onCycleSubtitleSize,
    this.onToggleSubtitleBg,
  });

  final bool isOpen;
  final List<SubtitleItem> availableSubtitles;
  final SubtitleItem? selectedSubtitle;
  final ValueChanged<SubtitleItem?> onSelectSubtitle;
  final List<({String id, String label})> audioTracks;
  final String selectedAudioTrackId;
  final ValueChanged<String> onSelectAudioTrack;
  final VoidCallback onClose;

  /// Current subtitle style values for the control rows.
  final int subtitleDelayMs;
  final double subtitleScale;
  final bool subtitleBg;

  /// Style controls; shown only when at least one is supplied. They keep
  /// the drawer open (unlike a track pick, which closes it).
  final void Function(int deltaMs)? onSubtitleDelayDelta;
  final VoidCallback? onCycleSubtitleSize;
  final VoidCallback? onToggleSubtitleBg;

  @override
  State<TvSubtitlesDrawer> createState() => _TvSubtitlesDrawerState();
}

class _TvSubtitlesDrawerState extends State<TvSubtitlesDrawer> {
  final Map<String, FocusNode> _nodes = {};

  FocusNode _nodeFor(String key) =>
      _nodes.putIfAbsent(key, () => FocusNode(debugLabel: 'tv_drawer:$key'));

  @override
  void didUpdateWidget(TvSubtitlesDrawer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isOpen && widget.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final targetKey = widget.selectedSubtitle != null
            ? 'sub:${widget.selectedSubtitle!.id}'
            : 'sub:off';
        _nodeFor(targetKey).requestFocus();
      });
    }
  }

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isOpen) return const SizedBox.shrink();

    // Embedded tracks (demuxed from the stream) first, then the catalogue
    // grouped by language with every alternative kept.
    final embeddedSubs = [
      for (final s in widget.availableSubtitles)
        if (s.id.startsWith('embedded:')) s,
    ];
    final groups = groupSubtitlesForPicker(widget.availableSubtitles);
    final showControls =
        widget.onSubtitleDelayDelta != null ||
        widget.onCycleSubtitleSize != null ||
        widget.onToggleSubtitleBg != null;
    final delayLabel =
        'Delay ${widget.subtitleDelayMs >= 0 ? '+' : ''}'
        '${(widget.subtitleDelayMs / 1000).toStringAsFixed(2)}s';
    final sizeName = switch (widget.subtitleScale) {
      <= 0.8 => 'S',
      >= 1.25 => 'L',
      _ => 'M',
    };

    return Positioned(
      top: 0,
      bottom: 0,
      right: 0,
      width: 420,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0.0, end: 1.0),
        duration: AppMotion.of(context, const Duration(milliseconds: 190)),
        curve: AppMotion.enter,
        builder: (context, t, child) => Opacity(
          opacity: t,
          child: FractionalTranslation(
            translation: Offset(0.18 * (1.0 - t), 0),
            child: child,
          ),
        ),
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowLeft): widget.onClose,
            const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
          },
          child: Container(
            decoration: BoxDecoration(
              color: const Color(0xF2101014),
              border: const Border(
                left: BorderSide(color: Color(0x22FFFFFF), width: 1),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.8),
                  blurRadius: 32,
                  offset: const Offset(-8, 0),
                ),
              ],
            ),
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
            child: FocusTraversalGroup(
              policy: ReadingOrderTraversalPolicy(),
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Subtitles',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 16),
                    // "Off" option
                    _DrawerItem(
                      label: 'Off',
                      node: _nodeFor('sub:off'),
                      focusKey: 'sub:off',
                      isSelected: widget.selectedSubtitle == null,
                      onSelect: () => widget.onSelectSubtitle(null),
                    ),
                    // Style controls (embed parity): sync ±250 ms, size cycle,
                    // background toggle. These keep the drawer open.
                    if (showControls) ...[
                      if (widget.onSubtitleDelayDelta != null) ...[
                        const SizedBox(height: 4),
                        _DrawerItem(
                          label: 'Sync −0.25s',
                          node: _nodeFor('subctl:delay-'),
                          focusKey: 'subctl:delay-',
                          isSelected: false,
                          onSelect: () => widget.onSubtitleDelayDelta!(-250),
                        ),
                        const SizedBox(height: 4),
                        _DrawerItem(
                          label: delayLabel,
                          node: _nodeFor('subctl:delay-value'),
                          focusKey: 'subctl:delay-value',
                          isSelected: false,
                          onSelect: () {},
                        ),
                        const SizedBox(height: 4),
                        _DrawerItem(
                          label: 'Sync +0.25s',
                          node: _nodeFor('subctl:delay+'),
                          focusKey: 'subctl:delay+',
                          isSelected: false,
                          onSelect: () => widget.onSubtitleDelayDelta!(250),
                        ),
                      ],
                      if (widget.onCycleSubtitleSize != null) ...[
                        const SizedBox(height: 4),
                        _DrawerItem(
                          label: 'Size: $sizeName',
                          node: _nodeFor('subctl:size'),
                          focusKey: 'subctl:size',
                          isSelected: false,
                          onSelect: widget.onCycleSubtitleSize!,
                        ),
                      ],
                      if (widget.onToggleSubtitleBg != null) ...[
                        const SizedBox(height: 4),
                        _DrawerItem(
                          label:
                              'Background: ${widget.subtitleBg ? 'On' : 'Off'}',
                          node: _nodeFor('subctl:bg'),
                          focusKey: 'subctl:bg',
                          isSelected: false,
                          onSelect: widget.onToggleSubtitleBg!,
                        ),
                      ],
                    ],
                    // Embedded tracks carried by the stream itself.
                    for (final sub in embeddedSubs) ...[
                      const SizedBox(height: 4),
                      _DrawerItem(
                        label: sub.language,
                        node: _nodeFor('sub:${sub.id}'),
                        focusKey: 'sub:${sub.id}',
                        isSelected: widget.selectedSubtitle?.id == sub.id,
                        onSelect: () => widget.onSelectSubtitle(sub),
                      ),
                    ],
                    // Catalogue tracks grouped by language (English first),
                    // release name as the label, provider as the note.
                    for (final group in groups) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(4, 18, 4, 6),
                        child: Text(
                          group.language,
                          style: const TextStyle(
                            color: Colors.white38,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.1,
                          ),
                        ),
                      ),
                      for (var i = 0; i < group.items.length; i++) ...[
                        _DrawerItem(
                          label: group.names[i],
                          note: group.items[i].provider.isNotEmpty
                              ? group.items[i].provider
                              : group.items[i].source,
                          node: _nodeFor('sub:${group.items[i].id}'),
                          focusKey: 'sub:${group.items[i].id}',
                          isSelected:
                              widget.selectedSubtitle?.id == group.items[i].id,
                          onSelect: () =>
                              widget.onSelectSubtitle(group.items[i]),
                        ),
                      ],
                    ],

                    if (widget.audioTracks.isNotEmpty) ...[
                      const SizedBox(height: 32),
                      const Text(
                        'Audio',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 16),
                      for (final track in widget.audioTracks) ...[
                        const SizedBox(height: 4),
                        _DrawerItem(
                          label: track.label,
                          node: _nodeFor('audio:${track.id}'),
                          isSelected: widget.selectedAudioTrackId == track.id,
                          onSelect: () => widget.onSelectAudioTrack(track.id),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DrawerItem extends StatelessWidget {
  const _DrawerItem({
    required this.label,
    required this.node,
    required this.isSelected,
    required this.onSelect,
    this.note,
    this.focusKey,
  });

  final String label;
  final String? note;
  final FocusNode node;
  final bool isSelected;
  final VoidCallback onSelect;

  /// Stable focus id; defaults to the label. Pass the track id when labels
  /// can repeat across language groups.
  final String? focusKey;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: node,
      builder: (context, _) {
        final hasFocus = node.hasFocus;
        final showPill = isSelected;

        return TvFocusable(
          focusNode: node,
          focusId: 'drawer:${focusKey ?? label}',
          onSelect: onSelect,
          showRing: false,
          scale: 1.0,
          borderRadius: BorderRadius.circular(6),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            decoration: BoxDecoration(
              color: showPill
                  ? Colors.white
                  : (hasFocus ? const Color(0x33FFFFFF) : Colors.transparent),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(
                color: hasFocus && !showPill
                    ? Colors.white60
                    : (hasFocus && showPill
                          ? kPrimaryAccent
                          : Colors.transparent),
                width: 2,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                    color: showPill
                        ? Colors.black
                        : (hasFocus ? Colors.white : Colors.white70),
                  ),
                ),
                if (note != null && note!.isNotEmpty)
                  Text(
                    note!,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: showPill ? Colors.black54 : Colors.white38,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
