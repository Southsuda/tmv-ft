import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../models/sports/sports_models.dart';

/// Feed picker for the sports tab.
///
/// Public so it can be widget-tested.
///
/// Layout note (cost an hour on device): a `Flexible`/`shrinkWrap` list inside a
/// `mainAxisSize.min` column, and a bare `ConstrainedBox`/`SizedBox`, both opened
/// as a *blank* sheet on the OnePlus even though the same widget passed its
/// widget test. The pattern that renders here is the one
/// `source_picker_sheet.dart` already uses:
/// `DraggableScrollableSheet(expand: false)` + `Column` + `Expanded(ListView)`.
class StreamSheet extends StatelessWidget {
  const StreamSheet({
    super.key,
    required this.title,
    required this.streams,
    required this.onPick,
  });

  final String title;
  final List<SportStreamSource> streams;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext context) {
    // The header counts the feeds on offer; a probe failure never hides a
    // row (it is greyed with its reason instead), so both numbers agree.
    final playable = streams.length;
    // Tall enough for the feeds, never more than 85% of the screen.
    final wanted = (0.18 + streams.length * 0.085).clamp(0.28, 0.85).toDouble();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: wanted,
      minChildSize: 0.25,
      maxChildSize: 0.92,
      builder: (context, controller) => Column(
        children: [
          const SizedBox(height: 8),
          Container(
            width: 36,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: Row(
              children: [
                const Text(
                  'Select Stream',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    playable == streams.length
                        ? '${streams.length} feeds'
                        : '$playable of ${streams.length} answering',
                    style: const TextStyle(color: kTextMuted, fontSize: 12),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                title,
                style: const TextStyle(color: kTextMuted, fontSize: 12),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          const SizedBox(height: 6),
          const Divider(color: Colors.white12, height: 1),
          Expanded(
            child: streams.isEmpty
                ? const Center(
                    child: Text(
                      'No feeds for this match yet.',
                      style: TextStyle(color: kTextMuted),
                    ),
                  )
                : ListView.separated(
                    controller: controller,
                    padding: const EdgeInsets.fromLTRB(4, 4, 4, 24),
                    itemCount: streams.length,
                    separatorBuilder: (_, _) =>
                        const Divider(color: Colors.white10, height: 1),
                    itemBuilder: (_, i) => _row(i),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _row(int i) {
    final s = streams[i];
    final enabled = s.url.isNotEmpty;
    final relay = isRelayFeed(s.url);
    final note = [
      if (s.language != null) s.language!,
      // Relay feeds are plain HLS: no web player, no ads from RB's page.
      if (relay) 'HLS relay',
      // The real probe reason (a hedy feed needing RB's web player is no
      // longer offered, so nothing here is explained away as that route).
      if (s.note != null) s.note!,
    ].join(' · ');

    return ListTile(
      enabled: enabled,
      leading: Icon(
        enabled ? Icons.play_circle_outline : Icons.link_off,
        color: enabled ? kPrimaryAccent : kTextMuted,
      ),
      title: Text(
        s.name,
        style: TextStyle(
          fontWeight: FontWeight.w600,
          color: enabled ? null : kTextMuted,
        ),
      ),
      subtitle: note.isEmpty
          ? null
          : Text(note, style: const TextStyle(color: kTextMuted, fontSize: 12)),
      trailing: const Icon(
        Icons.chevron_right,
        size: 18,
        color: kTextMuted,
      ),
      onTap: enabled ? () => onPick(i) : null,
    );
  }
}

