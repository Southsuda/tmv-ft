import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/rivestream_scraper.dart';

void main() {
  test('rive secret key matches the gateway-accepted value', () {
    // Verified live: the gateway answers `{"data":null}` (key accepted) for
    // this value and `Invalid secret key` for anything else.
    expect(riveSecretKey('75612'), 'LTYyNTlkNzEy');
    expect(riveSecretKey(null), 'rive');
  });
}
