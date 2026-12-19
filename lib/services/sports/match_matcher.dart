/// Cross-provider match deduplication & priority merging, ported from
/// `urban-octo-carnival-main/sport/match-matcher.js`.
library;

import 'dart:math' as math;

import '../../models/sports/sports_models.dart';

class _MatchFeature {
  const _MatchFeature({
    required this.entry,
    required this.sport,
    required this.qualifiers,
    required this.ts,
    required this.sides,
    required this.titleTokens,
  });

  final UnifiedProviderEntry entry;
  final String sport;
  final String qualifiers;
  final int ts;
  final List<List<String>>? sides;
  final List<String> titleTokens;
}

class _MatchGroup {
  _MatchGroup({required this.rep, required this.providers});

  final _MatchFeature rep;
  final List<UnifiedProviderEntry> providers;
}

class MatchMatcher {
  static const Map<String, String> _aliases = {
    'man utd': 'manchester united',
    'man united': 'manchester united',
    'man city': 'manchester city',
    'psg': 'paris saint germain',
    'paris sg': 'paris saint germain',
    'ws wanderers': 'western sydney wanderers',
    'spurs': 'tottenham hotspur',
    'tottenham': 'tottenham hotspur',
    'wolves': 'wolverhampton wanderers',
    'wolverhampton': 'wolverhampton wanderers',
    'inter': 'inter milan',
    'internazionale': 'inter milan',
    'ac milan': 'milan',
    'atletico': 'atletico madrid',
    'atleti': 'atletico madrid',
    'barca': 'barcelona',
    'bayern': 'bayern munich',
    'bayern munchen': 'bayern munich',
    'dortmund': 'borussia dortmund',
    'bvb': 'borussia dortmund',
    'gladbach': 'borussia monchengladbach',
    'leverkusen': 'bayer leverkusen',
    'rb leipzig': 'leipzig',
    'real': 'real madrid',
    'la lakers': 'los angeles lakers',
    'la clippers': 'los angeles clippers',
    'ny knicks': 'new york knicks',
    'ny yankees': 'new york yankees',
    'ny mets': 'new york mets',
    'ny giants': 'new york giants',
    'ny jets': 'new york jets',
    'okc': 'oklahoma city thunder',
    'gsw': 'golden state warriors',
    'philly': 'philadelphia 76ers',
    'sixers': 'philadelphia 76ers',
  };

  static const Set<String> _noiseTokens = {
    'fc', 'cf', 'sc', 'ac', 'afc', 'cfc', 'fk', 'sk', 'sv', 'tsv',
    'bc', 'bk', 'as', 'ss', 'cd', 'ud', 'rc', 'rcd', 'ca', 'club',
    'the', 'de', 'la', 'el', 'al', 'united',
  };

  static final List<({String tag, RegExp re})> _squadQualifiers = [
    (
      tag: 'women',
      re: RegExp(
        r'\b(women|woman|ladies|feminin[ae]?|femenil|frauen|w)\b',
        caseSensitive: false,
      ),
    ),
    (tag: 'u23', re: RegExp(r'\bu-?23\b', caseSensitive: false)),
    (tag: 'u21', re: RegExp(r'\bu-?21\b', caseSensitive: false)),
    (tag: 'u20', re: RegExp(r'\bu-?20\b', caseSensitive: false)),
    (tag: 'u19', re: RegExp(r'\bu-?19\b', caseSensitive: false)),
    (tag: 'u18', re: RegExp(r'\bu-?18\b', caseSensitive: false)),
    (tag: 'b', re: RegExp(r'\b(b|ii|2|reserves?)\b', caseSensitive: false)),
  ];

  static final _diacriticsRe = RegExp(r'[\u0300-\u036f]');
  static final _aposRe = RegExp(r"['’`.]");
  static final _nonAlnumRe = RegExp(r'[^a-z0-9\s-]');
  static final _wsRe = RegExp(r'\s+');
  static final _vsHintRe = RegExp(r'\bvs\.?\b|\bv\.\b|@', caseSensitive: false);
  static final _vsSplitRe = RegExp(
    r'\s+(?:vs\.?|v\.?|@|at)\s+|\s+-\s+',
    caseSensitive: false,
  );
  static final _footballLeagueRe = RegExp(
    r'\b(nfl|ncaa|college football|cfl|xfl|ufl|super bowl)\b',
  );

  static String normalizeSport(String category, [String league = '']) {
    final c = category.toLowerCase().trim();
    final l = league.toLowerCase();
    if (c == 'football') {
      return _footballLeagueRe.hasMatch(l) ? 'football' : 'soccer';
    }
    if (c == 'soccer' || c == 'futbol' || c == 'futsal') return 'soccer';
    if (c == 'american-football' || c == 'american football' || c == 'nfl') {
      return 'football';
    }
    if (c == 'basketball' || c == 'nba' || c == 'wnba' || c == 'euroleague') {
      return 'basketball';
    }
    if (c == 'hockey' ||
        c == 'ice-hockey' ||
        c == 'ice hockey' ||
        c == 'nhl') {
      return 'hockey';
    }
    if (c == 'tennis' || c == 'atp' || c == 'wta') return 'tennis';
    if (c == 'combat' ||
        c == 'mma' ||
        c == 'ufc' ||
        c == 'boxing' ||
        c == 'fight' ||
        c == 'wrestling') {
      return 'combat';
    }
    if (c == 'baseball' || c == 'mlb') return 'baseball';
    if (c == 'racing' ||
        c == 'motor-sports' ||
        c == 'motorsport' ||
        c == 'f1' ||
        c == 'formula 1' ||
        c == 'motogp' ||
        c == 'nascar') {
      return 'racing';
    }
    if (c == 'cricket') return 'cricket';
    if (c == 'volleyball') return 'volleyball';
    if (c == 'rugby') return 'rugby';
    if (c == 'golf') return 'golf';
    if (c == 'darts') return 'darts';
    if (c == 'handball') return 'handball';
    if (c == 'table-tennis') return 'table-tennis';
    return c.isNotEmpty ? c : 'other';
  }

  static String _extractQualifiers(String text) {
    final out = <String>[];
    for (final q in _squadQualifiers) {
      if (q.re.hasMatch(text)) out.add(q.tag);
    }
    out.sort();
    return out.join('|');
  }

  static String cleanText(String raw) {
    var s = raw
        .replaceAll(_diacriticsRe, '')
        .toLowerCase()
        .replaceAll(_aposRe, '')
        .replaceAll(_nonAlnumRe, ' ')
        .replaceAll(_wsRe, ' ')
        .trim();

    final direct = _aliases[s];
    if (direct != null) return direct;
    for (final entry in _aliases.entries) {
      final pattern = entry.key.replaceAll(' ', r'\s+');
      s = s.replaceAll(RegExp('\\b$pattern\\b'), entry.value);
    }
    return s.replaceAll(_wsRe, ' ').trim();
  }

  static List<String> tokenize(String raw) {
    final cleaned = cleanText(raw);
    if (cleaned.isEmpty) return const [];
    final rawTokens = cleaned.split(_wsRe).where((t) => t.isNotEmpty).toList();
    final filtered = rawTokens
        .where((t) => !_noiseTokens.contains(t))
        .toList();
    return filtered.isNotEmpty ? filtered : rawTokens;
  }

  static List<String>? _extractSides(SportEventItem ev) {
    if (ev.homeTeam.trim().isNotEmpty && ev.awayTeam.trim().isNotEmpty) {
      return [ev.homeTeam.trim(), ev.awayTeam.trim()];
    }
    var name = ev.title.trim();
    final colonIdx = name.indexOf(':');
    if (colonIdx > 0 &&
        colonIdx < 28 &&
        _vsHintRe.hasMatch(name.substring(colonIdx + 1))) {
      name = name.substring(colonIdx + 1).trim();
    }
    final parts = name
        .split(_vsSplitRe)
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.length == 2) return parts;
    return null;
  }

  static Set<String> _bigrams(String str) {
    final s = str.replaceAll(_wsRe, '');
    final set = <String>{};
    for (var i = 0; i < s.length - 1; i++) {
      set.add(s.substring(i, i + 2));
    }
    return set;
  }

  static double simTokens(List<String> tokA, List<String> tokB) {
    if (tokA.isEmpty || tokB.isEmpty) return 0;
    final setA = tokA.toSet();
    final setB = tokB.toSet();
    var inter = 0;
    for (final t in setA) {
      if (setB.contains(t)) inter++;
    }
    final union = <String>{...setA, ...setB}.length;
    final jaccard = union > 0 ? inter / union : 0.0;
    final minLen = math.min(setA.length, setB.length);
    final containment = minLen > 0 ? inter / minLen : 0.0;

    final strA = tokA.join();
    final strB = tokB.join();
    var dice = 0.0;
    if (strA == strB) {
      dice = 1.0;
    } else if (strA.length >= 2 && strB.length >= 2) {
      final bgA = _bigrams(strA);
      final bgB = _bigrams(strB);
      var bgInter = 0;
      for (final b in bgA) {
        if (bgB.contains(b)) bgInter++;
      }
      if (bgA.isNotEmpty || bgB.isNotEmpty) {
        dice = (2 * bgInter) / (bgA.length + bgB.length);
      }
    }

    final strongContainment =
        (inter >= 1 && minLen >= 1) ? containment * 0.92 : 0.0;
    return math.max(jaccard, math.max(strongContainment, dice));
  }

  static _MatchFeature _buildFeature(UnifiedProviderEntry entry) {
    final ev = entry.event;
    final sport = normalizeSport(ev.category, ev.league);
    final sides = _extractSides(ev);
    final qualSource = sides != null
        ? '${sides[0]} ${sides[1]} ${ev.league}'
        : '${ev.title} ${ev.league}';
    return _MatchFeature(
      entry: entry,
      sport: sport,
      qualifiers: _extractQualifiers(qualSource),
      ts: ev.timestampSeconds > 0 ? ev.timestampSeconds : 0,
      sides: sides != null ? [tokenize(sides[0]), tokenize(sides[1])] : null,
      titleTokens: tokenize(ev.title),
    );
  }

  static bool _isSameMatch(_MatchFeature a, _MatchFeature b) {
    if (a.sport != 'other' && b.sport != 'other' && a.sport != b.sport) {
      return false;
    }
    if (a.qualifiers != b.qualifiers) return false;

    if (a.ts > 0 && b.ts > 0) {
      final maxGap = (a.sides != null && b.sides != null) ? 10800 : 14400;
      if ((a.ts - b.ts).abs() > maxGap) return false;
    }

    if (a.sides != null && b.sides != null) {
      final s11 = simTokens(a.sides![0], b.sides![0]);
      final s22 = simTokens(a.sides![1], b.sides![1]);
      final directMin = math.min(s11, s22);
      final directAvg = (s11 + s22) / 2;

      final s12 = simTokens(a.sides![0], b.sides![1]);
      final s21 = simTokens(a.sides![1], b.sides![0]);
      final swapMin = math.min(s12, s21);
      final swapAvg = (s12 + s21) / 2;

      final bestMin = math.max(directMin, swapMin);
      final bestAvg = math.max(directAvg, swapAvg);
      return bestMin >= 0.60 && bestAvg >= 0.72;
    }

    if (a.sides == null && b.sides == null) {
      return simTokens(a.titleTokens, b.titleTokens) >= 0.75;
    }

    return false;
  }

  static bool _isHttpUrl(String? u) =>
      u != null && (u.startsWith('http://') || u.startsWith('https://'));

  /// Merges events from all 5 providers in strict priority order:
  /// 1. SportsBite -> 2. RB Live -> 3. LiveTV -> 4. StreamFree -> 5. PPV
  static List<UnifiedSportEvent> merge({
    List<SportEventItem> sportsbite = const [],
    List<SportEventItem> rbLive = const [],
    List<SportEventItem> livetv = const [],
    List<SportEventItem> streamed = const [],
    List<SportEventItem> ppv = const [],
  }) {
    final ordered = <_MatchFeature>[
      for (final e in sportsbite)
        _buildFeature(
          UnifiedProviderEntry(server: SportsServer.sportsbite, event: e),
        ),
      for (final e in rbLive)
        _buildFeature(
          UnifiedProviderEntry(server: SportsServer.rbLive, event: e),
        ),
      for (final e in livetv)
        _buildFeature(
          UnifiedProviderEntry(server: SportsServer.livetv, event: e),
        ),
      for (final e in streamed)
        _buildFeature(
          UnifiedProviderEntry(server: SportsServer.streamed, event: e),
        ),
      for (final e in ppv)
        _buildFeature(
          UnifiedProviderEntry(server: SportsServer.ppv, event: e),
        ),
    ];

    final groups = <_MatchGroup>[];
    for (final feat in ordered) {
      _MatchGroup? target;
      for (final g in groups) {
        if (g.providers.any((p) => p.server == feat.entry.server)) continue;
        if (_isSameMatch(g.rep, feat)) {
          target = g;
          break;
        }
      }
      if (target == null) {
        groups.add(_MatchGroup(rep: feat, providers: [feat.entry]));
      } else {
        target.providers.add(feat.entry);
      }
    }

    final merged = <UnifiedSportEvent>[];
    for (var idx = 0; idx < groups.length; idx++) {
      final g = groups[idx];
      final evs = [for (final p in g.providers) p.event];
      final withTeams = evs.where((e) => e.hasTeams).firstOrNull;
      final t1Logo = evs
          .map((e) => e.homeTeamBadge)
          .firstWhere(_isHttpUrl, orElse: () => withTeams?.homeTeamBadge);
      final t2Logo = evs
          .map((e) => e.awayTeamBadge)
          .firstWhere(_isHttpUrl, orElse: () => withTeams?.awayTeamBadge);
      final poster = evs
          .map((e) => e.poster)
          .firstWhere(_isHttpUrl, orElse: () => withTeams?.poster);
      final league = evs
          .map((e) => e.league)
          .firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
      final isLive = evs.any((e) => e.isLive);
      final validTimes = [
        for (final e in evs)
          if (e.timestampSeconds > 0) e.timestampSeconds,
      ];
      final ts = validTimes.isEmpty ? 0 : validTimes.reduce(math.min);

      merged.add(
        UnifiedSportEvent(
          id: 'u|$idx|${g.providers.map((p) => p.key).join("+")}',
          title: withTeams?.title ?? evs.first.title,
          category: g.rep.sport,
          league: league,
          timestampSeconds: ts,
          isLive: isLive,
          homeTeam: withTeams?.homeTeam ?? '',
          awayTeam: withTeams?.awayTeam ?? '',
          homeTeamBadge: t1Logo,
          awayTeamBadge: t2Logo,
          poster: poster,
          providers: List<UnifiedProviderEntry>.unmodifiable(g.providers),
        ),
      );
    }

    merged.sort((a, b) {
      if (a.isLive != b.isLive) return a.isLive ? -1 : 1;
      final bySources = b.sourceCount.compareTo(a.sourceCount);
      if (bySources != 0) return bySources;
      if (a.timestampSeconds > 0 && b.timestampSeconds > 0) {
        return a.timestampSeconds.compareTo(b.timestampSeconds);
      }
      if (a.timestampSeconds > 0) return -1;
      if (b.timestampSeconds > 0) return 1;
      return a.title.compareTo(b.title);
    });

    return merged;
  }
}
