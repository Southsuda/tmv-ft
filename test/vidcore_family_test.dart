import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/vidcore_family.dart';

void main() {
  group('extractVidcoreToken', () {
    test('finds the en token in page html', () {
      expect(
        extractVidcoreToken(r'window.x = {\"en\":\"abc123\"};'),
        'abc123',
      );
    });

    test('finds the token spelling too', () {
      expect(
        extractVidcoreToken(r'{\"token\":\"zz9\"}'),
        'zz9',
      );
    });

    test('no token is empty, not an error', () {
      expect(extractVidcoreToken('<html>nope</html>'), isEmpty);
    });
  });

  group('scraper identities', () {
    test('vidup and vidcore register distinct ids', () {
      expect(VidupScraper().id, 'vidup');
      expect(VidcoreScraper().id, 'vidcore');
    });
  });
}
