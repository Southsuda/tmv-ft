/// Shared floating skip overlay + scrubber segment markers for both
/// `DirectPlayerScreen` (libmpv) and `PlayerScreen` (WebView), plus the 10-foot
/// Android TV prompt badge.
library;

import 'package:flutter/material.dart';

import '../../app/tv_theme.dart';
import '../../services/introdb/introdb_models.dart';
import '../../services/introdb/skip_controller.dart';

/// Floating Netflix/Plex-style pill shown on Phone when [decision] is active.
///
/// Remains visible even when the main player transport OSD (`uiVisible`) has
/// auto-hidden, sliding up smoothly when the transport controls appear so it
/// never overlaps the seekbar.
class SkipSegmentOverlay extends StatelessWidget {
  const SkipSegmentOverlay({
    super.key,
    required this.decision,
    required this.uiVisible,
    required this.onSkip,
    required this.onDismiss,
    this.bottomOffsetWhenUiVisible = 96,
    this.bottomOffsetWhenUiHidden = 28,
    this.rightInset = 0,
    this.bottomInset = 0,
  });

  final SkipDecision? decision;
  final bool uiVisible;
  final VoidCallback onSkip;
  final VoidCallback onDismiss;
  final double bottomOffsetWhenUiVisible;
  final double bottomOffsetWhenUiHidden;
  final double rightInset;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final active = decision;
    final bottom = (uiVisible
            ? bottomOffsetWhenUiVisible
            : bottomOffsetWhenUiHidden) +
        bottomInset;

    return AnimatedPositioned(
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      right: 20 + rightInset,
      bottom: bottom,
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        child: active == null || active.kind != SkipActionKind.showPrompt
            ? const SizedBox.shrink()
            : _PhoneSkipPill(
                key: ValueKey(
                  '${active.segment.type.name}:${active.segment.rawStartMs}:${active.advancesToNextEpisode}',
                ),
                label: active.label,
                advancesToNextEpisode: active.advancesToNextEpisode,
                onSkip: onSkip,
                onDismiss: onDismiss,
              ),
      ),
    );
  }
}

class _PhoneSkipPill extends StatelessWidget {
  const _PhoneSkipPill({
    super.key,
    required this.label,
    required this.advancesToNextEpisode,
    required this.onSkip,
    required this.onDismiss,
  });

  final String label;
  final bool advancesToNextEpisode;
  final VoidCallback onSkip;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.94),
      elevation: 6,
      shadowColor: Colors.black54,
      borderRadius: BorderRadius.circular(8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            key: const Key('skip-segment-button'),
            onTap: onSkip,
            borderRadius: const BorderRadius.horizontal(
              left: Radius.circular(8),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    advancesToNextEpisode
                        ? Icons.skip_next_rounded
                        : Icons.fast_forward_rounded,
                    size: 20,
                    color: Colors.black,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    label,
                    style: const TextStyle(
                      color: Colors.black,
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      letterSpacing: 0.2,
                    ),
                  ),
                ],
              ),
            ),
          ),
          Container(
            width: 1,
            height: 22,
            color: Colors.black12,
          ),
          InkWell(
            key: const Key('dismiss-skip-segment-button'),
            onTap: onDismiss,
            borderRadius: const BorderRadius.horizontal(
              right: Radius.circular(8),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              child: Icon(
                Icons.close_rounded,
                size: 16,
                color: Colors.black54,
                semanticLabel: 'Dismiss skip prompt',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 10-foot TV skip prompt shown at bottom-right when the main TV OSD is hidden
/// and a skip segment is active (`Press OK to Skip Intro`).
class TvSkipPromptBanner extends StatelessWidget {
  const TvSkipPromptBanner({
    super.key,
    required this.decision,
    required this.osdVisible,
  });

  final SkipDecision? decision;
  final bool osdVisible;

  @override
  Widget build(BuildContext context) {
    final active = decision;
    if (osdVisible ||
        active == null ||
        active.kind != SkipActionKind.showPrompt) {
      return const SizedBox.shrink();
    }

    return Positioned(
      right: TvDims.overscanH,
      bottom: TvDims.overscanV,
      child: DecoratedBox(
        key: const Key('tv-skip-prompt-banner'),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.95),
          borderRadius: BorderRadius.circular(10),
          boxShadow: const [
            BoxShadow(
              color: Colors.black54,
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                active.advancesToNextEpisode
                    ? Icons.skip_next_rounded
                    : Icons.fast_forward_rounded,
                size: 24,
                color: Colors.black,
              ),
              const SizedBox(width: 10),
              Text(
                active.label,
                style: const TextStyle(
                  color: Colors.black,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: Colors.black87,
                  borderRadius: BorderRadius.circular(5),
                ),
                child: const Text(
                  'OK',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Custom [SliderTrackShape] that paints TheIntroDB segment intervals (`intro`,
/// `recap`, `credits`, `preview`) as subtle highlight ticks along the seekbar.
class SegmentedSliderTrackShape extends RoundedRectSliderTrackShape {
  const SegmentedSliderTrackShape({
    required this.segments,
    required this.durationMs,
  });

  final MediaSegments segments;
  final int durationMs;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: additionalActiveTrackHeight,
    );

    if (durationMs <= 0 || segments.isEmpty) return;

    final trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    if (trackRect.width <= 0) return;

    final paint = Paint()
      ..color = const Color(0xD9FFC107) // Warm amber marker like Plex/SponsorBlock
      ..style = PaintingStyle.fill;

    for (final seg in segments.all) {
      final startMs = seg.effectiveStartMs.clamp(0, durationMs);
      final endMs = (seg.effectiveEndMs(durationMs) ?? durationMs)
          .clamp(startMs, durationMs);
      if (endMs <= startMs) continue;

      final startFrac = startMs / durationMs;
      final endFrac = endMs / durationMs;
      final left = trackRect.left + trackRect.width * startFrac;
      final right = trackRect.left + trackRect.width * endFrac;
      final width = (right - left).clamp(3.0, trackRect.width);

      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(
          left,
          trackRect.top - 0.5,
          width,
          trackRect.height + 1.0,
        ),
        const Radius.circular(1.5),
      );
      context.canvas.drawRRect(rect, paint);
    }
  }
}
