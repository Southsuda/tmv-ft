/// Remote-config parsing for the debrid resolver.
///
/// The governing requirement: **a bad config write must never brick playback.**
/// Every field therefore falls back to its own default independently, and the
/// URL fields are validated hard enough that a hostile or fat-fingered value
/// cannot smuggle `user:pass@` into a URL that later carries portal content.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/debrid/source_config.dart';

SourceConfig parse(Map<String, Object?> raw) =>
    SourceConfig.fromRemote(raw);

void main() {
  group('defaults', () {
    test('the shipped defaults are the verified-good values', () {
      const d = SourceConfig.defaults;
      expect(d.resolverBaseUrl, 'https://st.111477.xyz');
      expect(d.configHost, 'https://a.111477.xyz');
      expect(d.sort, ResolverSort.fileAsc);
      expect(d.maxSizeGb, 12);
      expect(d.maxHeight, 1080);
      expect(d.minIntervalMs, 1500);
      expect(d.cacheTtlMinutes, 10);
      expect(d.loadedFromRemote, isFalse);
    });
  });

  group('valid documents', () {
    test('every field is applied', () {
      final c = parse({
        'resolverBaseUrl': 'https://alt.example',
        'configHost': 'https://pool.example',
        'sort': 'seed-desc',
        'limit': 12,
        'maxSizeGb': 20,
        'maxHeight': 2160,
        'minIntervalMs': 2000,
        'cacheTtlMinutes': 30,
      });
      expect(c.resolverBaseUrl, 'https://alt.example');
      expect(c.configHost, 'https://pool.example');
      expect(c.sort, ResolverSort.seedDesc);
      expect(c.limit, 12);
      expect(c.maxSizeGb, 20);
      expect(c.maxHeight, 2160);
      expect(c.minIntervalMs, 2000);
      expect(c.cacheTtlMinutes, 30);
      expect(c.loadedFromRemote, isTrue);
    });

    test('numbers arriving as strings are accepted', () {
      final c = parse({'limit': '15', 'maxHeight': '1440'});
      expect(c.limit, 15);
      expect(c.maxHeight, 1440);
    });
  });

  group('hostile and malformed values', () {
    test('a non-http scheme is rejected', () {
      final c = parse({'resolverBaseUrl': 'file:///etc/passwd'});
      expect(c.resolverBaseUrl, SourceConfig.defaults.resolverBaseUrl);
    });

    test('an embedded credential is rejected', () {
      final c = parse({'configHost': 'https://user:pass@evil.example'});
      expect(c.configHost, SourceConfig.defaults.configHost);
    });

    test('a schemeless value is rejected', () {
      final c = parse({'resolverBaseUrl': 'st.111477.xyz'});
      expect(c.resolverBaseUrl, SourceConfig.defaults.resolverBaseUrl);
    });

    test('out-of-range numbers are clamped, not rejected', () {
      final c = parse({
        'limit': 9999,
        'maxSizeGb': 100000,
        'maxHeight': 99999,
        'minIntervalMs': 1,
        'cacheTtlMinutes': 100000,
      });
      expect(c.limit, 25);
      expect(c.maxSizeGb, 200);
      expect(c.maxHeight, 4320);
      expect(c.minIntervalMs, 250);
      expect(c.cacheTtlMinutes, 1440);
    });

    test('a non-numeric value falls back to the default', () {
      final c = parse({'limit': 'lots', 'maxHeight': 'ultra'});
      expect(c.limit, SourceConfig.defaults.limit);
      expect(c.maxHeight, SourceConfig.defaults.maxHeight);
    });

    test('an unknown sort degrades to file-asc', () {
      expect(parse({'sort': 'by-vibes'}).sort, ResolverSort.fileAsc);
    });

    test('one bad field does not discard the good ones', () {
      final c = parse({
        'resolverBaseUrl': 'not a url',
        'limit': 6,
        'maxSizeGb': 4,
      });
      expect(c.resolverBaseUrl, SourceConfig.defaults.resolverBaseUrl);
      expect(c.limit, 6);
      expect(c.maxSizeGb, 4);
    });

    test('an empty document is all defaults but still marked remote', () {
      final c = parse({});
      expect(c.limit, SourceConfig.defaults.limit);
      expect(c.maxSizeGb, SourceConfig.defaults.maxSizeGb);
      expect(c.loadedFromRemote, isTrue);
    });
  });

  group('withUserOverrides', () {
    test('user choices win over the remote document', () {
      final remote = parse({'maxSizeGb': 40, 'maxHeight': 2160, 'sort': 'seed-desc'});
      final merged = remote.withUserOverrides(
        sort: ResolverSort.fileAsc,
        maxSizeGb: 8,
        maxHeight: 1080,
      );
      expect(merged.maxSizeGb, 8);
      expect(merged.maxHeight, 1080);
      expect(merged.sort, ResolverSort.fileAsc);
    });

    test('omitted overrides leave the remote values alone', () {
      final remote = parse({'maxSizeGb': 40, 'configHost': 'https://pool.example'});
      final merged = remote.withUserOverrides();
      expect(merged.maxSizeGb, 40);
      expect(merged.configHost, 'https://pool.example');
    });

    test('the service-critical knobs cannot be overridden from settings', () {
      // Deliberately absent from withUserOverrides: the resolver base URL, the
      // pool host and the spacing are operational, not preferences. Letting a
      // device redirect its own stream requests would be a bad idea.
      final merged =
          SourceConfig.defaults.withUserOverrides(maxSizeGb: 99);
      expect(merged.resolverBaseUrl, SourceConfig.defaults.resolverBaseUrl);
      expect(merged.minIntervalMs, SourceConfig.defaults.minIntervalMs);
    });
  });

  group('derived durations', () {
    test('minInterval and cacheTtl mirror the millisecond/minute fields', () {
      final c = parse({'minIntervalMs': 2500, 'cacheTtlMinutes': 3});
      expect(c.minInterval, const Duration(milliseconds: 2500));
      expect(c.cacheTtl, const Duration(minutes: 3));
    });
  });
}
