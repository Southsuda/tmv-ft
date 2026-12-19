/// M3U / HLS playlist parsing.
///
/// Standard `#EXTINF` handling with the attributes IPTV lists actually use.
/// Kept pure and synchronous — a playlist is text, and being able to test the
/// parser against a fixture is worth more than any cleverness here.
library;

import '../../models/iptv/m3u_models.dart';

class M3uParser {
  const M3uParser._();

  static final RegExp _extinf =
      RegExp(r'^#EXTINF:(?:-1\s+)?(-?\d+)\s*(.*)$', caseSensitive: false);

  /// `key="value"` or bare `key=value` up to the next comma.
  static final RegExp _attribute =
      RegExp(r'([A-Za-z0-9_-]+)\s*=\s*"([^"]*)"|([A-Za-z0-9_-]+)\s*=\s*([^,\s]+)');

  static final RegExp _groupAttribute =
      RegExp(r'group-title\s*=\s*"([^"]*)"', caseSensitive: false);

  /// Channels grouped by `group-title`, ready for a grouped list view.
  static Map<String, List<M3uChannel>> groupByCategory(
      List<M3uChannel> channels) {
    final out = <String, List<M3uChannel>>{};
    for (final c in channels) {
      final key = c.group.isEmpty ? 'Uncategorised' : c.group;
      out.putIfAbsent(key, () => []).add(c);
    }
    return out;
  }

  /// Parse a playlist body. Malformed entries are skipped rather than fatal — a
  /// real playlist from a real provider is routinely 2 % malformed.
  static List<M3uChannel> parse(String body) {
    final out = <M3uChannel>[];
    // A single line can carry both metadata and URL separated by a comma.
    final records = body.split(RegExp(r'\r?\n'));

    String pendingName = '';
    String pendingLogo = '';
    String pendingGroup = '';
    String pendingTvgId = '';
    String pendingTvgName = '';

    for (final raw in records) {
      final line = raw.trim();
      if (line.isEmpty) continue;

      if (line.toUpperCase().startsWith('#EXTM3U')) continue;
      if (line.toUpperCase().startsWith('#EXTVLCOPT') ||
          line.toUpperCase().startsWith('#EXTVLC')) {
        continue;
      }

      if (line.toUpperCase().startsWith('#EXTINF')) {
        // A new EXTINF supersedes any pending entry that never got its URL.
        final m = _extinf.firstMatch(line);
        final attrs = m?.group(2) ?? '';
        pendingName = _titleOf(attrs);
        pendingTvgName = _attr(attrs, 'tvg-name') ?? '';
        pendingTvgId = _attr(attrs, 'tvg-id') ?? '';
        pendingLogo = _attr(attrs, 'tvg-logo') ?? _attr(attrs, 'logo') ?? '';
        pendingGroup = _groupAttribute.firstMatch(attrs)?.group(1) ?? '';
        continue;
      }

      if (line.startsWith('#')) continue;

      // A bare URL completes the pending EXTINF.
      out.add(M3uChannel(
        name: pendingName.isEmpty ? pendingTvgName : pendingName,
        url: line,
        group: pendingGroup,
        logo: pendingLogo,
        tvgId: pendingTvgId,
        tvgName: pendingTvgName,
      ));
      pendingName = '';
      pendingLogo = '';
      pendingGroup = '';
      pendingTvgId = '';
      pendingTvgName = '';
    }

    // Drop entries with no URL: they cannot be played.
    return out.where((c) => c.url.isNotEmpty).toList();
  }

  /// The display name is whatever follows the first comma that is *not* inside
  /// quotes.
  ///
  /// Not the last comma: channel names legitimately contain commas
  /// (`"Channel, With Comma"`), and splitting on the last one truncates them.
  static String _titleOf(String attrs) {
    var inQuotes = false;
    for (var i = 0; i < attrs.length; i++) {
      final ch = attrs[i];
      if (ch == '"') {
        inQuotes = !inQuotes;
      } else if (ch == ',' && !inQuotes) {
        return attrs.substring(i + 1).trim();
      }
    }
    return attrs.trim();
  }

  static String? _attr(String attrs, String key) {
    for (final m in _attribute.allMatches(attrs)) {
      final name = (m.group(1) ?? m.group(3) ?? '').toLowerCase();
      if (name == key.toLowerCase()) {
        return m.group(2) ?? m.group(4);
      }
    }
    return null;
  }
}