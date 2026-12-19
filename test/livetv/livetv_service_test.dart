import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/livetv_service.dart';

void main() {
  final svc = LivetvService();

  group('LivetvService.parseRss', () {
    const sample = '''
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0"><channel>
  <item>
    <title>Udinese – Fiorentina</title>
    <link>http://livetv.sx/en/eventinfo/676111033__/?x=1</link>
    <description>Football. Italy. Serie A</description>
    <pubDate>Sun, 29 Nov 2026 12:30:00 +0000</pubDate>
  </item>
  <item>
    <title>Arsenal - Manchester City</title>
    <link>https://livetv.sx/enx/eventinfo/676935288_arsenal_man_city/</link>
    <description>Basketball. NBA</description>
    <pubDate>Sun, 29 Nov 2026 17:30:00 +0000</pubDate>
  </item>
  <item>
    <title>Broken no link</title>
    <description>Football. X</description>
    <pubDate>Sun, 29 Nov 2026 10:00:00 +0000</pubDate>
  </item>
</channel></rss>
''';

    test('extracts eid, teams, category, league', () {
      final items = svc.parseRss(sample);
      expect(items.length, 2);

      final a = items[0];
      expect(a.id, '676111033');
      expect(a.rawSourceKey, 'livetv|676111033');
      expect(a.homeTeam, 'Udinese');
      expect(a.awayTeam, 'Fiorentina');
      expect(a.category, 'football');
      expect(a.league, 'Italy. Serie A');
      expect(a.timestampSeconds, greaterThan(0));

      final b = items[1];
      expect(b.id, '676935288');
      expect(b.homeTeam, 'Arsenal');
      expect(b.awayTeam, 'Manchester City');
      expect(b.category, 'basketball');
      expect(b.league, 'NBA');
    });
  });

  group('LivetvService.parsePlayerCodes', () {
    test('extracts tvope codes and sorts HLS types first', () {
      const html = '''
OnClick="show_webplayer('acestream', 'deadbeef', 1, 2, 11, 1, 'en'); return false;"
OnClick="show_webplayer('tvope', '265115', 676111033, 3096957, 11, 1, 'en'); return false;"
href="/webplayer2.php?t=tvope&c=265374&lang=en"
OnClick="show_webplayer('tvope', '265374', 676111033, 3096099, 11, 1, 'en'); return false;"
OnClick="show_webplayer('alieztv', '237230', 676111033, 2962858, 11, 1, 'en'); return false;"
''';
      final codes = svc.parsePlayerCodes(html);
      expect(codes, contains(('tvope', '265115')));
      expect(codes, contains(('tvope', '265374')));
      expect(codes, contains(('alieztv', '237230')));
      expect(codes.where((c) => c.$1 == 'tvope').length, 2);

      // HLS types sorted before acestream
      expect(codes.first.$1, isNot('acestream'));
      final aceIndex = codes.indexWhere((c) => c.$1 == 'acestream');
      final tvIndex = codes.indexWhere((c) => c.$1 == 'tvope');
      expect(tvIndex, lessThan(aceIndex));
    });

    test('dedupes repeated show_webplayer pairs', () {
      const html = '''
OnClick="show_webplayer('tvope', '265115', 1, 2, 11, 1, 'en');"
OnClick="show_webplayer('tvope', '265115', 1, 2, 11, 1, 'en');"
''';
      final codes = svc.parsePlayerCodes(html);
      expect(codes.length, 1);
    });
  });

  group('LivetvService.parseLiveIds', () {
    test('picks event ids marked with live.gif', () {
      const html = '''
<table>
 <tr>
  <td><a class="live" href="/enx/eventinfo/676111033__/">Udinese – Fiorentina</a>
      <br><img src="//cdn.livetv-924.me/img/live.gif"><br>
      <span class="evdesc">12:30</span></td>
 </tr>
 <tr>
  <td><a class="live" href="/enx/eventinfo/676190884__/">Everton – Liverpool</a>
      <br><img src="//cdn.livetv-924.me/img/live.gif"><br>
      <span class="evdesc">13:00</span></td>
 </tr>
 <tr>
  <td><a class="live" href="/enx/eventinfo/999999999__/">Not live yet</a>
      <br><span class="evdesc">Tomorrow</span></td>
 </tr>
</table>
''';
      final ids = svc.parseLiveIds(html);
      expect(ids, contains('676111033'));
      expect(ids, contains('676190884'));
      expect(ids, isNot(contains('999999999')));
    });
  });

  group('LivetvService.parseUpcomingHtml', () {
    test('builds events with title, time, league, live', () {
      const html = '''
<table>
 <td><a class="live" href="/enx/eventinfo/676111033__/">Udinese – Fiorentina</a>
 <br><img src="//cdn.livetv-924.me/img/live.gif"><br>
 <span class="evdesc">29 November at 12:30<br>(Italy. Serie A)</span></td>
 <td><a class="live" href="/enx/eventinfo/676935288_a_b/">Arsenal – Manchester City</a>
 <br><span class="evdesc">29 November at 17:30<br>(England. Premier League)</span></td>
</table>
''';
      final items = svc.parseUpcomingHtml(html);
      expect(items.length, 2);

      final live = items.firstWhere((e) => e.id == '676111033');
      expect(live.isLive, isTrue);
      expect(live.title, contains('Udinese'));
      expect(live.homeTeam, 'Udinese');
      expect(live.awayTeam, 'Fiorentina');
      expect(live.league, 'Italy. Serie A');
      expect(live.timestampSeconds, greaterThan(0));
      expect(live.rawSourceKey, 'livetv|676111033');

      final soon = items.firstWhere((e) => e.id == '676935288');
      expect(soon.isLive, isFalse);
      expect(soon.league, 'England. Premier League');
    });
  });

  group('LivetvService.parseEmbedUrl', () {
    test('picks the p2p iframe for this channel code', () {
      const html = '''
<script src="https://emb.apl719.online/export/ltv_popup.php"></script>
<iframe src="//emb.tvp26.xyz/p2p/?id=269469" width="700" height="480">no iframe</iframe>
''';
      final u = svc.parseEmbedUrl(html, '269469');
      expect(u, 'https://emb.tvp26.xyz/p2p/?id=269469');
    });

    test('returns null when no p2p iframe', () {
      expect(svc.parseEmbedUrl('<html></html>', '1'), isNull);
    });
  });

  group('LivetvService.parsePlayerChannels', () {
    test('captures lid/ci/si for webplayer2', () {
      const html = '''
OnClick="show_webplayer('tvope', '269469', 712717248, 3093248, 142, 27, 'en'); return false;"
''';
      final ch = svc.parsePlayerChannels(html);
      expect(ch.length, 1);
      expect(ch.first.type, 'tvope');
      expect(ch.first.code, '269469');
      expect(ch.first.eid, '712717248');
      expect(ch.first.lid, '3093248');
      expect(ch.first.ci, '142');
      expect(ch.first.si, '27');
    });
  });
}
