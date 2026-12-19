import 'dart:math' as math;
import 'package:flutter/material.dart';

import '../../../app/theme.dart';

/// Top bar for the landscape video player, matching the Netflix-style reference:
/// - Left: clean white back arrow (`←`)
/// - Center: `S1:E1 "Pilot"` for TV series, or Movie Title for movies
/// - Right: optional Cast button next to outline padlock toggle (`🔓` / `🔒`)
class PlayerTopBar extends StatelessWidget {
  const PlayerTopBar({
    super.key,
    required this.itemType,
    required this.title,
    this.season = 1,
    this.episode = 1,
    this.episodeTitle,
    required this.locked,
    required this.onBack,
    required this.onToggleLock,
    this.onTapCast,
    this.castConnected = false,
    this.trailingExtras,
  });

  final String itemType;
  final String title;
  final int season;
  final int episode;
  final String? episodeTitle;
  final bool locked;
  final VoidCallback onBack;
  final VoidCallback onToggleLock;
  final VoidCallback? onTapCast;
  final bool castConnected;
  final List<Widget>? trailingExtras;

  static String formatTitle({
    required String itemType,
    required String title,
    required int season,
    required int episode,
    String? episodeTitle,
  }) {
    if (itemType == 'tv') {
      final epName = (episodeTitle ?? '').trim();
      if (epName.isNotEmpty) {
        return 'S$season:E$episode "$epName"';
      }
      if (title.trim().isNotEmpty) {
        return '$title · S$season:E$episode';
      }
      return 'S$season:E$episode';
    }
    return title.trim();
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final cutout = math.max(mq.padding.left, mq.padding.right);
    final topInset = mq.padding.top;
    final displayTitle = formatTitle(
      itemType: itemType,
      title: title,
      season: season,
      episode: episode,
      episodeTitle: episodeTitle,
    );

    return Positioned(
      top: 10 + topInset,
      left: 16 + cutout,
      right: 16 + cutout,
      child: SizedBox(
        height: 44,
        child: Stack(
          alignment: Alignment.center,
          children: [
            // Centered title
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 64),
              child: Text(
                displayTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.2,
                  shadows: [
                    Shadow(
                      color: Colors.black87,
                      blurRadius: 8,
                    ),
                  ],
                ),
              ),
            ),

            // Left back arrow & Right lock toggle
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                IconButton(
                  onPressed: onBack,
                  icon: const Icon(
                    Icons.arrow_back,
                    color: Colors.white,
                    size: 26,
                  ),
                  tooltip: 'Back',
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (trailingExtras != null) ...trailingExtras!,
                    if (onTapCast != null)
                      IconButton(
                        onPressed: onTapCast,
                        icon: Icon(
                          castConnected ? Icons.cast_connected : Icons.cast,
                          color: castConnected ? kPrimaryAccent : Colors.white,
                          size: 23,
                        ),
                        tooltip: castConnected ? 'Casting' : 'Cast to device',
                      ),
                    IconButton(
                      onPressed: onToggleLock,
                      icon: Icon(
                        locked ? Icons.lock_outline : Icons.lock_open_outlined,
                        color: Colors.white,
                        size: 24,
                      ),
                      tooltip: locked ? 'Unlock screen' : 'Lock screen',
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Full-screen shield shown when the player is locked. Eats all touches except
/// the top-right unlock button.
class PlayerLockShield extends StatelessWidget {
  const PlayerLockShield({
    super.key,
    required this.onUnlock,
  });

  final VoidCallback onUnlock;

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final cutout = math.max(mq.padding.left, mq.padding.right);
    final topInset = mq.padding.top;
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: Stack(
          children: [
            Positioned(
              top: 10 + topInset,
              right: 16 + cutout,
              child: IconButton(
                onPressed: onUnlock,
                icon: const Icon(
                  Icons.lock_outline,
                  color: Colors.white,
                  size: 26,
                ),
                tooltip: 'Unlock screen',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
