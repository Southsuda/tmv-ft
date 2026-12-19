/// The resolver's wire format, pinned as golden strings.
///
/// These are the exact values verified live against `st.111477.xyz` on
/// 2026-09. They are worth pinning because the contract is undocumented and the
/// failure mode is silent: the service *ignores* config options it does not
/// recognise rather than erroring, so a malformed path degrades to "returns
/// results, just not the ones I asked for". A golden test is the only place
/// that gets caught.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/debrid/resolver_client.dart';
import 'package:tmovies_flutter/core/debrid/source_config.dart';

void main() {
  group('ResolverConfigString.build', () {
    test('host, sort and limit compose in the documented order', () {
      expect(
        ResolverConfigString(
          host: 'https://a.111477.xyz',
          sort: ResolverSort.fileAsc,
          limit: 8,
        ).build(),
        'https://a.111477.xyz/::sort=file-asc::limit=8',
      );
    });

    test('a missing trailing slash on the host is added, not doubled', () {
      expect(
        ResolverConfigString(
          host: 'https://a.111477.xyz/',
          sort: ResolverSort.fileDesc,
          limit: 8,
        ).build(),
        'https://a.111477.xyz/::sort=file-desc::limit=8',
      );
    });

    test('sort=none omits the option entirely', () {
      expect(
        ResolverConfigString(
          host: 'https://a.111477.xyz',
          sort: ResolverSort.none,
          limit: 8,
        ).build(),
        'https://a.111477.xyz/::limit=8',
      );
    });

    test('limit 3 is omitted because it is the service default', () {
      expect(
        ResolverConfigString(
          host: 'https://a.111477.xyz',
          sort: ResolverSort.fileAsc,
          limit: 3,
        ).build(),
        'https://a.111477.xyz/::sort=file-asc',
      );
    });
  });

  group('ResolverConfigString.encode — golden base64url', () {
    test('file-asc limit=8', () {
      expect(
        ResolverConfigString(
          host: 'https://a.111477.xyz',
          sort: ResolverSort.fileAsc,
          limit: 8,
        ).encode(),
        'aHR0cHM6Ly9hLjExMTQ3Ny54eXovOjpzb3J0PWZpbGUtYXNjOjpsaW1pdD04',
      );
    });

    test('file-asc at the default limit', () {
      expect(
        ResolverConfigString(
          host: 'https://a.111477.xyz',
          sort: ResolverSort.fileAsc,
          limit: 3,
        ).encode(),
        'aHR0cHM6Ly9hLjExMTQ3Ny54eXovOjpzb3J0PWZpbGUtYXNj',
      );
    });

    test('seed-desc limit=8', () {
      expect(
        ResolverConfigString(
          host: 'https://a.111477.xyz',
          sort: ResolverSort.seedDesc,
          limit: 8,
        ).encode(),
        'aHR0cHM6Ly9hLjExMTQ3Ny54eXovOjpzb3J0PXNlZWQtZGVzYzo6bGltaXQ9OA',
      );
    });

    test('is URL-safe: no +, / or = padding', () {
      for (final sort in ResolverSort.values) {
        final encoded = ResolverConfigString(
          host: 'https://a.111477.xyz',
          sort: sort,
          limit: 8,
        ).encode();
        expect(encoded, isNot(contains('+')));
        expect(encoded, isNot(contains('/')));
        expect(encoded, isNot(contains('=')));
      }
    });
  });

  group('buildPath', () {
    test('movies take /stream/movie/tmdb:<id>.json', () {
      expect(
        ResolverClient.buildPath(itemType: 'movie', tmdbId: 278),
        'stream/movie/tmdb:278.json',
      );
    });

    test('tv takes /stream/series/tmdb:<id>:<s>:<e>.json', () {
      expect(
        ResolverClient.buildPath(
            itemType: 'tv', tmdbId: 1396, season: 2, episode: 9),
        'stream/series/tmdb:1396:2:9.json',
      );
    });

    test('"series" is accepted as a synonym for "tv"', () {
      expect(
        ResolverClient.buildPath(itemType: 'series', tmdbId: 1396),
        ResolverClient.buildPath(itemType: 'tv', tmdbId: 1396),
      );
    });

    test('omitted season/episode default to 1', () {
      expect(
        ResolverClient.buildPath(itemType: 'tv', tmdbId: 1396),
        'stream/series/tmdb:1396:1:1.json',
      );
    });
  });

  group('buildUri', () {
    test('assembles base + /config/<b64> + path, and trims a trailing slash',
        () {
      final uri = ResolverClient().buildUri(
        SourceConfig.defaults,
        ResolverClient.buildPath(itemType: 'movie', tmdbId: 278),
      );
      expect(
        uri.toString(),
        'https://st.111477.xyz/config/'
        'aHR0cHM6Ly9hLjExMTQ3Ny54eXovOjpzb3J0PWZpbGUtYXNjOjpsaW1pdD04/'
        'stream/movie/tmdb:278.json',
      );
    });

    test('honours an overridden resolver base URL', () {
      final config = SourceConfig.defaults.copyWith(
        resolverBaseUrl: 'https://resolver.example/',
      );
      final uri = ResolverClient().buildUri(config, 'stream/movie/tmdb:1.json');
      expect(uri.toString(), startsWith('https://resolver.example/config/'));
    });
  });

  group('ResolverSort.parse', () {
    test('accepts the four documented values', () {
      expect(ResolverSort.parse('file-asc'), ResolverSort.fileAsc);
      expect(ResolverSort.parse('file-desc'), ResolverSort.fileDesc);
      expect(ResolverSort.parse('seed-desc'), ResolverSort.seedDesc);
      expect(ResolverSort.parse('none'), ResolverSort.none);
    });

    test('is case- and whitespace-insensitive', () {
      expect(ResolverSort.parse('  FILE-ASC '), ResolverSort.fileAsc);
    });

    test('an unknown value degrades to file-asc rather than passing through',
        () {
      // The service would silently ignore a bad value, so the safest thing we
      // can do is never send one.
      expect(ResolverSort.parse('bogus'), ResolverSort.fileAsc);
      expect(ResolverSort.parse(null), ResolverSort.fileAsc);
    });
  });
}
