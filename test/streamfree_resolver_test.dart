import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/streamfree_resolver.dart';

void main() {
  test('StreamFreeResolver extracts direct HLS from channel embed', () async {
    final resolver = StreamFreeResolver();
    final source = await resolver.extract('https://strmfree.st/embed/football/redzone1080p');
    print('CHANNEL RESOLVED: ${source?.url}');
    expect(source, isNotNull);
    expect(source!.url, contains('.m3u8'));
  });
}
