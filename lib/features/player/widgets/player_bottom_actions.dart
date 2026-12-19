import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../../../services/introdb/introdb_models.dart';
import '../skip_segment_button.dart';

/// Bottom scrubber + action toolbar matching `seriesplayer.webp` and
/// `movieplayer.webp` (with the `Clip` button omitted per user instruction,
/// and all icons/labels rendered in pure crisp white `#FFFFFF`).
class PlayerBottomControls extends StatelessWidget {
  const PlayerBottomControls({
    super.key,
    required this.itemType,
    required this.positionSeconds,
    required this.durationSeconds,
    required this.playbackSpeed,
    required this.introSegments,
    this.isSeekable = true,
    this.hasNextEpisode = false,
    required this.onScrubChanged,
    required this.onScrubEnd,
    required this.onTapSpeed,
    this.onTapEpisodes,
    required this.onTapAudioSubtitles,
    this.onTapNextEpisode,
  });

  final String itemType;
  final double positionSeconds;
  final double durationSeconds;
  final double playbackSpeed;
  final MediaSegments introSegments;
  final bool isSeekable;
  final bool hasNextEpisode;
  final ValueChanged<double>? onScrubChanged;
  final ValueChanged<double>? onScrubEnd;
  final VoidCallback onTapSpeed;
  final VoidCallback? onTapEpisodes;
  final VoidCallback onTapAudioSubtitles;
  final VoidCallback? onTapNextEpisode;

  static String formatSpeedLabel(double speed) {
    if (speed == speed.roundToDouble()) {
      return 'Speed (${speed.toInt()}x)';
    }
    // Remove trailing zero if any (e.g. 1.50 -> 1.5, 1.25 -> 1.25)
    final s = speed
        .toStringAsFixed(2)
        .replaceAll(RegExp(r'0+$'), '')
        .replaceAll(RegExp(r'\.$'), '');
    return 'Speed (${s}x)';
  }

  static String formatDurationHms(double seconds) {
    final total = seconds.isFinite && seconds > 0 ? seconds.round() : 0;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$m:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final cutout = math.max(mq.padding.left, mq.padding.right);
    final bottomInset = mq.padding.bottom;
    final max = durationSeconds > 0 ? durationSeconds : 1.0;
    final pos = positionSeconds.clamp(0.0, max);
    final remaining = (durationSeconds - pos).clamp(0.0, durationSeconds);
    final isTvSeries = itemType == 'tv';

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        padding: EdgeInsets.fromLTRB(
          16 + cutout,
          20,
          16 + cutout,
          10 + bottomInset,
        ),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              Color(0xD9000000),
              Color(0x66000000),
              Colors.transparent,
            ],
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Scrubber row: thin white rail, glowing red circular knob, duration on right
            Row(
              children: [
                Expanded(
                  child: SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 2.5,
                      activeTrackColor: const Color(0xFFE50914),
                      inactiveTrackColor: Colors.white,
                      disabledActiveTrackColor: const Color(0xFFE50914),
                      disabledInactiveTrackColor: Colors.white70,
                      thumbColor: const Color(0xFFE50914),
                      overlayColor: const Color(0x38E50914),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 16,
                      ),
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 8,
                        disabledThumbRadius: 8,
                      ),
                      trackShape: SegmentedSliderTrackShape(
                        segments: introSegments,
                        durationMs: (durationSeconds * 1000).round(),
                      ),
                    ),
                    child: Slider(
                      value: pos,
                      max: max,
                      onChanged: isSeekable ? onScrubChanged : null,
                      onChangeEnd: isSeekable ? onScrubEnd : null,
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Text(
                  formatDurationHms(
                    remaining > 0 ? remaining : durationSeconds,
                  ),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            // Bottom action buttons row
            LayoutBuilder(
              builder: (context, constraints) => FittedBox(
                fit: BoxFit.scaleDown,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minWidth: constraints.maxWidth),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _PlayerActionButton(
                        icon: Icons.speed_outlined,
                        label: formatSpeedLabel(playbackSpeed),
                        onTap: onTapSpeed,
                      ),
                      if (isTvSeries && onTapEpisodes != null)
                        _PlayerActionButton(
                          icon: Icons.filter_none_outlined,
                          label: 'Episodes',
                          onTap: onTapEpisodes!,
                        ),
                      _PlayerActionButton(
                        icon: Icons.speaker_notes_outlined,
                        label: 'Audio & Subtitles',
                        onTap: onTapAudioSubtitles,
                      ),
                      if (isTvSeries &&
                          hasNextEpisode &&
                          onTapNextEpisode != null)
                        _PlayerActionButton(
                          icon: Icons.skip_next_outlined,
                          label: 'Next Ep.',
                          onTap: onTapNextEpisode!,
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

class _PlayerActionButton extends StatelessWidget {
  const _PlayerActionButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                color: Colors.white,
                size: 20,
              ),
              const SizedBox(width: 8),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
