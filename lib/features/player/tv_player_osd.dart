/// The shared TV player OSD: one transport bar for the embed player, the native
/// `media_kit` player, sports and IPTV — because on a television they are the
/// same three things (seek, play/pause, and where am I).
///
/// Revamped to match the modern Netflix TV player experience with top controls,
/// interactive scrubber seek mode, quick subtitle presets, a right-side drawer
/// for full audio & subtitle selection, and direct source selection.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../app/tv_theme.dart';
import '../../core/tv_keys.dart';
import '../../core/tv_osd_keys.dart';
import '../../services/subtitles/subtitle_service.dart';
import '../../shared/logger.dart';
import '../../shared/motion.dart';
import '../../shared/tv_widgets.dart';
import 'widgets/tv_subtitles_drawer.dart';

/// What the OSD can ask its owner to do.
class TvPlayerOsdActions {
  const TvPlayerOsdActions({
    required this.onPlayPause,
    required this.onSeekBy,
    this.onSeekTo,
    this.onPlayFromBeginning,
    this.onNextEpisode,
    this.onEpisodes,
    this.onSources,
    this.onSubtitles,
    this.onSelectSubtitle,
    this.onSelectAudio,
    this.onSubtitleDelayDelta,
    this.onCycleSubtitleSize,
    this.onToggleSubtitleBg,
    this.onSkipSegment,
    this.onClose,
    this.onOpenExternal,
  });

  final VoidCallback onPlayPause;
  final void Function(int seconds) onSeekBy;
  final void Function(Duration to)? onSeekTo;
  final VoidCallback? onPlayFromBeginning;
  final VoidCallback? onNextEpisode;
  final VoidCallback? onEpisodes;
  final VoidCallback? onSources;
  final VoidCallback? onSubtitles;
  final void Function(SubtitleItem? item)? onSelectSubtitle;
  final void Function(String audioTrackId)? onSelectAudio;

  /// Subtitle style controls for the drawer (sync step, size cycle,
  /// background toggle) — embed-player parity. Null hides the control.
  final void Function(int deltaMs)? onSubtitleDelayDelta;
  final VoidCallback? onCycleSubtitleSize;
  final VoidCallback? onToggleSubtitleBg;
  final VoidCallback? onSkipSegment;
  final VoidCallback? onClose;
  final VoidCallback? onOpenExternal;
}

class TvPlayerOsd extends StatefulWidget {
  const TvPlayerOsd({
    super.key,
    required this.visible,
    required this.playing,
    required this.position,
    required this.duration,
    required this.actions,
    this.title = '',
    this.subtitle,
    this.seasonEpisodeLabel,
    this.buffering = false,
    this.showEpisodes = false,
    this.showNextEpisode = false,
    this.skipLabel,
    this.availableSubtitles = const [],
    this.selectedSubtitle,
    this.subtitleDelayMs = 0,
    this.subtitleScale = 1,
    this.subtitleBg = true,
    this.audioTracks = const [],
    this.selectedAudioTrackId = 'default',
    this.onOsdInteraction,
  });

  final bool visible;
  final bool playing;
  final Duration position;
  final Duration duration;
  final TvPlayerOsdActions actions;
  final String title;
  final String? subtitle;
  final String? seasonEpisodeLabel;
  final bool buffering;
  final bool showEpisodes;
  final bool showNextEpisode;
  final String? skipLabel;
  final List<SubtitleItem> availableSubtitles;
  final SubtitleItem? selectedSubtitle;
  final int subtitleDelayMs;
  final double subtitleScale;
  final bool subtitleBg;
  final List<({String id, String label})> audioTracks;
  final String selectedAudioTrackId;
  final VoidCallback? onOsdInteraction;

  static String clock(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  @override
  State<TvPlayerOsd> createState() => _TvPlayerOsdState();
}

class _TvPlayerOsdState extends State<TvPlayerOsd>
    with SingleTickerProviderStateMixin {
  // Top-left actions
  final FocusNode _backNode = FocusNode(debugLabel: 'osd:top_back');
  final FocusNode _restartNode = FocusNode(debugLabel: 'osd:top_restart');
  final FocusNode _externalNode = FocusNode(debugLabel: 'osd:top_external');
  final FocusNode _nextEpNode = FocusNode(debugLabel: 'osd:top_next');

  // Transport & Scrubber
  final FocusNode _playNode = FocusNode(debugLabel: 'osd:play');
  final FocusNode _scrubberNode = FocusNode(debugLabel: 'osd:scrubber');

  // Bottom Quick Subtitle Bar
  final FocusNode _pillOffNode = FocusNode(debugLabel: 'osd:pill_off');
  final FocusNode _pillEngNode = FocusNode(debugLabel: 'osd:pill_eng');
  final FocusNode _pillSecondNode = FocusNode(debugLabel: 'osd:pill_second');
  final FocusNode _pillOtherNode = FocusNode(debugLabel: 'osd:pill_other');
  final FocusNode _pillSourceNode = FocusNode(debugLabel: 'osd:pill_source');

  bool _drawerOpen = false;
  late final AnimationController _osdAnim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 170),
  );
  late final Animation<double> _osdFade = CurvedAnimation(
    parent: _osdAnim,
    curve: AppMotion.enter,
    reverseCurve: AppMotion.exit,
  );

  bool get _shouldShow => widget.visible || _drawerOpen;

  void _syncOsdVisibility({bool immediate = false}) {
    final target = _shouldShow ? 1.0 : 0.0;
    if (immediate || (mounted && AppMotion.isReduced(context))) {
      _osdAnim.value = target;
    } else if (_shouldShow) {
      _osdAnim.forward();
    } else {
      _osdAnim.reverse();
    }
  }

  @override
  void initState() {
    super.initState();
    _osdAnim.addStatusListener((status) {
      if (status == AnimationStatus.dismissed && mounted) {
        setState(() {});
      }
    });
    if (_shouldShow) {
      _osdAnim.value = 1.0;
    }
    if (widget.visible && !_drawerOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _playNode.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(TvPlayerOsd oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible || _shouldShow) {
      _syncOsdVisibility();
    }
    if (!oldWidget.visible && widget.visible && !_drawerOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _playNode.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _osdAnim.dispose();
    _backNode.dispose();
    _restartNode.dispose();
    _externalNode.dispose();
    _nextEpNode.dispose();
    _playNode.dispose();
    _scrubberNode.dispose();
    _pillOffNode.dispose();
    _pillEngNode.dispose();
    _pillSecondNode.dispose();
    _pillOtherNode.dispose();
    _pillSourceNode.dispose();
    super.dispose();
  }

  void _notifyInteraction() {
    widget.onOsdInteraction?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (!_shouldShow && _osdAnim.isDismissed) return const SizedBox.shrink();

    final pct = widget.duration.inMilliseconds <= 0
        ? 0.0
        : (widget.position.inMilliseconds / widget.duration.inMilliseconds)
              .clamp(0.0, 1.0)
              .toDouble();

    // Determine English and Secondary (e.g. Indonesian) subtitle options
    SubtitleItem? engSub;
    SubtitleItem? secondSub;
    for (final s in widget.availableSubtitles) {
      final lang = s.lang.toLowerCase();
      if (engSub == null &&
          (lang.startsWith('en') ||
              s.language.toLowerCase().contains('english'))) {
        engSub = s;
      } else if (secondSub == null &&
          (lang == 'ind' ||
              lang == 'id' ||
              s.language.toLowerCase().contains('indonesian'))) {
        secondSub = s;
      }
    }
    // Fallback second sub to any other non-English language if Indonesian isn't available
    if (secondSub == null && widget.availableSubtitles.isNotEmpty) {
      for (final s in widget.availableSubtitles) {
        if (s != engSub) {
          secondSub = s;
          break;
        }
      }
    }

    final isEngSelected =
        engSub != null && widget.selectedSubtitle?.id == engSub.id;
    final isSecondSelected =
        secondSub != null && widget.selectedSubtitle?.id == secondSub.id;
    final secondLabel = secondSub?.language ?? 'Indonesian';

    return Positioned.fill(
      child: IgnorePointer(
        ignoring: !_shouldShow,
        child: FadeTransition(
          opacity: _osdFade,
          child: Stack(
            children: [
              // Gradient backdrop
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Color(0xCC000000),
                          Color(0x1A000000),
                          Color(0x33000000),
                          Color(0xE6000000),
                        ],
                        stops: [0.0, 0.35, 0.65, 1.0],
                      ),
                    ),
                  ),
                ),
              ),

              // Main Controls
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: TvDims.overscanH * 0.8,
                    vertical: TvDims.overscanV * 0.6,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // ── Top Row: Left Actions & Right Title ──────────────────
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Top Left Actions Cluster
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  _TopIconButton(
                                    node: _backNode,
                                    icon: Icons.arrow_back_rounded,
                                    label: 'Back',
                                    onSelect: () =>
                                        widget.actions.onClose?.call(),
                                    onRight: () => _restartNode.requestFocus(),
                                    onDown: () => _playNode.requestFocus(),
                                  ),
                                  const SizedBox(width: 14),
                                  _TopIconButton(
                                    node: _restartNode,
                                    icon: Icons.replay_rounded,
                                    label: 'Play from beginning',
                                    onSelect: () => widget
                                        .actions
                                        .onPlayFromBeginning
                                        ?.call(),
                                    onLeft: () => _backNode.requestFocus(),
                                    onRight: () {
                                      if (widget.actions.onOpenExternal !=
                                          null) {
                                        _externalNode.requestFocus();
                                      } else if (widget.showNextEpisode) {
                                        _nextEpNode.requestFocus();
                                      }
                                    },
                                    onDown: () => _scrubberNode.requestFocus(),
                                  ),
                                  if (widget.actions.onOpenExternal !=
                                      null) ...[
                                    const SizedBox(width: 14),
                                    _TopIconButton(
                                      node: _externalNode,
                                      icon: Icons.open_in_new_rounded,
                                      label: 'Open in external player',
                                      onSelect: () =>
                                          widget.actions.onOpenExternal?.call(),
                                      onLeft: () => _restartNode.requestFocus(),
                                      onRight: () {
                                        if (widget.showNextEpisode) {
                                          _nextEpNode.requestFocus();
                                        }
                                      },
                                      onDown: () =>
                                          _scrubberNode.requestFocus(),
                                    ),
                                  ],
                                  if (widget.showNextEpisode) ...[
                                    const SizedBox(width: 14),
                                    _TopIconButton(
                                      node: _nextEpNode,
                                      icon: Icons.skip_next_rounded,
                                      label: 'Next episode',
                                      onSelect: () =>
                                          widget.actions.onNextEpisode?.call(),
                                      onLeft: () =>
                                          widget.actions.onOpenExternal != null
                                          ? _externalNode.requestFocus()
                                          : _restartNode.requestFocus(),
                                      onDown: () =>
                                          _scrubberNode.requestFocus(),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 6),
                              const Padding(
                                padding: EdgeInsets.only(left: 4),
                                child: Text(
                                  'OPTIONS',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white60,
                                    letterSpacing: 1.2,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const Spacer(),
                          // Top Right Title & Episode Metadata
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                widget.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                  letterSpacing: 0.3,
                                ),
                              ),
                              if (widget.seasonEpisodeLabel != null &&
                                  widget.seasonEpisodeLabel!.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    widget.seasonEpisodeLabel!,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: Colors.white70,
                                    ),
                                  ),
                                )
                              else if (widget.subtitle != null &&
                                  widget.subtitle!.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 4),
                                  child: Text(
                                    widget.subtitle!,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w500,
                                      color: Colors.white70,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),

                      const Spacer(),

                      // ── Transport Area: Play/Pause, Clocks & Scrubber ─────────
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          // Play / Pause Circular Button
                          CallbackShortcuts(
                            bindings: {
                              const SingleActivator(
                                LogicalKeyboardKey.arrowRight,
                              ): () {
                                _notifyInteraction();
                                _scrubberNode.requestFocus();
                              },
                              const SingleActivator(
                                LogicalKeyboardKey.arrowUp,
                              ): () {
                                _notifyInteraction();
                                _backNode.requestFocus();
                              },
                              const SingleActivator(
                                LogicalKeyboardKey.arrowDown,
                              ): () {
                                _notifyInteraction();
                                _pillOffNode.requestFocus();
                              },
                            },
                            child: TvFocusable(
                              focusNode: _playNode,
                              focusId: 'osd:play_pause',
                              scale: 1.08,
                              showRing: true,
                              borderRadius: BorderRadius.circular(32),
                              onSelect: () {
                                _notifyInteraction();
                                widget.actions.onPlayPause();
                              },
                              child: Container(
                                width: 58,
                                height: 58,
                                decoration: const BoxDecoration(
                                  color: Colors.white,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  widget.playing
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                  size: 36,
                                  color: Colors.black,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 18),
                          // Current Position
                          Text(
                            TvPlayerOsd.clock(widget.position),
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(width: 16),
                          // Scrubber (Interactive Seek Mode)
                          Expanded(
                            child: _TvScrubber(
                              focusNode: _scrubberNode,
                              pct: pct,
                              position: widget.position,
                              duration: widget.duration,
                              onSeekBy: (s) {
                                _notifyInteraction();
                                widget.actions.onSeekBy(s);
                              },
                              onBackToPlay: () {
                                _notifyInteraction();
                                _playNode.requestFocus();
                              },
                              onUp: () {
                                _notifyInteraction();
                                _restartNode.requestFocus();
                              },
                              onDown: () {
                                _notifyInteraction();
                                _pillEngNode.requestFocus();
                              },
                              onTogglePlay: () {
                                _notifyInteraction();
                                widget.actions.onPlayPause();
                              },
                            ),
                          ),
                          const SizedBox(width: 16),
                          // Total / Remaining Duration
                          Text(
                            TvPlayerOsd.clock(widget.duration),
                            style: const TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: Colors.white70,
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 14),

                      // ── Bottom Row: Quick Subtitle Presets & Source Selector ──
                      Row(
                        children: [
                          // Subtitles Off
                          _QuickPill(
                            node: _pillOffNode,
                            label: widget.selectedSubtitle == null
                                ? 'Off'
                                : 'Off',
                            isSelected: widget.selectedSubtitle == null,
                            showCheck: widget.selectedSubtitle == null,
                            onSelect: () {
                              _notifyInteraction();
                              widget.actions.onSelectSubtitle?.call(null);
                            },
                            onUp: () => _playNode.requestFocus(),
                            onRight: () => _pillEngNode.requestFocus(),
                          ),
                          const SizedBox(width: 12),
                          // English Subtitles
                          _QuickPill(
                            node: _pillEngNode,
                            label: 'English',
                            isSelected: isEngSelected,
                            showCheck: isEngSelected,
                            enabled: engSub != null,
                            onSelect: () {
                              _notifyInteraction();
                              if (engSub != null) {
                                widget.actions.onSelectSubtitle?.call(engSub);
                              }
                            },
                            onLeft: () => _pillOffNode.requestFocus(),
                            onUp: () => _playNode.requestFocus(),
                            onRight: () => _pillSecondNode.requestFocus(),
                          ),
                          const SizedBox(width: 12),
                          // Secondary Subtitle (Indonesian)
                          _QuickPill(
                            node: _pillSecondNode,
                            label: secondLabel,
                            isSelected: isSecondSelected,
                            showCheck: isSecondSelected,
                            enabled: secondSub != null,
                            onSelect: () {
                              _notifyInteraction();
                              if (secondSub != null) {
                                widget.actions.onSelectSubtitle?.call(
                                  secondSub,
                                );
                              }
                            },
                            onLeft: () => _pillEngNode.requestFocus(),
                            onUp: () => _scrubberNode.requestFocus(),
                            onRight: () => _pillOtherNode.requestFocus(),
                          ),
                          const SizedBox(width: 12),
                          // "Other..." (Opens right-side drawer)
                          _QuickPill(
                            node: _pillOtherNode,
                            label: 'Other...',
                            isSelected: false,
                            onSelect: () {
                              _notifyInteraction();
                              setState(() => _drawerOpen = true);
                            },
                            onLeft: () => _pillSecondNode.requestFocus(),
                            onUp: () => _scrubberNode.requestFocus(),
                            onRight: () => _pillSourceNode.requestFocus(),
                          ),
                          const SizedBox(width: 12),
                          // Source Selector Button (⚙)
                          _QuickPill(
                            node: _pillSourceNode,
                            icon: Icons.settings_rounded,
                            label: '',
                            isSelected: false,
                            onSelect: () {
                              _notifyInteraction();
                              widget.actions.onSources?.call();
                            },
                            onLeft: () => _pillOtherNode.requestFocus(),
                            onUp: () => _scrubberNode.requestFocus(),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

              // Right-Side Subtitles & Audio Drawer
              TvSubtitlesDrawer(
                isOpen: _drawerOpen,
                availableSubtitles: widget.availableSubtitles,
                selectedSubtitle: widget.selectedSubtitle,
                onSelectSubtitle: (sub) {
                  _notifyInteraction();
                  widget.actions.onSelectSubtitle?.call(sub);
                  setState(() => _drawerOpen = false);
                  _pillOtherNode.requestFocus();
                },
                audioTracks: widget.audioTracks,
                selectedAudioTrackId: widget.selectedAudioTrackId,
                onSelectAudioTrack: (id) {
                  _notifyInteraction();
                  widget.actions.onSelectAudio?.call(id);
                  setState(() => _drawerOpen = false);
                  _pillOtherNode.requestFocus();
                },
                subtitleDelayMs: widget.subtitleDelayMs,
                subtitleScale: widget.subtitleScale,
                subtitleBg: widget.subtitleBg,
                onSubtitleDelayDelta:
                    widget.actions.onSubtitleDelayDelta == null
                    ? null
                    : (delta) {
                        _notifyInteraction();
                        widget.actions.onSubtitleDelayDelta!(delta);
                      },
                onCycleSubtitleSize: widget.actions.onCycleSubtitleSize == null
                    ? null
                    : () {
                        _notifyInteraction();
                        widget.actions.onCycleSubtitleSize!();
                      },
                onToggleSubtitleBg: widget.actions.onToggleSubtitleBg == null
                    ? null
                    : () {
                        _notifyInteraction();
                        widget.actions.onToggleSubtitleBg!();
                      },
                onClose: () {
                  _notifyInteraction();
                  setState(() => _drawerOpen = false);
                  _syncOsdVisibility();
                  _pillOtherNode.requestFocus();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TopIconButton extends StatelessWidget {
  const _TopIconButton({
    required this.node,
    required this.icon,
    required this.label,
    required this.onSelect,
    this.onLeft,
    this.onRight,
    this.onDown,
  });

  final FocusNode node;
  final IconData icon;
  final String label;
  final VoidCallback onSelect;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final VoidCallback? onDown;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        if (onLeft != null) ...{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): onLeft!,
        },
        if (onRight != null) ...{
          const SingleActivator(LogicalKeyboardKey.arrowRight): onRight!,
        },
        if (onDown != null) ...{
          const SingleActivator(LogicalKeyboardKey.arrowDown): onDown!,
        },
      },
      child: TvFocusable(
        focusNode: node,
        focusId: 'top:$label',
        onSelect: onSelect,
        showRing: true,
        scale: 1.1,
        borderRadius: BorderRadius.circular(24),
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: const Color(0x66000000),
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0x33FFFFFF), width: 1.5),
          ),
          child: Icon(icon, size: 24, color: Colors.white),
        ),
      ),
    );
  }
}

class _TvScrubber extends StatelessWidget {
  const _TvScrubber({
    required this.focusNode,
    required this.pct,
    required this.position,
    required this.duration,
    required this.onSeekBy,
    required this.onBackToPlay,
    required this.onUp,
    required this.onDown,
    required this.onTogglePlay,
  });

  final FocusNode focusNode;
  final double pct;
  final Duration position;
  final Duration duration;
  final void Function(int seconds) onSeekBy;
  final VoidCallback onBackToPlay;
  final VoidCallback onUp;
  final VoidCallback onDown;
  final VoidCallback onTogglePlay;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (position.inSeconds <= 2) {
            onBackToPlay();
          } else {
            onSeekBy(-kTvSeekStepSeconds);
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          onSeekBy(kTvSeekStepSeconds);
        },
        const SingleActivator(LogicalKeyboardKey.arrowUp): onUp,
        const SingleActivator(LogicalKeyboardKey.arrowDown): onDown,
      },
      child: TvFocusable(
        focusNode: focusNode,
        focusId: 'osd:scrubber',
        onSelect: onTogglePlay,
        showRing: false,
        scale: 1.0,
        borderRadius: BorderRadius.circular(8),
        child: ListenableBuilder(
          listenable: focusNode,
          builder: (context, _) {
            final isFocused = focusNode.hasFocus;
            return Container(
              height: 36,
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  // Track background
                  Container(
                    height: isFocused ? 7 : 5,
                    decoration: BoxDecoration(
                      color: const Color(0x44FFFFFF),
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
                  // Played progress
                  FractionallySizedBox(
                    widthFactor: pct,
                    child: Container(
                      height: isFocused ? 7 : 5,
                      decoration: BoxDecoration(
                        color: kPrimaryAccent,
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                  ),
                  // Scrubber thumb when focused
                  if (isFocused)
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final thumbOffset = (constraints.maxWidth * pct).clamp(
                          0.0,
                          constraints.maxWidth - 16.0,
                        );
                        return Padding(
                          padding: EdgeInsets.only(left: thumbOffset),
                          child: Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              color: Colors.white,
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.black.withValues(alpha: 0.6),
                                  blurRadius: 4,
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _QuickPill extends StatelessWidget {
  const _QuickPill({
    required this.node,
    required this.label,
    this.icon,
    required this.isSelected,
    this.showCheck = false,
    this.enabled = true,
    required this.onSelect,
    this.onLeft,
    this.onRight,
    this.onUp,
  });

  final FocusNode node;
  final String label;
  final IconData? icon;
  final bool isSelected;
  final bool showCheck;
  final bool enabled;
  final VoidCallback onSelect;
  final VoidCallback? onLeft;
  final VoidCallback? onRight;
  final VoidCallback? onUp;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        if (onLeft != null) ...{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): onLeft!,
        },
        if (onRight != null) ...{
          const SingleActivator(LogicalKeyboardKey.arrowRight): onRight!,
        },
        if (onUp != null) ...{
          const SingleActivator(LogicalKeyboardKey.arrowUp): onUp!,
        },
      },
      child: TvFocusable(
        focusNode: node,
        focusId: 'pill:$label',
        onSelect: enabled ? onSelect : null,
        showRing: false,
        scale: 1.0,
        borderRadius: BorderRadius.circular(6),
        child: ListenableBuilder(
          listenable: node,
          builder: (context, _) {
            final isFocused = node.hasFocus;
            return Container(
              height: 42,
              padding: EdgeInsets.symmetric(
                horizontal: icon != null && label.isEmpty ? 14 : 18,
              ),
              decoration: BoxDecoration(
                color: isFocused
                    ? const Color(0xFF454552)
                    : const Color(0x8025252B),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: isFocused
                      ? Colors.white
                      : (isSelected
                            ? const Color(0x66FFFFFF)
                            : Colors.transparent),
                  width: 2,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (showCheck) ...[
                    const Icon(
                      Icons.check_rounded,
                      size: 18,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 8),
                  ],
                  if (icon != null)
                    Icon(
                      icon,
                      size: 20,
                      color: enabled ? Colors.white : Colors.white38,
                    ),
                  if (label.isNotEmpty)
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: isSelected
                            ? FontWeight.w700
                            : FontWeight.w600,
                        color: enabled
                            ? (isFocused || isSelected
                                  ? Colors.white
                                  : Colors.white70)
                            : Colors.white30,
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

/// Full-surface key handling for a TV player: **wraps** the player, it is not a
/// sibling overlay.
class TvPlayerKeyLayer extends StatefulWidget {
  const TvPlayerKeyLayer({
    super.key,
    required this.osdVisible,
    required this.onPlayPause,
    required this.onSeekBy,
    required this.onShowOsd,
    this.onEpisodes,
    this.onPlay,
    this.onPause,
    this.onSkipSegment,
    required this.child,
  });

  final bool osdVisible;
  final VoidCallback onPlayPause;
  final void Function(int seconds) onSeekBy;
  final VoidCallback onShowOsd;
  final VoidCallback? onEpisodes;
  final VoidCallback? onPlay;
  final VoidCallback? onPause;
  final VoidCallback? onSkipSegment;
  final Widget child;

  @override
  State<TvPlayerKeyLayer> createState() => _TvPlayerKeyLayerState();
}

class _TvPlayerKeyLayerState extends State<TvPlayerKeyLayer> {
  final FocusNode _node = FocusNode(debugLabel: 'tv-player-keys');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_node.hasFocus) _node.requestFocus();
    });
  }

  @override
  void didUpdateWidget(TvPlayerKeyLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.osdVisible && !widget.osdVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_node.hasFocus) _node.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  void _run(TvOsdCommand cmd) {
    if (cmd == TvOsdCommand.nothing) return;
    log('tv osd: ${cmd.wire}');
    if (cmd == TvOsdCommand.skipSegment) {
      widget.onSkipSegment?.call();
      return;
    }
    if (!widget.osdVisible) widget.onShowOsd();
    switch (cmd) {
      case TvOsdCommand.togglePlayPause:
        widget.onPlayPause();
      case TvOsdCommand.showOsd:
        widget.onShowOsd();
      case TvOsdCommand.skipSegment:
        widget.onSkipSegment?.call();
      case TvOsdCommand.seekBackward:
        widget.onSeekBy(-kTvSeekStepSeconds);
      case TvOsdCommand.seekForward:
        widget.onSeekBy(kTvSeekStepSeconds);
      case TvOsdCommand.openEpisodes:
        widget.onShowOsd();
        widget.onEpisodes?.call();
      case TvOsdCommand.mediaPlay:
        widget.onPlay?.call();
      case TvOsdCommand.mediaPause:
        widget.onPause?.call();
      case TvOsdCommand.nothing:
        break;
    }
  }

  VoidCallback _bind(LogicalKeyboardKey key) =>
      () => _run(
        resolveOsdKey(
          key,
          osdVisible: widget.osdVisible,
          skipActive: widget.onSkipSegment != null,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final skipActive = widget.onSkipSegment != null;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        if (!widget.osdVisible) ...{
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
            _run(
              resolveOsdKey(LogicalKeyboardKey.arrowLeft, osdVisible: false),
            );
          },
          const SingleActivator(LogicalKeyboardKey.arrowRight): () {
            _run(
              resolveOsdKey(LogicalKeyboardKey.arrowRight, osdVisible: false),
            );
          },
          const SingleActivator(LogicalKeyboardKey.arrowUp): () {
            _run(resolveOsdKey(LogicalKeyboardKey.arrowUp, osdVisible: false));
          },
          const SingleActivator(LogicalKeyboardKey.arrowDown): () {
            _run(
              resolveOsdKey(LogicalKeyboardKey.arrowDown, osdVisible: false),
            );
          },
          const SingleActivator(LogicalKeyboardKey.select): () {
            _run(
              resolveOsdKey(
                LogicalKeyboardKey.select,
                osdVisible: false,
                skipActive: skipActive,
              ),
            );
          },
          const SingleActivator(LogicalKeyboardKey.enter): () {
            _run(
              resolveOsdKey(
                LogicalKeyboardKey.enter,
                osdVisible: false,
                skipActive: skipActive,
              ),
            );
          },
        },
        const SingleActivator(LogicalKeyboardKey.mediaPlayPause): _bind(
          LogicalKeyboardKey.mediaPlayPause,
        ),
        const SingleActivator(LogicalKeyboardKey.mediaPlay): _bind(
          LogicalKeyboardKey.mediaPlay,
        ),
        const SingleActivator(LogicalKeyboardKey.mediaPause): _bind(
          LogicalKeyboardKey.mediaPause,
        ),
        const SingleActivator(LogicalKeyboardKey.mediaRewind): _bind(
          LogicalKeyboardKey.mediaRewind,
        ),
        const SingleActivator(LogicalKeyboardKey.mediaFastForward): _bind(
          LogicalKeyboardKey.mediaFastForward,
        ),
      },
      child: Focus(focusNode: _node, autofocus: true, child: widget.child),
    );
  }
}
