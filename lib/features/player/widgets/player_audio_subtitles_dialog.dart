import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Option item for the Audio or Subtitles column.
class TrackOption {
  const TrackOption({
    required this.id,
    required this.label,
    this.note,
    this.section,
  });

  final String id;
  final String label;

  /// Small secondary line (the catalogue/provider a subtitle came from), as
  /// in the embed player's subtitle menu.
  final String? note;

  /// Group header (a language) this row belongs to. Rows are rendered under
  /// a header whenever the section changes; null = ungrouped (audio rows,
  /// embedded tracks).
  final String? section;
}

/// Result returned when the user taps `Apply` in [PlayerAudioSubtitlesDialog].
class AudioSubtitlesSelection {
  const AudioSubtitlesSelection({
    required this.audioId,
    required this.subtitleId,
    this.subtitleDelayMs = 0,
    this.subtitleScale = 1,
    this.subtitleBg = true,
  });

  final String audioId;
  final String? subtitleId;
  final int subtitleDelayMs;

  /// Subtitle size multiplier (0.8 / 1.0 / 1.25).
  final double subtitleScale;

  /// Subtitle background box on/off.
  final bool subtitleBg;
}

/// Two-column landscape modal for Audio & Subtitles, modeled directly on
/// `media_1794066168067_0a4f9131.webp` with pure crisp white (`#FFFFFF`)
/// typography and controls.
///
/// Automatically pauses playback when opened and resumes playback when closed.
///
/// Subtitle behaviour mirrors the embed player: rows grouped by language with
/// release + provider labels, sync in 250 ms steps, an S/M/L size cycle and a
/// background toggle, a loading/empty/failed status row with tap-to-retry,
/// and a live-updating list (the catalogue keeps merging in the background).
class PlayerAudioSubtitlesDialog extends StatefulWidget {
  const PlayerAudioSubtitlesDialog({
    super.key,
    required this.audioOptions,
    required this.initialAudioId,
    required this.subtitleOptions,
    required this.initialSubtitleId,
    this.subtitleDelayMs = 0,
    this.subtitleScale = 1,
    this.subtitleBg = true,
    this.showSubtitleSync = false,
    this.bottomLeftExtra,
    this.subtitleOptionsListenable,
    this.subtitleStatusListenable,
    this.onRetrySubtitles,
  });

  final List<TrackOption> audioOptions;
  final String initialAudioId;
  final List<TrackOption> subtitleOptions;
  final String? initialSubtitleId;
  final int subtitleDelayMs;
  final double subtitleScale;
  final bool subtitleBg;
  final bool showSubtitleSync;
  final Widget? bottomLeftExtra;

  /// Live replacement for [subtitleOptions] while the dialog is open: the
  /// catalogue (and embedded tracks) keep arriving after it opens.
  final ValueListenable<List<TrackOption>>? subtitleOptionsListenable;

  /// 'loading' | 'empty' | 'failed' | '' — shown when there are no rows yet.
  final ValueListenable<String>? subtitleStatusListenable;

  /// Tap-to-retry for the failed/empty status row.
  final VoidCallback? onRetrySubtitles;

  /// Opens the two-column Audio & Subtitles modal, pausing the player on entry
  /// and resuming playback when the modal is dismissed (Cancel, Apply, or Back).
  static Future<AudioSubtitlesSelection?> show(
    BuildContext context, {
    required List<TrackOption> audioOptions,
    required String initialAudioId,
    required List<TrackOption> subtitleOptions,
    required String? initialSubtitleId,
    int subtitleDelayMs = 0,
    double subtitleScale = 1,
    bool subtitleBg = true,
    bool showSubtitleSync = false,
    required VoidCallback onPause,
    required VoidCallback onResume,
    Widget? bottomLeftExtra,
    ValueListenable<List<TrackOption>>? subtitleOptionsListenable,
    ValueListenable<String>? subtitleStatusListenable,
    VoidCallback? onRetrySubtitles,
  }) async {
    onPause();
    try {
      return await showGeneralDialog<AudioSubtitlesSelection>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Audio & Subtitles',
        barrierColor: const Color(0xF2000000),
        transitionDuration: const Duration(milliseconds: 180),
        pageBuilder: (ctx, anim, secAnim) => FadeTransition(
          opacity: anim,
          child: PlayerAudioSubtitlesDialog(
            audioOptions: audioOptions,
            initialAudioId: initialAudioId,
            subtitleOptions: subtitleOptions,
            initialSubtitleId: initialSubtitleId,
            subtitleDelayMs: subtitleDelayMs,
            subtitleScale: subtitleScale,
            subtitleBg: subtitleBg,
            showSubtitleSync: showSubtitleSync,
            bottomLeftExtra: bottomLeftExtra,
            subtitleOptionsListenable: subtitleOptionsListenable,
            subtitleStatusListenable: subtitleStatusListenable,
            onRetrySubtitles: onRetrySubtitles,
          ),
        ),
      );
    } finally {
      onResume();
    }
  }

  @override
  State<PlayerAudioSubtitlesDialog> createState() =>
      _PlayerAudioSubtitlesDialogState();
}

class _PlayerAudioSubtitlesDialogState
    extends State<PlayerAudioSubtitlesDialog> {
  late String _selectedAudioId;
  late String? _selectedSubtitleId;
  late int _subtitleDelayMs;
  late double _subtitleScale;
  late bool _subtitleBg;

  static const List<double> _sizes = [0.8, 1.0, 1.25];
  static const List<String> _sizeNames = ['S', 'M', 'L'];

  @override
  void initState() {
    super.initState();
    _selectedAudioId = widget.initialAudioId;
    _selectedSubtitleId = widget.initialSubtitleId;
    _subtitleDelayMs = widget.subtitleDelayMs.clamp(-10000, 10000);
    _subtitleScale = _sizes.contains(widget.subtitleScale)
        ? widget.subtitleScale
        : 1;
    _subtitleBg = widget.subtitleBg;
  }

  void _shiftDelay(int deltaMs) {
    setState(() {
      _subtitleDelayMs = (_subtitleDelayMs + deltaMs).clamp(-10000, 10000);
    });
  }

  void _cycleSize() {
    setState(() {
      final i = _sizes.indexOf(_subtitleScale);
      _subtitleScale = _sizes[(i + 1) % _sizes.length];
    });
  }

  String get _sizeName {
    final i = _sizes.indexOf(_subtitleScale);
    return i < 0 ? 'M' : _sizeNames[i];
  }

  /// Rows for the subtitle column: Off, then any ungrouped rows (embedded),
  /// then grouped rows with a header whenever the section changes. A null
  /// section in a row record marks a header; an empty options list leaves
  /// room for the status row.
  List<({String? section, TrackOption? option, String? status})> _subRows(
    List<TrackOption> options,
    String status,
  ) {
    final rows = <({String? section, TrackOption? option, String? status})>[
      (section: null, option: null, status: null), // Off row marker
    ];
    String? lastSection;
    var sectionSeen = false;
    for (final option in options) {
      final section = option.section;
      if (section != null && (!sectionSeen || section != lastSection)) {
        rows.add((section: section, option: null, status: null));
        lastSection = section;
        sectionSeen = true;
      }
      rows.add((section: null, option: option, status: null));
    }
    if (options.isEmpty) {
      rows.add((section: null, option: null, status: status));
    }
    return rows;
  }

  Widget _subtitleListenableBuilder() {
    Widget buildList(List<TrackOption> options, String status) {
      final rows = _subRows(options, status);
      return ListView.builder(
        padding: const EdgeInsets.only(bottom: 72),
        itemCount: rows.length,
        itemBuilder: (context, index) {
          final row = rows[index];
          if (row.section != null) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(36, 16, 4, 6),
              child: Text(
                row.section!,
                style: const TextStyle(
                  color: Colors.white38,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.1,
                ),
              ),
            );
          }
          if (row.status != null) {
            final failed = row.status == 'failed';
            final text = switch (row.status) {
              'loading' => 'Looking for subtitles…',
              'failed' => 'Subtitle lookup failed — tap to retry',
              _ => 'No subtitles found for this title. Tap to retry.',
            };
            return InkWell(
              onTap: (failed || row.status == 'empty')
                  ? widget.onRetrySubtitles
                  : null,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(36, 12, 4, 12),
                child: Text(
                  text,
                  style: const TextStyle(color: Colors.white38, fontSize: 13),
                ),
              ),
            );
          }
          final option = row.option;
          if (option == null) {
            // Off row.
            final isOff =
                _selectedSubtitleId == null || _selectedSubtitleId!.isEmpty;
            return _TrackRow(
              label: 'Off',
              selected: isOff,
              onTap: () => setState(() => _selectedSubtitleId = null),
            );
          }
          return _TrackRow(
            label: option.label,
            note: option.note,
            selected: option.id == _selectedSubtitleId,
            onTap: () => setState(() => _selectedSubtitleId = option.id),
          );
        },
      );
    }

    final optionsListenable = widget.subtitleOptionsListenable;
    final statusListenable = widget.subtitleStatusListenable;
    if (optionsListenable == null && statusListenable == null) {
      return buildList(widget.subtitleOptions, '');
    }
    return ListenableBuilder(
      listenable: Listenable.merge([
        if (optionsListenable != null) optionsListenable,
        if (statusListenable != null) statusListenable,
      ]),
      builder: (context, _) => buildList(
        optionsListenable?.value ?? widget.subtitleOptions,
        statusListenable?.value ?? '',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final cutout = math.max(mq.padding.left, mq.padding.right);
    final topInset = mq.padding.top;
    final bottomInset = mq.padding.bottom;

    final audios = widget.audioOptions.isEmpty
        ? const [TrackOption(id: 'default', label: 'English [Original]')]
        : widget.audioOptions;

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Padding(
        padding: EdgeInsets.fromLTRB(
          36 + cutout,
          28 + topInset,
          36 + cutout,
          20 + bottomInset,
        ),
        child: Stack(
          children: [
            // Two columns: Audio (left) and Subtitles (right)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Left Column: Audio
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(left: 36, bottom: 20),
                        child: Text(
                          'Audio',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Expanded(
                        child: ListView.builder(
                          padding: const EdgeInsets.only(bottom: 72),
                          itemCount: audios.length,
                          itemBuilder: (context, index) {
                            final item = audios[index];
                            final selected = item.id == _selectedAudioId;
                            return _TrackRow(
                              label: item.label,
                              selected: selected,
                              onTap: () =>
                                  setState(() => _selectedAudioId = item.id),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 32),
                // Right Column: Subtitles
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Padding(
                        padding: EdgeInsets.only(left: 36, bottom: 20),
                        child: Text(
                          'Subtitles',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 22,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (widget.showSubtitleSync)
                        Padding(
                          padding: const EdgeInsets.only(left: 36, bottom: 8),
                          child: Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: 6,
                            children: [
                              const Text(
                                'Sync',
                                style: TextStyle(
                                  color: Colors.white70,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              _SyncButton(
                                label: '−0.25s',
                                onTap: () => _shiftDelay(-250),
                              ),
                              SizedBox(
                                width: 56,
                                child: Text(
                                  '${_subtitleDelayMs >= 0 ? '+' : ''}'
                                  '${(_subtitleDelayMs / 1000).toStringAsFixed(1)}s',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontFeatures: [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                              _SyncButton(
                                label: '+0.25s',
                                onTap: () => _shiftDelay(250),
                              ),
                              _SyncButton(
                                label: 'Aa $_sizeName',
                                onTap: _cycleSize,
                              ),
                              _SyncButton(
                                label: _subtitleBg ? 'BG on' : 'BG off',
                                onTap: () =>
                                    setState(() => _subtitleBg = !_subtitleBg),
                              ),
                              if (_subtitleDelayMs != 0)
                                _SyncButton(
                                  label: 'Reset',
                                  onTap: () =>
                                      setState(() => _subtitleDelayMs = 0),
                                ),
                            ],
                          ),
                        ),
                      Expanded(child: _subtitleListenableBuilder()),
                    ],
                  ),
                ),
              ],
            ),

            if (widget.bottomLeftExtra != null)
              Positioned(left: 0, bottom: 0, child: widget.bottomLeftExtra!),

            // Bottom-Right Cancel & Apply pill buttons
            Positioned(
              right: 0,
              bottom: 0,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    height: 44,
                    child: TextButton(
                      style: TextButton.styleFrom(
                        backgroundColor: const Color(0xFF38383A),
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(horizontal: 26),
                        shape: const StadiumBorder(),
                      ),
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text(
                        'Cancel',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  SizedBox(
                    height: 44,
                    child: TextButton(
                      style: TextButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 28),
                        shape: const StadiumBorder(),
                      ),
                      onPressed: () {
                        Navigator.of(context).pop(
                          AudioSubtitlesSelection(
                            audioId: _selectedAudioId,
                            subtitleId: _selectedSubtitleId,
                            subtitleDelayMs: _subtitleDelayMs,
                            subtitleScale: _subtitleScale,
                            subtitleBg: _subtitleBg,
                          ),
                        );
                      },
                      child: const Text(
                        'Apply',
                        style: TextStyle(
                          color: Colors.black,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SyncButton extends StatelessWidget {
  const _SyncButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        foregroundColor: Colors.white70,
      ),
      onPressed: onTap,
      child: Text(
        label,
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}

class _TrackRow extends StatelessWidget {
  const _TrackRow({
    required this.label,
    required this.selected,
    required this.onTap,
    this.note,
  });

  final String label;
  final String? note;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
        child: Row(
          children: [
            SizedBox(
              width: 32,
              child: selected
                  ? const Icon(Icons.check, color: Colors.white, size: 22)
                  : null,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? Colors.white : Colors.white70,
                      fontSize: 16,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                  if (note != null && note!.isNotEmpty)
                    Text(
                      note!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white38,
                        fontSize: 11.5,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
