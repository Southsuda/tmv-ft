import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/features/details/details_screen.dart';

void main() {
  test('a series with seasons offers Episodes and More Like This', () {
    final tabs = detailSectionTabs(hasEpisodes: true, hasCollection: false);
    expect(tabs, ['Episodes', 'More Like This']);
    expect(showsTabStrip(tabs), isTrue);
  });

  test('a movie with a collection offers Collection and More Like This', () {
    final tabs = detailSectionTabs(hasEpisodes: false, hasCollection: true);
    expect(tabs, ['Collection', 'More Like This']);
    expect(showsTabStrip(tabs), isTrue);
  });

  test('a series with no seasons keeps the More Like This heading', () {
    final tabs = detailSectionTabs(hasEpisodes: false, hasCollection: false);
    expect(tabs, ['More Like This']);
    // Nothing to switch between, so no strip — the heading is drawn as text
    // above the grid instead of the label disappearing entirely.
    expect(showsTabStrip(tabs), isFalse);
    expect(tabs.single, 'More Like This');
  });

  test('More Like This is always present, whatever else exists', () {
    for (final episodes in [true, false]) {
      for (final collection in [true, false]) {
        expect(
          detailSectionTabs(hasEpisodes: episodes, hasCollection: collection),
          contains('More Like This'),
        );
      }
    }
  });

  test('the order is Episodes, Collection, More Like This', () {
    expect(
      detailSectionTabs(hasEpisodes: true, hasCollection: true),
      ['Episodes', 'Collection', 'More Like This'],
    );
  });
}
