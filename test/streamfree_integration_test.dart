import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/sports_service.dart';

void main() {
  test('SportsService resolves StreamFree links to a playable embed', () async {
    final service = SportsService();
    final sources = await service.resolveStreamedLinks('strmfree.st|redzone');
    print('RESOLVED SOURCES COUNT: ${sources.length}');
    for (final s in sources) {
      print('  - ${s.name}: ${s.url}');
    }
    expect(sources, isNotEmpty);
    // The `.m3u8` is a decoy now: the playlist answers 200 but every segment is
    // a PNG, and the real media sits behind signed JS endpoints that reject
    // non-browser clients (handoff §0.27). The embed is the playable output.
    expect(sources.first.url, contains('strmfree'));
    expect(sources.first.url, isNot(contains('.m3u8')));
  });
}
