/// Cloud Vault CSV parsing.
///
/// The two things worth pinning are the quote-aware split (the expiry column
/// contains `, 15:54` inside quotes, so a naive `split(',')` shifts every later
/// field) and host-level dedupe (verified on the live file: 8,773 rows over 1,600
/// hosts, with `configuration.tn` and a bare IP resolving to the same address).
///
/// Fixtures below are real rows taken from the live database.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/models/iptv/iptv_models.dart';
import 'package:tmovies_flutter/services/iptv/cloud_vault.dart';
import 'package:tmovies_flutter/services/iptv/iptv_extraction.dart';

void main() {
  group('splitCsvLine', () {
    test('plain fields', () {
      expect(CloudVault.splitCsvLine('a,b,c,d,e'), ['a', 'b', 'c', 'd', 'e']);
    });

    test('a quoted field containing a comma stays one field', () {
      expect(
        CloudVault.splitCsvLine('http://h,u,p,"11/06/2026, 15:54",Africa/Abidjan'),
        ['http://h', 'u', 'p', '11/06/2026, 15:54', 'Africa/Abidjan'],
      );
    });

    test('fields are trimmed', () {
      expect(CloudVault.splitCsvLine(' a , b , c '), ['a', 'b', 'c']);
    });

    test('an empty line yields one empty field', () {
      expect(CloudVault.splitCsvLine(''), ['']);
    });
  });

  group('parseCsv', () {
    test('reads a real row', () {
      final portals = CloudVault.parseCsv(
          'http://117.55.202.58:8080,DnWvjUwE5A,KnaL8w0uyn,"11/06/2026, 15:54",Africa/Abidjan');
      expect(portals, hasLength(1));
      expect(portals.single.url, 'http://117.55.202.58:8080');
      expect(portals.single.username, 'DnWvjUwE5A');
      expect(portals.single.password, 'KnaL8w0uyn');
      expect(portals.single.source, CloudVault.sourceLabel);
    });

    test('a trailing slash is trimmed from the URL', () {
      final portals =
          CloudVault.parseCsv('http://p.example:80/,user1,pass1,"",UTC');
      expect(portals.single.url, 'http://p.example:80');
    });

    test('rows with fewer than three fields are skipped', () {
      expect(CloudVault.parseCsv('http://p.example,user1'), isEmpty);
    });

    test('a non-http URL is skipped', () {
      expect(CloudVault.parseCsv('ftp://p.example,user1,pass1'), isEmpty);
    });

    test('short credentials are rejected by the same gate as the extractor', () {
      expect(CloudVault.parseCsv('http://p.example,a,b,"",UTC'), isEmpty);
    });

    test('an empty body yields nothing', () {
      expect(CloudVault.parseCsv(''), isEmpty);
      expect(CloudVault.parseCsv('\n\n\n'), isEmpty);
    });
  });

  group('parseCsv — dedupe', () {
    test('identical credentials on the same host collapse to one row', () {
      final csv = '''
http://p.example,alpha1,bravo2,"",UTC
http://p.example,alpha1,bravo2,"",UTC
''';
      expect(CloudVault.parseCsv(csv), hasLength(1));
    });

    test('different credentials on one host collapse to the first row', () {
      // This is the upgrade over the upstream port, which deduped on
      // user|pass and so kept many near-identical rows for a single server.
      final csv = '''
http://p.example,alpha1,bravo2,"",UTC
http://p.example,charl3,delta4,"",UTC
''';
      final portals = CloudVault.parseCsv(csv);
      expect(portals, hasLength(1));
      expect(portals.single.username, 'alpha1');
    });

    test('the same host spelled two ways is still one host', () {
      final csv = '''
http://Configuration.TN:80,alpha1,bravo2,"",UTC
http://configuration.tn:80,charl3,delta4,"",UTC
''';
      expect(CloudVault.parseCsv(csv), hasLength(1));
    });

    test('distinct hosts are all kept', () {
      final csv = '''
http://a.example,alpha1,bravo2,"",UTC
http://b.example,charl3,delta4,"",UTC
http://c.example,echo5,fox6,"",UTC
''';
      expect(CloudVault.parseCsv(csv), hasLength(3));
    });

    test('repeated credentials across hosts keep only the first host', () {
      // Mirrors the live file, where configuration.tn and 117.55.202.58 are
      // the same server reached two ways.
      final csv = '''
http://configuration.tn:80,alpha1,bravo2,"",UTC
http://117.55.202.58:80,alpha1,bravo2,"",UTC
''';
      expect(CloudVault.parseCsv(csv), hasLength(1));
      expect(CloudVault.parseCsv(csv).single.url, 'http://configuration.tn:80');
    });
  });

  group('model identities', () {
    test('credKey is what dedupes, key is what identifies', () {
      const a = IptvPortal(url: 'http://a.example', username: 'u1', password: 'p1');
      const b = IptvPortal(url: 'http://b.example', username: 'u1', password: 'p1');
      expect(a.credKey, b.credKey);
      expect(a.key, isNot(b.key));
    });

    test('portal toString masks the password', () {
      const p = IptvPortal(url: 'http://p.example', username: 'u1', password: 'hunter2');
      expect(p.toString(), isNot(contains('hunter2')));
    });
  });

  group('extraction gate is shared', () {
    test('Cloud Vault uses the same rejection rules as the harvester', () {
      // If these ever diverge, the Cloud Vault path becomes a way to smuggle
      // junk past the extractor.
      expect(PortalExtractor.rejectJunk('http://p.example', 'a', 'b'), isNotNull);
      final withJunk =
          CloudVault.parseCsv('http://p.example,alpha1,username=x,"",UTC');
      expect(withJunk, isEmpty);
    });
  });
}