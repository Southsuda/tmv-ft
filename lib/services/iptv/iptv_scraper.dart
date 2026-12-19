/// The portal harvester: Reddit + paste sites, composed with Cloud Vault and the
/// extractor.
///
/// The structural change from the browser tool (`iptvscraper/scraper.js`) is
/// that **there is no proxy layer here at all**. The old tool ran in a page, so
/// every cross-origin request had to go through one of five public CORS proxies,
/// with a wave launcher, circuit breakers and Cloudflare-wall detection to cope
/// with their flakiness. In Dart the requests are direct, so ~120 lines of that
/// machinery is gone, along with its failure modes — most notably "Reddit
/// blocked us because the proxy's IP got rate-limited", which was a real and
/// constant tax.
///
/// Reddit is reached two ways, in order:
///
///   1. **Anonymous OAuth** (`installed_client`, three rotating public client
///      ids). Unauthenticated `.json` access gets throttled hard on shared IPs,
///      which is why the browser version kept hitting walls.
///   2. **Atom RSS** (`/new/.rss`) as fallback. No auth, rarely throttled, and
///      it still carries the post body — just without comments. Worth keeping
///      precisely because the client ids are borrowed from other apps and can be
///      revoked without warning.
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../models/iptv/iptv_models.dart';
import '../../shared/logger.dart';
import 'cloud_vault.dart';
import 'iptv_extraction.dart';
import 'pastesh_decryptor.dart';

/// Where candidates come from.
enum IptvCatalogSource {
  cloudVault('Cloud Vault',
      'A maintained database of ~8,800 portal records, one page at a time'),
  reddit('Reddit', 'Live harvests from IPTV subreddits, newest first');

  const IptvCatalogSource(this.label, this.description);

  final String label;
  final String description;
}

class IptvScraper {
  IptvScraper({Dio? dio, CloudVault? cloudVault})
      : _dio = dio ?? _defaultDio(),
        _cloudVault = cloudVault ?? CloudVault();

  final Dio _dio;
  final CloudVault _cloudVault;

  static Dio _defaultDio() => Dio(BaseOptions(
        connectTimeout: const Duration(seconds: 10),
        receiveTimeout: const Duration(seconds: 20),
        validateStatus: (_) => true,
      ));

  static const String _oauthUa = 'TMovies/1.0 (by /u/PlayTorrioApp)';

  /// Borrowed public client ids for the `installed_client` grant, tried in turn.
  /// These belong to other apps (Slide for Reddit, RedReader, Stealth) and could
  /// be revoked at any time — hence the rotation *and* the RSS fallback.
  static const List<String> _oauthClientIds = [
    'ohXpoqrZYub1kg',
  ];

  static const List<String> _subreddits = [
    'IPTV_ZONENEW',
  ];

  static const String _browserUa =
      'Mozilla/5.0 (Linux; Android 11) AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/122.0 Safari/537.36';

  /// Paste links followed per post. The old tool used 4; pastes are slow and a
  /// post rarely has more than a couple that matter.
  static const int pastesPerPost = 4;

  static String? _oauthToken;
  static DateTime? _oauthExpiry;
  static int _oauthClientIndex = 0;

  /// Paste links already fetched, persisted by the caller so a restart does not
  /// re-scrape known paste hosts.
  static final Set<String> seenPastes = {};

  static const List<String> _pasteDomains = [
    'paste.sh',
    'pastebin.com',
    'justpaste.it',
    'controlc.com',
    'pastes.dev',
    'text.is',
    'rentry.co',
  ];

  static void resetForTest() {
    _oauthToken = null;
    _oauthExpiry = null;
    _oauthClientIndex = 0;
    seenPastes.clear();
    CloudVault.invalidate();
  }

  // ── public entry point ────────────────────────────────────────────────────

  /// One page of candidate portals from [source], continuing from [after].
  Future<ScrapePage> scrapePage({
    IptvCatalogSource source = IptvCatalogSource.cloudVault,
    String? after,
    int maxResults = 50,
  }) async {
    if (source == IptvCatalogSource.cloudVault) {
      return _cloudVault.page(after: after, maxResults: maxResults);
    }
    return _scrapeReddit(after: after, maxResults: maxResults);
  }

  // ── Cloud Vault ───────────────────────────────────────────────────────────

  // ── Reddit ────────────────────────────────────────────────────────────────

  Future<ScrapePage> _scrapeReddit({
    String? after,
    int maxResults = 50,
  }) async {
    // Cursor is `reddit:<subIndex>:<after>` so one string carries both which
    // subreddit and where in it we are — the harvester just echoes it back.
    var subIndex = 0;
    String? redditAfter;
    if (after != null && after.startsWith('reddit:')) {
      final rest = after.substring('reddit:'.length);
      final colon = rest.indexOf(':');
      if (colon >= 0) {
        subIndex = int.tryParse(rest.substring(0, colon)) ?? 0;
        final tail = rest.substring(colon + 1);
        redditAfter = tail.isEmpty || tail == 'null' ? null : tail;
      } else if (rest.isNotEmpty && rest != 'null') {
        redditAfter = rest;
      }
    }
    if (subIndex >= _subreddits.length) subIndex = 0;
    final sub = _subreddits[subIndex];

    final found = <String, IptvPortal>{};

    final json = await _fetchSubredditJson(sub, redditAfter);
    if (json != null) {
      try {
        final data = (json['data'] as Map<String, dynamic>?) ?? const {};
        final posts = (data['children'] as List?) ?? const [];
        final nextRaw = data['after']?.toString();
        final hasMore = nextRaw != null &&
            nextRaw.isNotEmpty &&
            nextRaw != 'null';

        for (final child in posts) {
          if (found.length >= maxResults) break;
          if (child is! Map<String, dynamic>) continue;
          final post = child['data'];
          if (post is Map<String, dynamic>) {
            _harvestPost(post, found, maxResults);
          }
        }
        await _followDeepLinks(
            posts.whereType<Map<String, dynamic>>(), found, maxResults);

        String? next;
        if (hasMore) {
          next = 'reddit:$subIndex:$nextRaw';
        } else if (subIndex + 1 < _subreddits.length) {
          next = 'reddit:${subIndex + 1}:';
        }

        return ScrapePage(
          portals: found.values.toList(growable: false),
          nextAfter: next,
          hasMore: next != null,
        );
      } catch (e) {
        debugPrint('reddit: json parse failed: $e');
      }
    }

    return _scrapeRedditRss(sub, subIndex, redditAfter, maxResults);
  }

  /// RSS fallback. Also the only path that still works if every OAuth client id
  /// is revoked.
  Future<ScrapePage> _scrapeRedditRss(
    String sub,
    int subIndex,
    String? after,
    int maxResults,
  ) async {
    final base = 'https://www.reddit.com/r/$sub/new/.rss?limit=25';
    final url = (after == null || after.isEmpty) ? base : '$base&after=$after';

    final body = await _getText(url, accept: 'application/atom+xml, application/xml, */*');
    if (body == null || !body.contains('<entry>')) {
      debugPrint('reddit rss: no entries for r/$sub');
      return ScrapePage(
        portals: const [],
        nextAfter: subIndex + 1 < _subreddits.length
            ? 'reddit:${subIndex + 1}:'
            : null,
        hasMore: subIndex + 1 < _subreddits.length,
      );
    }

    final entries = RegExp(r'<entry>(.*?)</entry>', dotAll: true)
        .allMatches(body)
        .map((m) => m.group(1)!)
        .toList();
    final postIds = RegExp(r'<id>t3_([^<]+)</id>')
        .allMatches(body)
        .map((m) => m.group(1)!)
        .toList();

    final found = <String, IptvPortal>{};
    for (final entry in entries) {
      if (found.length >= maxResults) break;
      final title = _xmlText(RegExp(r'<title[^>]*>(.*?)</title>', dotAll: true)
              .firstMatch(entry)
              ?.group(1) ??
          '');
      final content = _xmlText(RegExp(r'<content[^>]*>(.*?)</content>', dotAll: true)
              .firstMatch(entry)
              ?.group(1) ??
          '');
      final flattened = PortalExtractor.flatten(content);
      _harvestText('$title\n$flattened', found, maxResults,
          source: 'Reddit RSS');
    }

    // A full page of entries means there is probably more; otherwise move on.
    final lastId = postIds.isEmpty ? null : postIds.last;
    String? next;
    if (lastId != null && entries.length >= 20) {
      next = 'reddit:$subIndex:$lastId';
    } else if (subIndex + 1 < _subreddits.length) {
      next = 'reddit:${subIndex + 1}:';
    }

    debugPrint('reddit rss: r/$sub -> ${found.length} portals '
        'from ${entries.length} entries');
    return ScrapePage(
      portals: found.values.toList(growable: false),
      nextAfter: next,
      hasMore: next != null,
    );
  }

  /// Extract credentials from a post's own text, then follow its paste links.
  void _harvestPost(
    Map<String, dynamic> post,
    Map<String, IptvPortal> sink,
    int maxResults,
  ) {
    final title = post['title']?.toString() ?? '';
    final selftext = post['selftext']?.toString() ?? '';
    _harvestText('$title\n$selftext', sink, maxResults, source: 'Reddit');
  }

  void _harvestText(
    String text,
    Map<String, IptvPortal> sink,
    int maxResults, {
    required String source,
  }) {
    if (text.trim().isEmpty) return;
    for (final p in PortalExtractor.extract(text, source: source)) {
      if (sink.length >= maxResults) return;
      sink.putIfAbsent(p.key, () => p);
    }
    // Credentials hidden inside base64 blobs, decoded in place.
    for (final blob in PortalExtractor.decodedBlobs(text)) {
      if (sink.length >= maxResults) return;
      for (final p in PortalExtractor.extract(blob, source: '$source (decoded)')) {
        if (sink.length >= maxResults) return;
        sink.putIfAbsent(p.key, () => p);
      }
    }
  }

  /// Follow up to [pastesPerPost] paste links, fetching each and harvesting it.
  ///
  /// Sequential on purpose: paste hosts are the fragile part of this pipeline
  /// and parallel requests are what gets an IP throttled.
  Future<void> _followDeepLinks(
    Iterable<Map<String, dynamic>> posts,
    Map<String, IptvPortal> sink,
    int maxResults,
  ) async {
    var totalFollowed = 0;
    const maxTotalPastes = 20;

    for (final post in posts) {
      if (totalFollowed >= maxTotalPastes || sink.length >= maxResults) return;
      final title = post['title']?.toString() ?? '';
      final selftext = post['selftext']?.toString() ?? '';
      final text = '$title\n$selftext';

      var postFollowed = 0;
      for (final link in PortalExtractor.pasteLinks(text)) {
        if (postFollowed >= pastesPerPost ||
            totalFollowed >= maxTotalPastes ||
            sink.length >= maxResults) {
          break;
        }
        final key = _pasteKey(link);
        if (!seenPastes.add(key)) continue;
        postFollowed++;
        totalFollowed++;
        final body = await fetchPaste(link);
        if (body == null || body.isEmpty) continue;
        _harvestText(body, sink, maxResults, source: 'Reddit (paste)');
      }
    }
  }

  // ── paste fetching ────────────────────────────────────────────────────────

  /// Fetch a paste, applying the per-site URL shape and the paste.sh decryption.
  Future<String?> fetchPaste(String url) async {
    try {
      if (url.contains('paste.sh/') && url.contains('#')) {
        // The decryptor wants a non-null fetch; a missing body is surfaced as
        // empty rather than null so the exception path stays the error signal.
        final out = await PasteShDecryptor.decrypt(
          url,
          (String u) async => await _getText(u) ?? '',
        );
        return out.isEmpty ? null : out;
      }
      if (url.contains('pastebin.com/') && !url.contains('/raw/')) {
        return await _getText('https://pastebin.com/raw/${_lastSegment(url)}');
      }
      if (url.contains('pastes.dev/')) {
        return await _getText('https://api.pastes.dev/${_lastSegment(url)}');
      }
      if (url.contains('rentry.co/') && !url.contains('/raw')) {
        return await _getText('https://rentry.co/${_lastSegment(url)}/raw');
      }
      return await _getText(url);
    } catch (e) {
      debugPrint('paste failed: ${_lastSegment(url)}: $e');
      return null;
    }
  }

  /// Normalise a paste URL to a dedupe key.
  ///
  /// `paste.sh` fragments are decryption keys, so the fragment is part of the
  /// identity; other hosts drop it.
  static String _pasteKey(String url) {
    var s = url.trim();
    if (!s.contains('paste.sh/')) {
      final hash = s.indexOf('#');
      if (hash >= 0) s = s.substring(0, hash);
    }
    return s.replaceAll(RegExp(r'/+$'), '').toLowerCase();
  }

  static String _lastSegment(String url) {
    var s = url;
    final h = s.indexOf('#');
    if (h >= 0) s = s.substring(0, h);
    final q = s.indexOf('?');
    if (q >= 0) s = s.substring(0, q);
    final slash = s.lastIndexOf('/');
    return slash >= 0 ? s.substring(slash + 1) : s;
  }

  // ── Reddit transport ──────────────────────────────────────────────────────

  Future<Map<String, dynamic>?> _fetchSubredditJson(
      String sub, String? after) async {
    final token = await _accessToken();
    if (token == null) return null;

    final base = 'https://oauth.reddit.com/r/$sub/new?limit=100&sort=new&raw_json=1';
    final url = (after == null || after.isEmpty) ? base : '$base&after=$after';

    final body = await _getText(url,
        accept: 'application/json', bearer: token);
    if (body == null) return null;
    final trimmed = body.trimLeft();
    if (!trimmed.startsWith('{') && !trimmed.startsWith('[')) return null;
    try {
      final decoded = jsonDecode(body);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  /// Anonymous token via the `installed_client` grant. Rotates client ids on
  /// failure and caches the token until shortly before expiry.
  Future<String?> _accessToken() async {
    final token = _oauthToken;
    final expiry = _oauthExpiry;
    if (token != null && expiry != null && DateTime.now().isBefore(expiry)) {
      return token;
    }

    for (var i = 0; i < _oauthClientIds.length; i++) {
      final index = (_oauthClientIndex + i) % _oauthClientIds.length;
      final clientId = _oauthClientIds[index];
      try {
        final res = await _dio.post<String>(
          'https://www.reddit.com/api/v1/access_token',
          options: Options(
            headers: {
              'User-Agent': _oauthUa,
              // The grant wants `client_id:` with an empty secret.
              'Authorization':
                  'Basic ${base64.encode(utf8.encode('$clientId:'))}',
            },
          ),
          data: {
            'grant_type': 'https://oauth.reddit.com/grants/installed_client',
            'device_id': 'DO_NOT_TRACK_THIS_DEVICE',
          },
        ).timeout(const Duration(seconds: 8));

        if ((res.statusCode ?? 0) != 200 || res.data == null) continue;
        final decoded = jsonDecode(res.data!);
        if (decoded is! Map<String, dynamic>) continue;
        final access = decoded['access_token']?.toString();
        if (access == null || access.isEmpty) continue;
        final expiresIn = (decoded['expires_in'] as num?)?.toInt() ?? 3600;
        _oauthToken = access;
        // Expire early so a token does not lapse mid-request.
        _oauthExpiry =
            DateTime.now().add(Duration(seconds: expiresIn - 60));
        _oauthClientIndex = index;
        debugPrint('reddit: access token acquired via client #$index');
        return access;
      } catch (_) {
        // Try the next client id.
      }
    }

    // All ids failed: advance the rotation so the next call starts elsewhere,
    // and report failure so the caller falls back to RSS.
    _oauthClientIndex = (_oauthClientIndex + 1) % _oauthClientIds.length;
    _oauthToken = null;
    _oauthExpiry = null;
    debugPrint('reddit: no access token available — falling back to RSS');
    return null;
  }

  Future<String?> _getText(
    String url, {
    String accept = 'text/html,application/json,*/*',
    String? bearer,
  }) async {
    try {
      final res = await _dio.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            'User-Agent': bearer != null ? _oauthUa : _browserUa,
            'Accept': accept,
            if (bearer != null) 'Authorization': 'Bearer $bearer',
          },
        ),
      ).timeout(const Duration(seconds: 15));
      final status = res.statusCode ?? 0;
      if (status < 200 || status >= 300) {
        // 401/403 on a token means the token is dead; drop it so the next
        // attempt re-acquires instead of hammering with a stale bearer.
        if (bearer != null && (status == 401 || status == 403)) {
          _oauthToken = null;
          _oauthExpiry = null;
        }
        return null;
      }
      final body = res.data;
      return (body == null || body.trim().isEmpty) ? null : body;
    } catch (_) {
      return null;
    }
  }

  static String _xmlText(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&#32;', ' ');
}

/// Log helper so screens can report harvester progress without importing the
/// service layer directly.
void logScrape(String message) => log(message);

/// Paste domains, exposed so the UI can warn before fetching one.
List<String> get iptvPasteDomains => List.unmodifiable(IptvScraper._pasteDomains);