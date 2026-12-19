import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';
import 'package:tmovies_flutter/services/sports/rblive_proto.dart';

import 'rblive_fixtures.dart';

Uint8List _fixture(String name) => File('test/fixtures/$name').readAsBytesSync();

void main() {
  group('envelope', () {
    test('decodes code/message/data from the live list response', () {
      final env = RbEnvelope.decode(_fixture('rblive_live_list.bin'));
      expect(env.ok, isTrue);
      expect(env.data, isNotEmpty);
    });

    test('garbage does not throw', () {
      final env = RbEnvelope.decode(Uint8List.fromList([0xFF, 0xFF, 0xFF]));
      expect(env.ok, isFalse);
      expect(env.data, isEmpty);
    });
  });

  group('match list', () {
    late List<RbMatch> matches;

    setUpAll(() {
      final env = RbEnvelope.decode(_fixture('rblive_live_list.bin'));
      matches = [
        for (final block in pbMessages(pbDecode(env.data), 1))
          if (RbMatch.fromFields(block) case final m?) m,
      ];
    });

    test('parses all five captured matches', () {
      expect(matches, hasLength(5));
    });

    test('title, id, sportType and kickoff come through', () {
      final first = matches.first;
      expect(first.id, greaterThan(0));
      expect(first.title, contains('vs'));
      expect(first.sportType, greaterThan(0));
      expect(first.startMs, greaterThan(1600000000000));
    });

    test('league and team blocks are read', () {
      // The fixture is the first five matches of the live football list.
      final withLeague = matches.where((m) => m.league.isNotEmpty);
      expect(withLeague, isNotEmpty, reason: 'no league names parsed');
      final withTeams = matches.where((m) => m.homeName.isNotEmpty);
      expect(withTeams, isNotEmpty, reason: 'no team names parsed');
      expect(withTeams.first.awayName, isNotEmpty);
    });

    test('a match with no team blocks still parses (title only)', () {
      final m = RbMatch.fromBytes(
        Uint8List.fromList(
          matchBlock(id: 42, sportType: 1, startMs: 1700000000000, title: 'A vs B'),
        ),
      );
      expect(m, isNotNull);
      expect(m!.title, 'A vs B');
      expect(m.homeName, '');
      expect(m.noFeeds, isFalse);
    });

    test('a message without a matchId is rejected', () {
      expect(RbMatch.fromBytes(Uint8List.fromList(pbStr(30, 'no id'))), isNull);
    });
  });

  group('match detail', () {
    late List<RbStream> streams;

    setUpAll(() {
      final env = RbEnvelope.decode(_fixture('rblive_match_detail.bin'));
      streams = RbStream.listFromData(env.data);
    });

    test('parses every feed of the captured match', () {
      expect(streams, hasLength(11));
      expect(streams.map((s) => s.id).toSet(), hasLength(11));
    });

    test('names and siteType are read', () {
      expect(streams.map((s) => s.name), contains('1X EN'));
      expect(streams.every((s) => s.siteType > 0), isTrue);
      expect(streams.every((s) => s.name.isNotEmpty), isTrue);
    });

    test('url is empty in this response (it only arrives from stream/detail)', () {
      expect(streams.every((s) => s.cipherUrl.isEmpty), isTrue);
    });
  });

  group('stream detail', () {
    test('decodes the address and reads the session header', () {
      final body = _fixture('rblive_stream_detail.bin');
      final detail = RbStreamDetail.decode(body, const {
        'rb-session': 'c3f0268e-e091-46f1-9536-bc0bd795ebd5-2400:9800:6032',
      });
      expect(detail.session, startsWith('c3f0268e'));
      expect(detail.stream, isNotNull);
      final url = decodeStreamUrl(detail.stream!.cipherUrl);
      expect(url, 'http://play.10xstm2.top/hedy/sx_893121/index.m3u8');
    });

    test('missing session header is not fatal', () {
      final detail = RbStreamDetail.decode(_fixture('rblive_stream_detail.bin'), const {});
      expect(detail.session, '');
      expect(detail.stream, isNotNull);
    });
  });

  group('normalizeLogo', () {
    test('handles all three shapes the API uses', () {
      expect(
        normalizeLogo('https://logos1.tcrbg61levl.cfd/a.png'),
        'https://logos1.tcrbg61levl.cfd/a.png',
      );
      expect(
        normalizeLogo('/logos1.tcrbg61levl.cfd/a.png'),
        'https://logos1.tcrbg61levl.cfd/a.png',
      );
      expect(
        normalizeLogo('logos1.tcrbg61levl.cfd/a.png'),
        'https://logos1.tcrbg61levl.cfd/a.png',
      );
      expect(normalizeLogo('  '), '');
    });
  });

  group('noFeeds', () {
    test('status 10000 means the provider has no feeds yet', () {
      const m = RbMatch(id: 1, sportType: 2, startMs: 0, title: 'A vs B', status: 10000);
      expect(m.noFeeds, isTrue);
      const live = RbMatch(id: 2, sportType: 2, startMs: 0, title: 'C vs D');
      expect(live.noFeeds, isFalse);
    });
  });
}
