/// Portal extraction: the five patterns, Unicode folding, and junk rejection.
///
/// This is where the harvester's hit rate actually lives, so the cases below are
/// shaped like real posts rather than tidy synthetic strings. Several of them
/// exist because the *browser* tool failed on that exact shape — the Unicode
/// block especially, which was the single biggest gap in the old extractor.
///
/// Pure and offline: nothing here touches the network.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/models/iptv/iptv_models.dart';
import 'package:tmovies_flutter/services/iptv/iptv_extraction.dart';

IptvPortal? only(List<IptvPortal> portals) {
  expect(portals, hasLength(1),
      reason: 'expected exactly one portal, got ${portals.map((p) => p.key).toList()}');
  return portals.single;
}

void main() {
  group('pattern 1 — credentials in the query string', () {
    test('username before password', () {
      final p = only(PortalExtractor.extract(
          'try this http://panel.example/get.php?username=alpha1&password=bravo2'));
      expect(p!.url, 'http://panel.example');
      expect(p.username, 'alpha1');
      expect(p.password, 'bravo2');
    });

    test('password before username — the browser tool missed these entirely', () {
      final p = only(PortalExtractor.extract(
          'http://panel.example/x.php?password=bravo2&username=alpha1'));
      expect(p!.username, 'alpha1');
      expect(p.password, 'bravo2');
    });

    test('extra parameters between the credential pair', () {
      final p = only(PortalExtractor.extract(
          'http://p.example/?type=m3u_plus&username=alpha1&password=bravo2&output=ts'));
      expect(p!.username, 'alpha1');
      expect(p.password, 'bravo2');
    });

    test('alternate parameter names (usr / login / pwd / account)', () {
      final p = only(PortalExtractor.extract(
          'http://p.example/?usr=alpha1&pwd=bravo2'));
      expect(p!.username, 'alpha1');
      expect(p.password, 'bravo2');
    });
  });

  group('pattern 2 — labelled blocks', () {
    test('English labels', () {
      final p = only(PortalExtractor.extract('''
Portal: http://panel.example
Username: alpha1
Password: bravo2
'''));
      expect(p!.url, 'http://panel.example');
      expect(p.username, 'alpha1');
      expect(p.password, 'bravo2');
    });

    test('Portuguese and Spanish labels', () {
      final p = only(PortalExtractor.extract('''
Servidor: http://panel.example
Usuário: alpha1
Contraseña: bravo2
'''));
      expect(p!.username, 'alpha1');
    });

    test('a separate Port field is appended to the URL', () {
      final p = only(PortalExtractor.extract('''
Host: http://panel.example
User: alpha1
Pass: bravo2
Port: 8080
'''));
      expect(p!.url, 'http://panel.example:8080');
    });

    test('markup between the fields does not break matching', () {
      final p = only(PortalExtractor.extract('''
<div>Portal: http://panel.example</div>
<br><b>Username</b>: alpha1
<p>Password: bravo2</p>
'''));
      expect(p!.username, 'alpha1');
    });
  });

  group('pattern 3 — stream URIs', () {
    test('recovers a portal from a live stream path', () {
      final p = only(PortalExtractor.extract(
          'working now: http://10.1.2.3:8080/live/alpha1/bravo2/12345.ts'));
      expect(p!.url, 'http://10.1.2.3:8080');
      expect(p.username, 'alpha1');
      expect(p.password, 'bravo2');
    });

    test('also works for movie and series paths', () {
      final p = only(PortalExtractor.extract(
          'http://panel.example:8000/movie/alpha1/bravo2/99.mp4'));
      expect(p!.url, 'http://panel.example:8000');
    });

    test('portalFromStreamUrl is the single-URL form of the same thing', () {
      final key = PortalExtractor.portalFromStreamUrl(
          'http://10.1.2.3:8080/live/alpha1/bravo2/12345.ts');
      expect(key, 'http://10.1.2.3:8080|alpha1|bravo2');
      expect(
          PortalExtractor.portalFromStreamUrl('https://example.com/nothing'),
          isNull);
    });
  });

  group('pattern 4 — line combos', () {
    test('colon separated', () {
      final p = only(PortalExtractor.extract('http://panel.example:8080:alpha1:bravo2'));
      expect(p!.url, 'http://panel.example:8080');
      expect(p.username, 'alpha1');
    });

    test('pipe separated', () {
      final p = only(PortalExtractor.extract('http://panel.example:8080|alpha1|bravo2'));
      expect(p!.username, 'alpha1');
    });

    test('space separated', () {
      final p = only(PortalExtractor.extract('http://panel.example:8080 alpha1 bravo2'));
      expect(p!.password, 'bravo2');
    });
  });

  group('Unicode folding — the big one', () {
    test('mathematical bold text folds to plain ASCII', () {
      // The browser tool's regexes matched none of this. Generated rather than
      // hand-escaped so the fixture cannot drift from the encoder below.
      final obfuscated = String.fromCharCodes(
          'Portal: http://panel.example Username: alpha1 Password: bravo2'
              .runes
              .map(_boldRune)
              .toList());
      final p = only(PortalExtractor.extract(obfuscated));
      expect(p!.url, 'http://panel.example');
      expect(p.username, 'alpha1');
      expect(p.password, 'bravo2');
    });

    test('a bold URL on its own is still recognised', () {
      final bold = String.fromCharCodes(
          'http://panel.example:8080/live/alpha1/bravo2/1.ts'
              .runes
              .map(_boldRune)
              .toList());
      final p = only(PortalExtractor.extract(bold));
      expect(p!.url, 'http://panel.example:8080');
      expect(p.username, 'alpha1');
    });

    test('fullwidth ASCII folds', () {
      expect(
        PortalExtractor.normalizeUnicode(
            'ｈｔｔｐ：／／ｐａｎｅｌ．ｅｘａｍｐｌｅ'),
        'http://panel.example',
      );
    });

    test('plain text is left untouched', () {
      expect(PortalExtractor.normalizeUnicode('http://panel.example/aB1'),
          'http://panel.example/aB1');
    });
  });

  group('junk rejection', () {
    test('code is not a credential dump', () {
      expect(
        PortalExtractor.extract(
            'var x = 1; function f(){} document.querySelector(window.location);'),
        isEmpty,
      );
    });

    test('a credential that is really a file path is rejected', () {
      expect(PortalExtractor.extract(
          'http://panel.example/player_api.php?username=alpha1&password=x/index.php'),
          isEmpty);
    });

    test('short fields are rejected', () {
      expect(PortalExtractor.rejectJunk('http://panel.example', 'a', 'b'),
          isNotNull);
      expect(PortalExtractor.rejectJunk('http://panel.example', 'alpha1', 'bravo2'),
          isNull);
    });

    test('junk tokens are rejected, with a reason', () {
      final reason = PortalExtractor.rejectJunk(
          'http://panel.example', 'alpha1', 'username=x');
      expect(reason, contains('username'));
    });

    test('a URL smuggled into a credential is rejected', () {
      expect(
        PortalExtractor.rejectJunk(
            'http://panel.example', 'http', 'bravo2'),
        isNotNull);
    });
  });

  group('dedupe and URLs', () {
    test('the same portal twice yields one result', () {
      final portals = PortalExtractor.extract('''
http://panel.example/?username=alpha1&password=bravo2
http://panel.example/?username=alpha1&password=bravo2
''');
      expect(portals, hasLength(1));
    });

    test('the same credentials on a different host are two portals', () {
      // Distinct hosts are worth keeping — a dead one does not mean the
      // subscription is dead.
      final portals = PortalExtractor.extract('''
http://a.example/?username=alpha1&password=bravo2
http://b.example/?username=alpha1&password=bravo2
''');
      expect(portals, hasLength(2));
    });

    test('endpoint files and trailing slashes are stripped from the base URL', () {
      expect(PortalExtractor.cleanPortalUrl('http://p.example/get.php/'),
          'http://p.example');
      expect(PortalExtractor.cleanPortalUrl('http://p.example/player_api.php'),
          'http://p.example');
      expect(PortalExtractor.cleanPortalUrl('http://p.example/portal.php/'),
          'http://p.example');
      expect(PortalExtractor.cleanPortalUrl('http://p.example?username=a'),
          'http://p.example');
      expect(PortalExtractor.cleanPortalUrl('http://p.example:8080/'),
          'http://p.example:8080');
    });

    test('a stream path is NOT stripped by the URL cleaner', () {
      // Deliberate: only `*.php` endpoints are unwrapped here. A portal can
      // legitimately sit under a path prefix, so stripping arbitrary segments
      // would corrupt real URLs. Stream paths are reduced by the stream-URI
      // pattern instead, which keeps just the host.
      expect(
        PortalExtractor.cleanPortalUrl('http://p.example/live/u/p/1.ts'),
        'http://p.example/live/u/p/1.ts',
      );
      expect(
        only(PortalExtractor.extract(
            'http://p.example/live/alpha1/bravo2/1.ts'))!
            .url,
        'http://p.example',
      );
    });

    test('credentials below the length minimum are rejected', () {
      expect(
        PortalExtractor.extract('http://p.example/live/u/p/1.ts'),
        isEmpty,
        reason: 'u/p are too short to be credentials',
      );
    });

    test('userinfo prefix is stripped', () {
      expect(PortalExtractor.cleanPortalUrl('http://a:b@p.example'),
          'http://p.example');
    });

    test('a bare host gains a scheme', () {
      expect(PortalExtractor.cleanPortalUrl('p.example'), 'http://p.example');
    });
  });

  group('paste links', () {
    test('a plain paste.sh link is found and keeps its fragment', () {
      final links = PortalExtractor.pasteLinks(
          'see https://paste.sh/abc123#clientkey for details');
      expect(links, hasLength(1));
      expect(links.single, contains('#clientkey'),
          reason: 'the fragment is the decryption key and must survive');
    });

    test('a base64-hidden link is recovered', () {
      final hidden = Uri.encodeFull('https://paste.sh/xyz789#key');
      final encoded = _b64('https://paste.sh/xyz789#key');
      expect(encoded, startsWith('aHR0c'));
      final links = PortalExtractor.pasteLinks('data: $encoded $hidden');
      expect(links, contains('https://paste.sh/xyz789#key'));
    });

    test('a base64 blob holding credentials is returned separately', () {
      final blob = _b64('http://panel.example/?username=alpha1&password=bravo2');
      final decoded = PortalExtractor.decodedBlobs('junk $blob junk');
      expect(decoded, hasLength(1));
      expect(
        PortalExtractor.extract(decoded.single),
        hasLength(1),
        reason: 'inline credentials recovered from the blob',
      );
    });

    test('paste hosts are recognised', () {
      expect(PortalExtractor.isPasteSite('https://pastebin.com/raw/x'), isTrue);
      expect(PortalExtractor.isPasteSite('https://example.com'), isFalse);
    });
  });

  group('model identities', () {
    const a = IptvPortal(url: 'http://a.example', username: 'u', password: 'p');
    const b = IptvPortal(url: 'http://b.example', username: 'u', password: 'p');

    test('key is per-host, credKey is global', () {
      expect(a.key, isNot(b.key));
      expect(a.credKey, b.credKey);
    });

    test('toString never leaks the password', () {
      expect(a.toString(), isNot(contains('p"'))); // no raw password at the end
      expect(a.toString(), contains('*****'));
    });
  });
}

/// Maps an ASCII char to its Mathematical Bold equivalent, so a whole post can
/// be generated obfuscated.
int _boldRune(int rune) {
  const upperStart = 0x41;
  const boldUpper = 0x1D400;
  const boldLower = 0x1D41A;
  if (rune >= upperStart && rune <= upperStart + 25) {
    return boldUpper + (rune - upperStart);
  }
  if (rune >= 0x61 && rune <= 0x7A) return boldLower + (rune - 0x61);
  return rune;
}

String _b64(String s) {
  const chars =
      'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
  final bytes = s.codeUnits;
  final out = StringBuffer();
  for (var i = 0; i < bytes.length; i += 3) {
    final b0 = bytes[i];
    final b1 = i + 1 < bytes.length ? bytes[i + 1] : 0;
    final b2 = i + 2 < bytes.length ? bytes[i + 2] : 0;
    out.write(chars[b0 >> 2]);
    out.write(chars[((b0 & 3) << 4) | (b1 >> 4)]);
    out.write(i + 1 < bytes.length ? chars[((b1 & 15) << 2) | (b2 >> 6)] : '=');
    out.write(i + 2 < bytes.length ? chars[b2 & 63] : '=');
  }
  return out.toString();
}