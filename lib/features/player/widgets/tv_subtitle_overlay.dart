import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Renders parsed SRT/VTT subtitles directly above the video surface via a
/// [RepaintBoundary] and [ValueListenableBuilder], avoiding full-tree rebuilds
/// and GPU blur passes while keeping ExoPlayer's hardware pipeline untouched.
///
/// Styling mirrors the embed player: font size is viewport-relative
/// (`clamp(15px, 2.1vw, 26px)`) multiplied by the user's S/M/L [scale], line
/// height 1.35, and the dark backing box only when [background] is on (the
/// text shadow remains either way, like the embed's no-bg shadows).
class TvSubtitleOverlay extends StatelessWidget {
  const TvSubtitleOverlay({
    super.key,
    required this.textListenable,
    this.osdVisible = false,
    this.scale = 1,
    this.background = true,
  });

  final ValueListenable<String> textListenable;
  final bool osdVisible;

  /// User size multiplier (0.8 / 1.0 / 1.25), persisted in subtitle prefs.
  final double scale;

  /// Whether the dark backing box is drawn behind the text.
  final bool background;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final fontSize = (width * 0.021).clamp(15.0, 26.0) * scale;
    return Positioned.fill(
      child: IgnorePointer(
        child: RepaintBoundary(
          child: ValueListenableBuilder<String>(
            valueListenable: textListenable,
            builder: (context, text, _) {
              if (text.isEmpty) return const SizedBox.shrink();
              return Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    64,
                    0,
                    64,
                    osdVisible ? 140 : 42,
                  ),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: background
                          ? Colors.black.withValues(alpha: 0.66)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      text,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: fontSize,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                        shadows: const [
                          Shadow(
                            color: Colors.black,
                            offset: Offset(0, 1),
                            blurRadius: 3,
                          ),
                          Shadow(
                            color: Colors.black,
                            offset: Offset(1.5, 1.5),
                            blurRadius: 0,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
