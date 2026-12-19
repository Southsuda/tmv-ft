import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../shared/logger.dart';

class SubtitleItem {
  const SubtitleItem({
    required this.id,
    required this.lang,
    required this.language,
    required this.url,
    this.release,
    this.file = '',
    this.source,
    this.provider = '',
    this.downloads,
    this.hashMatch = false,
    this.hearingImpaired = false,
  });

  final String id;
  final String lang;
  final String language;
  final String url;

  /// Release/file name this subtitle was made for. Lets the picker prefer the
  /// exact release (and lets a hash match stand out).
  final String? release;

  /// Subtitle file name as the catalogue spells it (embed rows carry both a
  /// release label and a file name; the picker falls back to the file).
  final String file;

  /// Catalogue that served this row (`OpenSubtitles`, `YIFY`, `Wyzie`,
  /// `Addic7ed`, `SubDL`, `SubSource`, …) — mirrors the embed panel, where
  /// the provider is the row's note. Legacy field name kept for compatibility:
  /// Server rows populate both, local rows populate [source].
  final String provider;

  /// `OpenSubtitles` (Stremio v3) or `OpenSubtitles Hash`.
  final String? source;

  final int? downloads;
  final bool hashMatch;
  final bool hearingImpaired;

  // Same code/name coverage as the embed server's subtitle catalogue, so a
  // language reads identically in the native player and the web embed.
  static const Map<String, String> _knownLanguages = {
    'eng': 'English',
    'en': 'English',
    'spa': 'Spanish',
    'es': 'Spanish',
    'fre': 'French',
    'fra': 'French',
    'fr': 'French',
    'ger': 'German',
    'deu': 'German',
    'de': 'German',
    'ita': 'Italian',
    'it': 'Italian',
    'por': 'Portuguese',
    'pt': 'Portuguese',
    'pob': 'Portuguese (BR)',
    'pt-br': 'Portuguese (BR)',
    'ara': 'Arabic',
    'ar': 'Arabic',
    'rus': 'Russian',
    'ru': 'Russian',
    'hin': 'Hindi',
    'hi': 'Hindi',
    'ben': 'Bengali',
    'bn': 'Bengali',
    'tam': 'Tamil',
    'ta': 'Tamil',
    'tel': 'Telugu',
    'te': 'Telugu',
    'mal': 'Malayalam',
    'ml': 'Malayalam',
    'kan': 'Kannada',
    'kn': 'Kannada',
    'mar': 'Marathi',
    'mr': 'Marathi',
    'guj': 'Gujarati',
    'gu': 'Gujarati',
    'pun': 'Punjabi',
    'pa': 'Punjabi',
    'urd': 'Urdu',
    'ur': 'Urdu',
    'chi': 'Chinese',
    'zho': 'Chinese',
    'zh': 'Chinese',
    'zh-hans': 'Chinese (Simplified)',
    'zh-hant': 'Chinese (Traditional)',
    'jpn': 'Japanese',
    'ja': 'Japanese',
    'kor': 'Korean',
    'ko': 'Korean',
    'tur': 'Turkish',
    'tr': 'Turkish',
    'ind': 'Indonesian',
    'id': 'Indonesian',
    'may': 'Malay',
    'msa': 'Malay',
    'zsm': 'Malay',
    'ms': 'Malay',
    'vie': 'Vietnamese',
    'vi': 'Vietnamese',
    'tha': 'Thai',
    'th': 'Thai',
    'fil': 'Filipino',
    'tl': 'Filipino',
    'pol': 'Polish',
    'pl': 'Polish',
    'dut': 'Dutch',
    'nld': 'Dutch',
    'nl': 'Dutch',
    'gre': 'Greek',
    'ell': 'Greek',
    'el': 'Greek',
    'cze': 'Czech',
    'ces': 'Czech',
    'cs': 'Czech',
    'slo': 'Slovak',
    'slk': 'Slovak',
    'sk': 'Slovak',
    'hun': 'Hungarian',
    'hu': 'Hungarian',
    'rum': 'Romanian',
    'ron': 'Romanian',
    'ro': 'Romanian',
    'bul': 'Bulgarian',
    'bg': 'Bulgarian',
    'hrv': 'Croatian',
    'hr': 'Croatian',
    'srp': 'Serbian',
    'slv': 'Slovenian',
    'sl': 'Slovenian',
    'swe': 'Swedish',
    'sv': 'Swedish',
    'nor': 'Norwegian',
    'nb': 'Norwegian',
    'no': 'Norwegian',
    'dan': 'Danish',
    'da': 'Danish',
    'fin': 'Finnish',
    'fi': 'Finnish',
    'ice': 'Icelandic',
    'is': 'Icelandic',
    'heb': 'Hebrew',
    'he': 'Hebrew',
    'ukr': 'Ukrainian',
    'uk': 'Ukrainian',
    'per': 'Persian',
    'fas': 'Persian',
    'fa': 'Persian',
    'alb': 'Albanian',
    'sqi': 'Albanian',
    'sq': 'Albanian',
    'arm': 'Armenian',
    'hye': 'Armenian',
    'hy': 'Armenian',
    'geo': 'Georgian',
    'kat': 'Georgian',
    'ka': 'Georgian',
    'aze': 'Azerbaijani',
    'az': 'Azerbaijani',
    'kaz': 'Kazakh',
    'kk': 'Kazakh',
    'cat': 'Catalan',
    'ca': 'Catalan',
    'baq': 'Basque',
    'eus': 'Basque',
    'eu': 'Basque',
    'glg': 'Galician',
    'gl': 'Galician',
    'afr': 'Afrikaans',
    'swa': 'Swahili',
    'sw': 'Swahili',
    'sin': 'Sinhala',
    'si': 'Sinhala',
    'nep': 'Nepali',
    'ne': 'Nepali',
    'mya': 'Burmese',
    'km': 'Khmer',
    'lo': 'Lao',
    'mni': 'Manipuri',
    'bos': 'Bosnian',
    'bs': 'Bosnian',
  };

  /// Display names catalogues spell differently from either map above
  /// (YIFY in particular). Same aliases the embed server applies.
  static const Map<String, String> _nameAliases = {
    'brazilian portuguese': 'Portuguese (BR)',
    'brazilian': 'Portuguese (BR)',
    'farsi/persian': 'Persian',
    'chinese (simplified)': 'Chinese',
    'chinese (traditional)': 'Chinese (Traditional)',
    'spanish (latin american)': 'Spanish (LatAm)',
    'bosnian': 'Bosnian',
    'montenegrin': 'Montenegrin',
  };

  /// Full display names, so a local file called `English.srt` maps back to the
  /// same label as the OpenSubtitles `eng` code.
  static final Map<String, String> _knownNames = {
    for (final name in _knownLanguages.values.toSet()) name.toLowerCase(): name,
  };

  static String normalizeLang(String raw) {
    // Hyphenated variants (`zh-hans`, `pt-br`) must be matched before the
    // separator normalisation below turns the hyphen into a space.
    final hyphenated = _knownLanguages[raw.trim().toLowerCase()];
    if (hyphenated != null) return hyphenated;
    // Downloaded backups are named `English_2`, `English (3)`, or
    // `en.2.srt`, so strip the trailing copy index before the lookup and put
    // it back as a human-readable suffix. This keeps several English tracks
    // distinguishable in the player's subtitle list.
    final spaced = raw
        .trim()
        .replaceAll(RegExp(r'[._-]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (spaced.isEmpty) return 'Unknown';
    final numbered = RegExp(
      r'^(.*?)\s*(?:#|copy\s*)?\(?(\d+)\)?$',
      caseSensitive: false,
    ).firstMatch(spaced);
    final base = (numbered?.group(1) ?? spaced).trim();
    final lower = base.toLowerCase();
    // Codes (`eng`) and full names (`English`) are both accepted; local files
    // are named with the display name.
    final known =
        _knownLanguages[lower] ?? _knownNames[lower] ?? _nameAliases[lower];
    if (known == null) return spaced.toUpperCase();
    return numbered == null ? known : '$known (${numbered.group(2)})';
  }
}

/// Subtitle choices persisted across sessions, mirroring the embed player's
/// own preferences (`hs.sub.*` in its localStorage):
///
/// * [lang] — the language the viewer last successfully picked. `null` =
///   never chosen (auto-pick falls back to the playback setting), `''` =
///   explicitly turned off (never auto-pick again until a track is chosen).
/// * [size] — overlay/native scale, one of [sizes].
/// * [bg] — subtitle background box on the overlay.
/// * [delayMs] — sync offset, positive = subtitles later, clamped ±10 s.
class SubtitlePreferences {
  SubtitlePreferences({
    this.lang,
    this.size = 1,
    this.bg = true,
    this.delayMs = 0,
  });

  String? lang;
  double size;
  bool bg;
  int delayMs;

  static const List<double> sizes = [0.8, 1.0, 1.25];
  static const String _kLang = 'hs.sub.lang';
  static const String _kSize = 'hs.sub.size';
  static const String _kDelay = 'hs.sub.delay';
  static const String _kBg = 'hs.sub.bg';

  static Future<SubtitlePreferences> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final size = prefs.getDouble(_kSize) ?? 1;
      return SubtitlePreferences(
        lang: prefs.getString(_kLang),
        size: sizes.contains(size) ? size : 1,
        bg: prefs.getBool(_kBg) ?? true,
        delayMs: (prefs.getInt(_kDelay) ?? 0).clamp(-10000, 10000),
      );
    } catch (_) {
      return SubtitlePreferences();
    }
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (lang == null) {
        await prefs.remove(_kLang);
      } else {
        await prefs.setString(_kLang, lang!);
      }
      await prefs.setDouble(_kSize, size);
      await prefs.setBool(_kBg, bg);
      await prefs.setInt(_kDelay, delayMs);
    } catch (_) {
      // Persistence is best-effort; the in-memory values still apply.
    }
  }

  /// Next size in the S/M/L cycle, as the embed's size button does.
  double nextSize() {
    final i = sizes.indexOf(size);
    return sizes[(i + 1) % sizes.length];
  }

  void shiftDelay(int deltaMs) {
    delayMs = (delayMs + deltaMs).clamp(-10000, 10000);
  }
}

/// The track auto-pick should start with, using the embed player's rule:
/// the saved language when one was ever chosen ('' = off → nothing), else
/// the preferred language; first matching track in list order wins.
SubtitleItem? pickAutoSubtitle(
  List<SubtitleItem> tracks, {
  String? savedLang,
  required String preferredLang,
}) {
  if (tracks.isEmpty) return null;
  if (savedLang != null && savedLang.isEmpty) return null;
  final want = (savedLang ?? preferredLang).trim().toLowerCase();
  if (want.isEmpty) return null;
  for (final track in tracks) {
    if (track.language.trim().toLowerCase() == want) return track;
    if (track.lang.trim().toLowerCase() == want) return track;
    if (SubtitleItem.normalizeLang(track.lang).trim().toLowerCase() == want) {
      return track;
    }
  }
  return null;
}

/// Picker grouping, same shape as the embed panel: external tracks grouped
/// by language (English first, then alphabetical), embedded tracks excluded
/// (the UIs list those separately), and repeated release labels numbered
/// (`Name`, `Name (2)`, …) so rows stay distinguishable.
class SubtitleGroup {
  const SubtitleGroup(this.language, this.items, this.names);

  final String language;
  final List<SubtitleItem> items;

  /// Display name per item, parallel to [items].
  final List<String> names;
}

List<SubtitleGroup> groupSubtitlesForPicker(List<SubtitleItem> items) {
  final byLang = <String, List<SubtitleItem>>{};
  for (final item in items) {
    if (item.id.startsWith('embedded:')) continue;
    byLang.putIfAbsent(item.language, () => []).add(item);
  }
  final langs = byLang.keys.toList()
    ..sort((a, b) {
      if (a == 'English') return -1;
      if (b == 'English') return 1;
      return a.compareTo(b);
    });
  return [
    for (final lang in langs)
      () {
        final groupItems = byLang[lang]!;
        final seen = <String, int>{};
        final names = <String>[];
        for (final item in groupItems) {
          var name = (item.release?.trim().isNotEmpty ?? false)
              ? item.release!.trim()
              : item.file.isNotEmpty
              ? item.file
              : item.provider.isNotEmpty
              ? item.provider
              : item.source ?? 'OpenSubtitles';
          final n = (seen[name] ?? 0) + 1;
          seen[name] = n;
          if (n > 1) name = '$name ($n)';
          names.add(name);
        }
        return SubtitleGroup(lang, groupItems, names);
      }(),
  ];
}

class SubtitleService {
  SubtitleService({Dio? dio, this.embedBase = 'https://embed.tush.my.id'})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 12),
              validateStatus: (_) => true,
              headers: const {
                'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36',
                'Accept': 'application/json,*/*',
              },
            ),
          );

  final Dio _dio;

  /// The embed server whose `/api/subs` catalogue the web embed player uses.
  /// Empty disables the embed path (local OpenSubtitles only).
  final String embedBase;

  /// Delay before re-asking a `pending` embed list (the embed client waits
  /// 4 s). Exposed for tests.
  Duration embedRefreshDelay = const Duration(seconds: 4);

  static const String _openSubtitlesBase =
      'https://opensubtitles-v3.strem.io/subtitles';
  static const String _legacyBase = 'https://rest.opensubtitles.org/search';
  static const String _legacyAgent = 'TemporaryUserAgent';
  static const int _hashChunk = 65536;

  /// Session cache: the TV opens the same title repeatedly and every open used
  /// to cost two round trips before the subtitle row could fill.
  static final Map<String, List<SubtitleItem>> _cache = {};
  static final Map<String, DateTime> _cachedAt = {};
  static const Duration _cacheTtl = Duration(minutes: 15);

  /// One retry with a short backoff. Subtitle hosts are flaky under load and a
  /// single timeout used to mean "no subtitles for this film, ever".
  Future<T?> _withRetry<T>(Future<T?> Function() call, String what) async {
    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        final value = await call();
        if (value != null) return value;
      } catch (e) {
        log('subtitles: $what attempt $attempt failed: $e');
      }
      if (attempt < 3) {
        await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
      }
    }
    return null;
  }

  /// Fetches subtitles for a title.
  ///
  /// Primary source is the embed server's `/api/subs` — the exact catalogue
  /// the web embed player shows (OpenSubtitles via Stremio v3, YIFY, Wyzie,
  /// Addic7ed, and the slow SubDL/SubSource merge), with files proxied as
  /// WebVTT. The server resolves the IMDb id from [tmdbId] when needed and
  /// answers `pending` while the slow catalogues merge; [onUpdate] is then
  /// called with the fuller list (the embed client re-asks the same way).
  ///
  /// When the embed is unreachable or has nothing, the local OpenSubtitles
  /// catalogues are used instead (legacy REST — hash-first when
  /// [localFilePath] is supplied, since only the exact file hash guarantees
  /// the timing matches the release on disk — plus the Stremio v3 addon).
  /// When [preferredLanguage] names a non-English language the embed list
  /// lacks, the local catalogues supplement just that language.
  Future<List<SubtitleItem>> fetchSubtitles({
    required String imdbId,
    required String type, // 'movie' or 'tv'
    int season = 1,
    int episode = 1,
    String? localFilePath,
    String? tmdbId,
    String? preferredLanguage,
    void Function(List<SubtitleItem> tracks)? onUpdate,
  }) async {
    final key =
        '$imdbId|${tmdbId ?? ''}|$type|$season|$episode|${localFilePath ?? ''}';
    final cached = _cache[key];
    final cachedAt = _cachedAt[key];
    if (cached != null &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < _cacheTtl) {
      return cached;
    }

    final embed = await _fetchEmbed(
      imdbId: imdbId,
      tmdbId: tmdbId,
      type: type,
      season: season,
      episode: episode,
    );
    if (embed != null && (embed.tracks.isNotEmpty || embed.pending)) {
      var result = embed.tracks;
      final prefLang = preferredLanguage != null
          ? SubtitleItem.normalizeLang(preferredLanguage)
          : null;
      if (prefLang != null &&
          prefLang != 'English' &&
          !result.any((t) => t.language == prefLang)) {
        final local = await _fetchLocalCatalogues(
          imdbId: imdbId,
          type: type,
          season: season,
          episode: episode,
          localFilePath: localFilePath,
        );
        final extra = [
          for (final t in local)
            if (t.language == prefLang && !result.any((e) => e.url == t.url)) t,
        ];
        if (extra.isNotEmpty) result = [...result, ...extra];
      }
      if (result.isNotEmpty) {
        _cache[key] = result;
        _cachedAt[key] = DateTime.now();
      }
      log(
        'subtitles: embed catalogue returned ${result.length} track(s) '
        'pending=${embed.pending} for $key',
      );
      if (embed.pending && onUpdate != null) {
        _scheduleEmbedRefresh(
          key,
          imdbId: imdbId,
          tmdbId: tmdbId,
          type: type,
          season: season,
          episode: episode,
          onUpdate: onUpdate,
          triesLeft: 2,
        );
      }
      return result;
    }

    final list = await _fetchLocalCatalogues(
      imdbId: imdbId,
      type: type,
      season: season,
      episode: episode,
      localFilePath: localFilePath,
    );
    if (list.isNotEmpty) {
      _cache[key] = list;
      _cachedAt[key] = DateTime.now();
    }
    return list;
  }

  /// One embed-catalogue lookup. Null = embed unreachable/empty answer we
  /// should not trust over the local catalogues.
  Future<({List<SubtitleItem> tracks, bool pending})?> _fetchEmbed({
    required String imdbId,
    required String? tmdbId,
    required String type,
    required int season,
    required int episode,
  }) async {
    if (embedBase.isEmpty) return null;
    if (imdbId.isEmpty && (tmdbId == null || tmdbId.isEmpty)) return null;
    try {
      final query = <String, String>{
        'imdb': imdbId,
        'type': type,
        if (tmdbId != null && tmdbId.isNotEmpty) 'tmdb': tmdbId,
        if (type == 'tv') ...{'season': '$season', 'episode': '$episode'},
      };
      final res = await _withRetry(
        () => _dio.get<Map<String, dynamic>>(
          '$embedBase/api/subs',
          queryParameters: query,
        ),
        'embed-subs',
      );
      if (res == null || res.statusCode != 200 || res.data == null) {
        return null;
      }
      final raw = (res.data!['tracks'] as List?) ?? const [];
      final tracks = <SubtitleItem>[];
      final seen = <String>{};
      for (final item in raw) {
        if (item is! Map) continue;
        var url = item['url']?.toString() ?? '';
        if (url.isEmpty || !seen.add(url)) continue;
        if (url.startsWith('/')) {
          url = '$embedBase$url';
        } else if (!url.startsWith('http')) {
          continue;
        }
        final lang = item['lang']?.toString() ?? 'en';
        final language =
            (item['language']?.toString().trim().isNotEmpty ?? false)
            ? item['language'].toString().trim()
            : SubtitleItem.normalizeLang(lang);
        final release = item['release']?.toString().trim() ?? '';
        final file = item['file']?.toString().trim() ?? '';
        final provider = item['provider']?.toString().trim() ?? '';
        tracks.add(
          SubtitleItem(
            id: item['id']?.toString() ?? url,
            lang: lang,
            language: language,
            url: url,
            release: release.isNotEmpty
                ? release
                : (file.isNotEmpty ? file : null),
            file: file,
            source: provider.isNotEmpty ? provider : 'OpenSubtitles',
            provider: provider,
          ),
        );
      }
      return (tracks: tracks, pending: res.data!['pending'] == true);
    } catch (e) {
      log('subtitles: embed catalogue failed: $e');
      return null;
    }
  }

  /// The embed server merges its slow catalogues (SubDL/SubSource) after
  /// answering; re-ask twice, 4 s apart, and hand the fuller list back —
  /// the same cadence the embed web client uses.
  void _scheduleEmbedRefresh(
    String key, {
    required String imdbId,
    required String? tmdbId,
    required String type,
    required int season,
    required int episode,
    required void Function(List<SubtitleItem> tracks) onUpdate,
    required int triesLeft,
  }) {
    Timer(embedRefreshDelay, () async {
      final embed = await _fetchEmbed(
        imdbId: imdbId,
        tmdbId: tmdbId,
        type: type,
        season: season,
        episode: episode,
      );
      if (embed == null) return;
      final previous = _cache[key];
      final changed =
          previous == null ||
          previous.length != embed.tracks.length ||
          !embed.tracks.every((t) => previous.any((e) => e.id == t.id));
      if (changed && embed.tracks.isNotEmpty) {
        _cache[key] = embed.tracks;
        _cachedAt[key] = DateTime.now();
        onUpdate(embed.tracks);
      }
      if (embed.pending && triesLeft > 1) {
        _scheduleEmbedRefresh(
          key,
          imdbId: imdbId,
          tmdbId: tmdbId,
          type: type,
          season: season,
          episode: episode,
          onUpdate: onUpdate,
          triesLeft: triesLeft - 1,
        );
      }
    });
  }

  /// The pre-embed catalogues: legacy OpenSubtitles REST plus the Stremio
  /// v3 addon, grouped with hash matches first. Used as the fallback when
  /// the embed catalogue has nothing, and for downloads that need a local
  /// file hash.
  Future<List<SubtitleItem>> _fetchLocalCatalogues({
    required String imdbId,
    required String type,
    required int season,
    required int episode,
    String? localFilePath,
  }) async {
    if (imdbId.isEmpty) return const [];

    final results = <SubtitleItem>[];

    // 1. Hash / IMDB matches with release names, from the legacy REST API.
    //    These are usually better synced and carry the source release name.
    results.addAll(
      await _withRetry(
            () => _fetchLegacy(
              imdbId: imdbId,
              type: type,
              season: season,
              episode: episode,
              localFilePath: localFilePath,
            ),
            'legacy',
          ) ??
          const [],
    );

    // 2. Stremio's OpenSubtitles v3 addon (all languages, no key).
    final targetId = type == 'tv' ? '$imdbId:$season:$episode' : imdbId;
    final url =
        '$_openSubtitlesBase/${type == 'tv' ? 'series' : 'movie'}/$targetId.json';

    try {
      final res = await _withRetry(
        () => _dio.get<Map<String, dynamic>>(url),
        'opensubtitles-v3',
      );
      if (res != null && res.statusCode == 200 && res.data != null) {
        final raw = (res.data!['subtitles'] as List?) ?? const [];
        final seenUrls = {for (final item in results) item.url};
        for (final item in raw) {
          if (item is Map<String, dynamic>) {
            final subUrl = item['url']?.toString() ?? '';
            final lang = item['lang']?.toString() ?? 'en';
            final id = item['id']?.toString() ?? subUrl;
            if (subUrl.isNotEmpty && seenUrls.add(subUrl)) {
              results.add(
                SubtitleItem(
                  id: id,
                  lang: lang,
                  language: SubtitleItem.normalizeLang(lang),
                  url: subUrl,
                  source: 'OpenSubtitles',
                ),
              );
            }
          }
        }
      }
    } catch (e) {
      log('subtitles: error fetching from OpenSubtitles v3: $e');
    }

    // Keep hash matches first inside each language, then the most downloaded,
    // and cap the list so "download all" stays a reasonable backup set.
    final grouped = <String, List<SubtitleItem>>{};
    for (final item in results) {
      final bucket = grouped.putIfAbsent(item.language, () => []);
      if (bucket.length >= 8) continue;
      if (bucket.any((existing) => existing.url == item.url)) continue;
      bucket.add(item);
    }
    for (final bucket in grouped.values) {
      bucket.sort((a, b) {
        if (a.hashMatch != b.hashMatch) return a.hashMatch ? -1 : 1;
        return (b.downloads ?? 0).compareTo(a.downloads ?? 0);
      });
    }

    final list = [for (final bucket in grouped.values) ...bucket];
    log('subtitles: loaded ${list.length} subtitles for $targetId');
    return list;
  }

  Future<List<SubtitleItem>> _fetchLegacy({
    required String imdbId,
    required String type,
    required int season,
    required int episode,
    String? localFilePath,
  }) async {
    final numeric = imdbId.replaceFirst(
      RegExp(r'^tt', caseSensitive: false),
      '',
    );
    if (numeric.isEmpty) return const [];

    String? hash;
    if (localFilePath != null && localFilePath.isNotEmpty) {
      try {
        hash = await movieHash(File(localFilePath));
      } catch (e) {
        log('subtitles: movie hash failed: $e');
      }
    }

    final searches = <({String query, bool hashMatch})>[
      if (hash != null) (query: 'moviehash-$hash', hashMatch: true),
      (
        query: type == 'tv'
            ? 'episode-$numeric-$season-$episode'
            : 'imdbid-$numeric',
        hashMatch: false,
      ),
    ];

    final seen = <String>{};
    final items = <SubtitleItem>[];
    for (final search in searches) {
      try {
        final uri = Uri.parse('$_legacyBase/${search.query}/sublanguageid-eng');
        final res = await _dio.get<dynamic>(
          uri.toString(),
          options: Options(
            headers: const {
              'User-Agent': _legacyAgent,
              'X-User-Agent': _legacyAgent,
            },
          ),
        );
        final data = res.data;
        if (res.statusCode != 200 || data is! List) continue;

        for (final raw in data) {
          if (raw is! Map) continue;
          final link = raw['SubDownloadLink']?.toString() ?? '';
          if (link.isEmpty || !seen.add(link)) continue;
          final language = SubtitleItem.normalizeLang(
            raw['SubLanguageID']?.toString() ??
                raw['ISO639']?.toString() ??
                raw['LanguageName']?.toString() ??
                'en',
          );
          items.add(
            SubtitleItem(
              id: raw['IDSubtitleFile']?.toString() ?? link,
              lang: (raw['ISO639'] ?? raw['SubLanguageID'] ?? 'en').toString(),
              language: language,
              url: link.replaceFirst('http://', 'https://'),
              release: (raw['MovieReleaseName'] ?? raw['SubFileName'])
                  ?.toString()
                  .trim(),
              source: search.hashMatch ? 'OpenSubtitles Hash' : 'OpenSubtitles',
              downloads: int.tryParse(raw['SubDownloadsCnt']?.toString() ?? ''),
              hashMatch:
                  search.hashMatch &&
                  (raw['MatchedBy']?.toString() == 'moviehash'),
              hearingImpaired: raw['SubHearingImpaired']?.toString() == '1',
            ),
          );
          if (items.length >= 20) break;
        }
      } catch (e) {
        log('subtitles: legacy search ${search.query} failed: $e');
      }
    }
    return items;
  }

  /// OpenSubtitles movie hash: 64-bit sum of the first/last 64 KiB read as
  /// little-endian words, plus the file size.
  static Future<String?> movieHash(File file) async {
    if (!await file.exists()) return null;
    final size = await file.length();
    if (size < _hashChunk * 2) return null;

    var low = 0;
    var high = 0;
    void add32(int value) {
      final sum = low + value;
      low = sum & 0xFFFFFFFF;
      high = (high + (sum >> 32)) & 0xFFFFFFFF;
    }

    void addBytes(Uint8List bytes) {
      final data = ByteData.sublistView(bytes);
      for (var i = 0; i + 8 <= bytes.length; i += 8) {
        final lo = data.getUint32(i, Endian.little);
        final hi = data.getUint32(i + 4, Endian.little);
        // The algorithm only keeps 64 bits; the final carry is discarded.
        final sum = low + lo;
        low = sum & 0xFFFFFFFF;
        final highSum = high + hi + (sum >> 32);
        high = highSum & 0xFFFFFFFF;
      }
    }

    final raf = await file.open();
    try {
      addBytes(await raf.read(_hashChunk));
      await raf.setPosition(size - _hashChunk);
      addBytes(await raf.read(_hashChunk));
    } finally {
      await raf.close();
    }
    add32(size & 0xFFFFFFFF);
    high = (high + (size ~/ 0x100000000)) & 0xFFFFFFFF;

    return high.toRadixString(16).padLeft(8, '0') +
        low.toRadixString(16).padLeft(8, '0');
  }

  /// Downloads a subtitle file from [url] and writes it to [targetPath].
  /// Handles gzip decompression if the file is compressed.
  Future<File?> downloadSubtitleFile({
    required String url,
    required String targetPath,
  }) async {
    try {
      final res = await _dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: const {
            'User-Agent': _legacyAgent,
            'X-User-Agent': _legacyAgent,
          },
        ),
      );
      if (res.statusCode == 200 && res.data != null) {
        var bytes = res.data!;
        if (bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b) {
          try {
            bytes = gzip.decode(bytes);
          } catch (_) {}
        }
        final file = File(targetPath);
        await file.writeAsBytes(bytes);
        log('subtitles: saved subtitle file to $targetPath');
        return file;
      }
    } catch (e) {
      log('subtitles: failed to download subtitle file from $url: $e');
    }
    return null;
  }
}
