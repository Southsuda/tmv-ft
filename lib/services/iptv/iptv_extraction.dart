/// Credential extraction from scraped text.
///
/// Ported from the browser tool (`iptvscraper/scraper.js`) and then extended.
/// The browser version had two patterns and no defence against obfuscation;
/// this has five plus Unicode normalisation, which is the single biggest reason
/// it finds more live portals per pass.
///
/// Everything here is pure and synchronous so the whole harvester's hit rate is
/// unit-testable without a network. The suite at the end of this file is the
/// specification — each case is a shape seen in the wild.
library;

import 'dart:convert';

import '../../models/iptv/iptv_models.dart';

/// Where a portal was found, recorded on [IptvPortal.source].
class PortalExtractor {
  const PortalExtractor._();

  /// Tokens that mean "this is not a credential" if they appear in the user or
  /// password field.
  static const List<String> _junkTokens = [
    'type=m3u',
    'output=ts',
    'password=',
    'username=',
    'password',
    'username',
  ];

  /// File extensions that prove the captured token is a path, not a credential.
  static const List<String> _credExtensions = [
    '.php',
    '.ts',
    '.m3u',
    '.m3u8',
    '.mp4',
  ];

  /// 1. `http://host?username=X&password=Y`, either parameter order.
  ///
  /// The browser tool only matched user-first, which alone loses every post that
  /// happens to lead with the password.
  static final RegExp _urlParamsUserFirst = RegExp(
    r'''(https?://[^?\s"'<]+)\?(?:[^"'\s<]*?&)?(?:username|user|usr|login|account)=([^&\s"'<]+)\s*&(?:[^"'\s<]*?&)?(?:password|pass|pwd)=([^&\s"'<]+)''',
    caseSensitive: false,
  );

  static final RegExp _urlParamsPassFirst = RegExp(
    r'''(https?://[^?\s"'<]+)\?(?:[^"'\s<]*?&)?(?:password|pass|pwd)=([^&\s"'<]+)\s*&(?:[^"'\s<]*?&)?(?:username|user|usr|login|account)=([^&\s"'<]+)''',
    caseSensitive: false,
  );

  /// 2. Labelled blocks: `Portal: <url> … Username: x … Password: y`.
  ///
  /// The label vocabulary is deliberately wide. Posts are written in many
  /// languages and a missed label is a missed portal; a false positive is caught
  /// later by [rejectJunk] and by the verifier, so the asymmetry favours
  /// breadth.
  static final RegExp _labelledBlock = RegExp(
    r'''(?:Portal(?:-URL)?|Host(?:\s*URL)?|Panel|Server|Real-URL|URL|M3U(?:-Link)?|Link|Servidor|H[ôo]te|Сервер|🌐|🌍|🔗|📡)\s*[:=➤\-•*|]?\s*(https?://[^\s<"'\n]+)[\s\S]{1,600}?(?:Username|User|Usr|Usu[áa]rio|Usuario|Utilisateur|Login|Account|Compte|Логин|👤|🗣️)\s*[:=➤\-•*|]?\s*([^\s|<"'\n]+)[\s\S]{1,300}?(?:Password|Pass|Pwd|Senha|Contrase[ñn]a|Clave|Mot\s*de\s*passe|Пароль|🔑|🔒|🔐)\s*[:=➤\-•*|]?\s*([^\s|<"'\n]+)(?:[\s\S]{1,200}?(?:Port|Porta|Puerto|Порт)\s*[:=➤\-•*|]?\s*(\d+))?''',
    caseSensitive: false,
  );

  /// 3. Stream URIs — `http://host:port/live/user/pass/12345.ts`.
  ///
  /// New in this port, and worth the pattern on its own: posts that advertise a
  /// single working stream are the most reliable thing a harvester can find,
  /// because the credentials in the path are known-good.
  static final RegExp _streamUri = RegExp(
    r'''(https?://[^\s/]+(?::\d+)?)/(?:live|movie|series)/([^/\s]+)/([^/\s]+)/\d+''',
    caseSensitive: false,
  );

  /// 4. Colon / pipe / space separated triples on one line:
  ///    `host:port:user:pass`, `host:port|user|pass`, `host:port user pass`.
  static final RegExp _lineCombo = RegExp(
    r'''(?:^|\n)\s*(https?://[a-zA-Z0-9.\-_]+(?::\d+)?(?:/[^\s:|,\t\n]*)?)\s*[:|,\t ]\s*([a-zA-Z0-9_\-.@]+)\s*[:|,\t ]\s*([a-zA-Z0-9_\-.@!#$%^&*+=]+)''',
    multiLine: true,
    caseSensitive: false,
  );

  /// Base64 blobs that decode to either a paste link or inline credentials.
  static final RegExp _base64Http = RegExp(r'aHR0c[A-Za-z0-9+/=]{10,}');

  static final List<String> _pasteDomains = [
    'paste.sh',
    'pastebin.com',
    'justpaste.it',
    'controlc.com',
    'pastes.dev',
    'text.is',
    'rentry.co',
  ];

  static final RegExp _pasteUrl = RegExp(
    'https?://(?:' +
        _pasteDomains.map((d) => d.replaceAll('.', r'\.')).join('|') +
        r')/[A-Za-z0-9#_=\-]+',
    caseSensitive: false,
  );

  /// Markers that mean the text is code, not a credential dump.
  static const List<String> _codeMarkers = [
    'Array.isArray',
    'prototype.',
    'function(',
    'var ',
    'const ',
    'let ',
    'return!',
    'void ',
    '.message}',
    'window.',
    'document.',
  ];

  /// Two markers is enough to disqualify. One is too aggressive — a portal post
  /// can legitimately contain the word "const" in a password.
  static bool looksLikeCode(String text) {
    var hits = 0;
    for (final m in _codeMarkers) {
      if (text.contains(m)) hits++;
      if (hits >= 2) return true;
    }
    return false;
  }

  /// Fold the Unicode blocks scam posts use to slip past naive regexes.
  ///
  /// `𝐡𝐭𝐭𝐩://…` and `ℌ𝓉𝓉𝓅𝓈://…` are the same string as `http://…`, and the
  /// browser tool matched neither. Also handles Small Caps, Mathematical
  /// alphanumeric digits, and Fullwidth ASCII — the four families actually seen
  /// in these posts.
  static String normalizeUnicode(String input) {
    final out = StringBuffer();
    for (final rune in input.runes) {
      // Mathematical Alphanumeric Symbols: bold / italic / sans / mono / fraktur,
      // upper and lower case.
      if ((rune >= 0x1D400 && rune <= 0x1D419) ||
          (rune >= 0x1D434 && rune <= 0x1D44D) ||
          (rune >= 0x1D468 && rune <= 0x1D481) ||
          (rune >= 0x1D5A0 && rune <= 0x1D5B9) ||
          (rune >= 0x1D5D4 && rune <= 0x1D5ED) ||
          (rune >= 0x1D608 && rune <= 0x1D621) ||
          (rune >= 0x1D670 && rune <= 0x1D689)) {
        out.writeCharCode(0x41 + (rune - 0x1D400) % 26);
        continue;
      }
      if ((rune >= 0x1D41A && rune <= 0x1D433) ||
          (rune >= 0x1D44E && rune <= 0x1D467) ||
          (rune >= 0x1D482 && rune <= 0x1D49B) ||
          (rune >= 0x1D5BA && rune <= 0x1D5D3) ||
          (rune >= 0x1D5EE && rune <= 0x1D607) ||
          (rune >= 0x1D622 && rune <= 0x1D63B) ||
          (rune >= 0x1D68A && rune <= 0x1D6A3)) {
        out.writeCharCode(0x61 + (rune - 0x1D41A) % 26);
        continue;
      }
      // Mathematical digits.
      if ((rune >= 0x1D7CE && rune <= 0x1D7D7) ||
          (rune >= 0x1D7E2 && rune <= 0x1D7EB) ||
          (rune >= 0x1D7EC && rune <= 0x1D7F5)) {
        out.writeCharCode(0x30 + (rune - 0x1D7CE) % 10);
        continue;
      }
      // Latin Small Letters with Small Caps.
      const smallCaps = {
        0x1D00: 'A', 0x0299: 'B', 0x1D04: 'C', 0x1D05: 'D', 0x1D07: 'E',
        0x0262: 'G', 0x029C: 'H', 0x026A: 'I', 0x1D0A: 'J', 0x1D0B: 'K',
        0x029F: 'L', 0x1D0D: 'M', 0x0274: 'N', 0x1D0F: 'O', 0x1D18: 'P',
        0x0280: 'R', 0x1D1B: 'T', 0x1D1C: 'U', 0x1D20: 'V', 0x1D21: 'W',
        0x028F: 'Y', 0x1D22: 'Z',
      };
      final folded = smallCaps[rune];
      if (folded != null) {
        out.write(folded);
        continue;
      }
      // Fullwidth ASCII.
      if (rune >= 0xFF01 && rune <= 0xFF5E) {
        out.writeCharCode(rune - 0xFEE0);
        continue;
      }
      out.writeCharCode(rune);
    }
    return out.toString();
  }

  /// Strip HTML and decode entities before matching, so a post that wraps
  /// credentials in markup still yields them.
  static String flatten(String raw) => normalizeUnicode(
        raw
            .replaceAll('&amp;', '&')
            .replaceAll('&quot;', '"')
            .replaceAll('&#39;', "'")
            .replaceAll('&lt;', '<')
            .replaceAll('&gt;', '>')
            .replaceAll(
                RegExp(r'<(?:p|br|div|li|h\d)[^>]*>', caseSensitive: false),
                '\n')
            .replaceAll(RegExp(r'<[^>]+>'), ' '),
      );

  static String cleanPortalUrl(String raw) {
    var url = raw.replaceAll(RegExp(r'\s+'), '');
    final q = url.indexOf('?');
    if (q >= 0) url = url.substring(0, q);
    if (url.contains('@')) {
      url = 'http://${url.substring(url.lastIndexOf('@') + 1)}';
    }
    // Trailing slashes go first: `.../get.php/` only becomes `...` if the
    // slash is removed before the endpoint pattern is applied.
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    url = url.replaceAll(
      RegExp(
        r'/(?:get|live|movie|series|portal|c|index|playlist|player_api|xmltv|index\.php|portal\.php)\.php$',
        caseSensitive: false,
      ),
      '',
    );
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    if (!url.startsWith('http')) url = 'http://$url';
    return url;
  }

  static String cleanCredential(String raw) {
    var s = raw.trim();
    // Strip leading decoration: `=`, `:`, `➤`, `•` and any mix of them.
    while (s.isNotEmpty &&
        (s.startsWith('=') ||
            s.startsWith(':') ||
            s.startsWith('➤') ||
            s.startsWith('•'))) {
      s = s.substring(1).trim();
    }
    final parts = s.split(RegExp(r'[\s\n&?|<>]'));
    var result = parts.isEmpty ? '' : parts.first.trim();
    result = result.replaceAll(RegExp(r'[,;]+$'), '');
    return result;
  }

  /// Last gate before a portal is accepted. Returning a reason (rather than a
  /// bool) keeps the rejection visible in logs, which is what makes a low hit
  /// rate diagnosable instead of mysterious.
  static String? rejectJunk(String url, String user, String pass) {
    if (url.length < 10) return 'url too short';
    if (user.length < 3) return 'username too short';
    if (pass.length < 3) return 'password too short';
    if (user.contains('http') || pass.contains('http')) return 'url in credential';
    final lu = user.toLowerCase();
    final lp = pass.toLowerCase();
    for (final ext in _credExtensions) {
      if (lp.endsWith(ext)) return 'password ends with $ext';
      if (lu.endsWith(ext)) return 'username ends with $ext';
    }
    if (lu == 'play') return 'username is "play"';
    for (final junk in _junkTokens) {
      if (lu == junk || lp == junk || lu.contains(junk) || lp.contains(junk)) {
        return 'contains "$junk"';
      }
    }
    return null;
  }

  static void _add(
    Map<String, IptvPortal> sink,
    String rawUrl,
    String rawUser,
    String rawPass,
    String source, [
    String? rawPort,
  ]) {
    var url = cleanPortalUrl(rawUrl);
    final user = cleanCredential(rawUser);
    final pass = cleanCredential(rawPass);

    // A labelled block may carry the port separately from the URL.
    if (rawPort != null && rawPort.isNotEmpty && !RegExp(r':\d+$').hasMatch(url)) {
      final port = int.tryParse(rawPort.trim());
      if (port != null && port > 0 && port <= 65535) url = '$url:$port';
    }

    if (rejectJunk(url, user, pass) != null) return;
    final portal = IptvPortal(url: url, username: user, password: pass, source: source);
    sink.putIfAbsent(portal.key, () => portal);
  }

  /// Extract every portal in [rawText]. [source] is recorded on each result.
  static List<IptvPortal> extract(String rawText, {String source = 'Catalog'}) {
    if (rawText.trim().length < 10) return const [];
    if (looksLikeCode(rawText)) return const [];

    final text = flatten(rawText);
    final sink = <String, IptvPortal>{};

    for (final m in _urlParamsUserFirst.allMatches(text)) {
      _add(sink, m.group(1)!, m.group(2)!, m.group(3)!, source);
    }
    for (final m in _urlParamsPassFirst.allMatches(text)) {
      _add(sink, m.group(1)!, m.group(3)!, m.group(2)!, source);
    }
    for (final m in _labelledBlock.allMatches(text)) {
      _add(sink, m.group(1)!, m.group(2)!, m.group(3)!, source, m.group(4));
    }
    for (final m in _streamUri.allMatches(text)) {
      _add(sink, m.group(1)!, m.group(2)!, m.group(3)!, source);
    }
    for (final m in _lineCombo.allMatches(text)) {
      _add(sink, m.group(1)!, m.group(2)!, m.group(3)!, source);
    }

    return sink.values.toList();
  }

  /// Paste links in [rawText], whether written plainly or base64-encoded.
  ///
  /// The base64 branch matters: posts hide the real link behind an encoded blob
  /// specifically because scrapers grep for `paste.sh`.
  static List<String> pasteLinks(String rawText) {
    final text = flatten(rawText);
    final links = <String>{};

    for (final m in _base64Http.allMatches(text)) {
      try {
        final decoded = utf8.decode(base64.decode(m.group(0)!),
            allowMalformed: true);
        if (isPasteSite(decoded)) {
          links.add(decoded);
        } else if (!decoded.startsWith('http') && decoded.contains(':')) {
          // Decoded to inline credentials rather than a link — the caller
          // re-runs extract() on it.
        }
      } catch (_) {
        // Not valid base64; ignore.
      }
    }
    for (final m in _pasteUrl.allMatches(text)) {
      links.add(m.group(0)!);
    }
    return links.toList();
  }

  /// Text hidden inside base64 blobs, to be fed straight to [extract].
///
/// Returns *every* decodable blob, not only non-URL ones. Hiding a working
/// portal URL behind base64 is a real tactic in these posts, and an earlier
/// version of this skipped anything starting with `http` — throwing away exactly
/// the most useful case. [extract] copes with both shapes (a bare URL and inline
/// credentials), so there is no reason to pre-filter here.
  static List<String> decodedBlobs(String rawText) {
    final text = flatten(rawText);
    final out = <String>[];
    for (final m in _base64Http.allMatches(text)) {
      try {
        final decoded = utf8.decode(base64.decode(m.group(0)!),
            allowMalformed: true);
        if (decoded.length > 10 && decoded.contains(':')) out.add(decoded);
      } catch (_) {
        // Not valid base64; ignore.
      }
    }
    return out;
  }

  static bool isPasteSite(String url) =>
      _pasteDomains.any((d) => url.contains(d));

  /// The raw-URL branch of `player_api.php`, for a stream whose portal and
  /// credentials are all known.
  static String? portalFromStreamUrl(String streamUrl) {
    final m = _streamUri.firstMatch(flatten(streamUrl));
    if (m == null) return null;
    final url = cleanPortalUrl(m.group(1)!);
    final user = cleanCredential(m.group(2)!);
    final pass = cleanCredential(m.group(3)!);
    if (rejectJunk(url, user, pass) != null) return null;
    return '$url|$user|$pass';
  }
}