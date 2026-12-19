/// Does the app's own HTTP stack get a direct HLS URL out of StreamFree, or is
/// the CDN only answering browsers?
///
/// `flutter test test/live_streamfree_resolver_test.dart --dart-define=LIVE_SF=true`
library;

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/streamfree_resolver.dart';

void main() {
  test('streamfree direct hls', () async {
    const enabled = bool.fromEnvironment('LIVE_SF');
    if (!enabled) {
      // ignore: avoid_print
      print('skipped');
      return;
    }
    const embed = String.fromEnvironment(
      'SF_EMBED',
      defaultValue: 'https://strmfree.st/embed/soccer/villarreal-vs-barcelona1080p',
    );
    final resolved = await StreamFreeResolver().extract(embed);
    // ignore: avoid_print
    print('resolved: ${resolved?.url}');
    if (resolved != null) {
      final res = await Dio().get<String>(
        resolved.url,
        options: Options(
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
          headers: resolved.headers,
        ),
      );
      // ignore: avoid_print
      print('m3u8 status=${res.statusCode} head=${(res.data ?? '').substring(0, 60).replaceAll('\n', '|')}');
      expect(res.statusCode, 200);

      // A playlist is not playback: pull the first segment the same way mpv
      // will, through the same headers.
      // ignore: avoid_print
      print('playlist:\n${(res.data ?? '').split('\n').take(12).join('\n')}');
      final line = (res.data ?? '')
          .split('\n')
          .map((l) => l.trim())
          .firstWhere((l) => l.isNotEmpty && !l.startsWith('#'));
      final base = resolved.url.substring(0, resolved.url.lastIndexOf('/') + 1);
      final segUrl = line.startsWith('http') ? line : base + line;
      final seg = await Dio().get<List<int>>(
        segUrl,
        options: Options(
          responseType: ResponseType.bytes,
          validateStatus: (_) => true,
          headers: resolved.headers,
        ),
      );
      final bytes = seg.data ?? const <int>[];
      final head = bytes.take(8).toList();
      // ignore: avoid_print
      print('first segment status=${seg.statusCode} bytes=${bytes.length} '
          'head=$head ts=${bytes.isNotEmpty && bytes.first == 0x47} '
          'png=${head.length > 3 && head[0] == 0x89 && head[1] == 0x50}');
      expect(seg.statusCode, 200);
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
