import 'package:flutter/material.dart';

/// Center transport controls matching the Netflix-style reference UI:
/// - Rewind 10s (`Icons.replay_10_rounded`, white, 46px)
/// - Large central Play/Pause (`Icons.play_arrow_rounded` / `Icons.pause_rounded`, white, 72px)
/// - Forward 10s (`Icons.forward_10_rounded`, white, 46px)
class PlayerCenterTransport extends StatelessWidget {
  const PlayerCenterTransport({
    super.key,
    required this.playing,
    required this.onRewind,
    required this.onTogglePlay,
    required this.onForward,
  });

  final bool playing;
  final VoidCallback onRewind;
  final VoidCallback onTogglePlay;
  final VoidCallback onForward;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            onPressed: onRewind,
            iconSize: 46,
            padding: const EdgeInsets.all(12),
            icon: const Icon(
              Icons.replay_10_rounded,
              color: Colors.white,
              shadows: [
                Shadow(color: Colors.black54, blurRadius: 12),
              ],
            ),
            tooltip: 'Rewind 10 seconds',
          ),
          const SizedBox(width: 72),
          IconButton(
            onPressed: onTogglePlay,
            iconSize: 74,
            padding: const EdgeInsets.all(12),
            icon: Icon(
              playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: Colors.white,
              shadows: const [
                Shadow(color: Colors.black54, blurRadius: 14),
              ],
            ),
            tooltip: playing ? 'Pause' : 'Play',
          ),
          const SizedBox(width: 72),
          IconButton(
            onPressed: onForward,
            iconSize: 46,
            padding: const EdgeInsets.all(12),
            icon: const Icon(
              Icons.forward_10_rounded,
              color: Colors.white,
              shadows: [
                Shadow(color: Colors.black54, blurRadius: 12),
              ],
            ),
            tooltip: 'Forward 10 seconds',
          ),
        ],
      ),
    );
  }
}
