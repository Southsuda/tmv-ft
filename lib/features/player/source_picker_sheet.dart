/// The ranked candidate list for the `Auto` source — what the user sees when
/// they tap the source button, or what `Auto` picked for itself.
///
/// Two jobs:
///   1. let the user override [RankedCandidate] ranking (Auto is a *default*, not
///      a cage — the 1080p/12 GB gates are policy, not law);
///   2. be honest about what was rejected and why, because the size gate
///      silently hides the best-looking release more often than people expect.
///
/// Badges are derived from the release name, not from the resolver — the
/// resolver only returns `{title, url}` with a `[tag size]` suffix, so
/// "4K / HDR / HEVC" all comes from `core/debrid/release_info.dart`.
library;

import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../core/debrid/release_info.dart';

/// Show the sheet. Returns the picked candidate, or null when dismissed.
Future<RankedCandidate?> showSourcePickerSheet(
  BuildContext context, {
  required List<RankedCandidate> candidates,
  String? currentUrl,
  String? releaseFilter,
}) {
  return showModalBottomSheet<RankedCandidate>(
    context: context,
    isScrollControlled: true,
    backgroundColor: kBackgroundCard,
    builder: (_) => _SourcePickerSheet(
      candidates: candidates,
      currentUrl: currentUrl,
      releaseFilter: releaseFilter,
    ),
  );
}

class _SourcePickerSheet extends StatelessWidget {
  const _SourcePickerSheet({
    required this.candidates,
    this.currentUrl,
    this.releaseFilter,
  });

  final List<RankedCandidate> candidates;
  final String? currentUrl;

  /// Debug affordance (`--dart-define=DIRECT_RELEASE_FILTER=`): narrows the list
  /// to titles containing this substring, so a verification run can pin one
  /// specific release instead of whatever the resolver returns first.
  final String? releaseFilter;

  @override
  Widget build(BuildContext context) {
    var visible = candidates;
    final filter = releaseFilter?.trim();
    if (filter != null && filter.isNotEmpty) {
      visible = visible
          .where((c) => c.stream.title.toLowerCase().contains(filter.toLowerCase()))
          .toList();
    }

    final playable = visible.where((c) => !c.isRejected).toList();
    final rejected = visible.where((c) => c.isRejected).toList();

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.6,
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
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Row(
              children: [
                const Text('Auto',
                    style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 15)),
                const SizedBox(width: 8),
                Text('${playable.length} playable',
                    style: const TextStyle(color: kTextMuted, fontSize: 12)),
                const Spacer(),
                if (filter != null && filter.isNotEmpty)
                  Text('filter: $filter',
                      style: const TextStyle(color: kPrimaryAccent, fontSize: 11)),
              ],
            ),
          ),
          Expanded(
            child: visible.isEmpty
                ? const Center(
                    child: Text('No matching releases.',
                        style: TextStyle(color: kTextMuted)))
                : ListView(
                    controller: controller,
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                    children: [
                      for (final c in playable) _row(context, c, isCurrent: c.stream.url == currentUrl),
                      if (rejected.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.fromLTRB(4, 18, 4, 8),
                          child: Text(
                            'Rejected by your limits',
                            style: TextStyle(color: kTextMuted, fontSize: 12),
                          ),
                        ),
                        for (final c in rejected)
                          _row(context, c, isCurrent: false),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _row(BuildContext context, RankedCandidate c, {required bool isCurrent}) {
    final info = c.info;
    final dimmed = c.isRejected;

    return Opacity(
      opacity: dimmed ? 0.45 : 1,
      child: ListTile(
        dense: true,
        contentPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        leading: Icon(
          isCurrent ? Icons.play_circle : Icons.play_circle_outline,
          color: isCurrent ? kPrimaryAccent : Colors.white38,
        ),
        title: Text(
          info.height != null ? '${info.height}p' : 'source',
          style: const TextStyle(color: Colors.white, fontSize: 13),
        ),
        subtitle: Text(
          c.stream.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: kTextMuted, fontSize: 11),
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                if (info.height != null)
                  _badge('${info.height}p', kPrimaryAccent),
                if (info.hdr) _badge('HDR', kPrimaryAccent),
                if (info.dolbyVision) _badge('DV', kPrimaryAccent),
                if (info.codec != null) _badge(info.codec!.toUpperCase(), Colors.white54),
                if (info.remux) _badge('REMUX', Colors.orangeAccent),
              ],
            ),
            const SizedBox(height: 3),
            Text(
              dimmed
                  ? c.rejectReason!
                  : (info.sizeMb != null
                      ? '${info.sizeGb.toStringAsFixed(1)} GB'
                      : 'size unknown'),
              style: TextStyle(
                fontSize: 10,
                color: dimmed ? Colors.orangeAccent : Colors.white38,
              ),
            ),
          ],
        ),
        // A rejected row is shown for transparency but is not selectable: it
        // failed a gate the user set, and silently playing it anyway would make
        // the limits a lie.
        onTap: dimmed
            ? null
            : () => Navigator.of(context).pop(c),
      ),
    );
  }

  Widget _badge(String label, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.16),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Text(label,
            style: TextStyle(color: color, fontSize: 9, fontWeight: FontWeight.w600)),
      );
}
