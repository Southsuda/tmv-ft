import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/source_probe.dart';

void main() {
  test('2xx and 3xx count as live', () {
    expect(isLiveStatus(200), isTrue);
    expect(isLiveStatus(206), isTrue);
    expect(isLiveStatus(302), isTrue);
  });

  test('4xx and 5xx count as dead', () {
    // A 403 is the common case: expired token or missing referer.
    expect(isLiveStatus(403), isFalse);
    expect(isLiveStatus(404), isFalse);
    expect(isLiveStatus(410), isFalse);
    expect(isLiveStatus(500), isFalse);
    expect(isLiveStatus(0), isFalse);
  });
}
