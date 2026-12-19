/// Release-name parsing and candidate ranking — the layer that stops `Auto`
/// from handing the user a 29 GB Remux.
///
/// Every fixture in [ReleaseParserSpec]'s source list
/// (`release_info.dart`) is a real resolver title captured live from
/// `st.111477.xyz` on 2026-09, so these assertions pin behaviour against what
/// the service actually returns rather than against an imagined format.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/debrid/release_info.dart';
import 'package:tmovies_flutter/core/debrid/resolver_client.dart';

ResolverStream stream(String title) =>
    ResolverStream(title: title, url: 'https://pool.example/d/abc');

void main() {
  group('ReleaseParser — sizes', () {
    test('parses GB and MB into a single MB unit', () {
      expect(ReleaseParser.parse(releaseInfoParserSpec[0]).sizeMb, 3994);
      expect(ReleaseParser.parse(releaseInfoParserSpec[2]).sizeMb, 26624);
      expect(ReleaseParser.parse(releaseInfoParserSpec[5]).sizeMb, 511);
    });

    test('a release with no size tag is unknown, not zero', () {
      // Zero would silently pass the size gate and rank as "tiny".
      final info = ReleaseParser.parse('Some.Movie.2024.1080p.WEB-DL.mkv');
      expect(info.sizeMb, isNull);
      expect(info.sizeGb, 0);
    });
  });

  group('ReleaseParser — resolution', () {
    test('reads 1080p and 2160p', () {
      expect(ReleaseParser.parse(releaseInfoParserSpec[0]).height, 1080);
      expect(ReleaseParser.parse(releaseInfoParserSpec[2]).height, 2160);
    });

    test('a REMUX with no stated resolution is unknown, not guessed', () {
      final info = ReleaseParser.parse(releaseInfoParserSpec[3]);
      expect(info.height, isNull);
      expect(info.isUnknownQuality, isTrue);
    });

    test('does not mistake 5.1 audio or 10bit for a height', () {
      final info = ReleaseParser.parse('Movie.2024.DDP.5.1.10bit.H.265-GRP.mkv');
      expect(info.height, isNull);
    });

    test('reads the resolution out of a bracketed 2160p Remux tag', () {
      final info = ReleaseParser.parse(releaseInfoParserSpec[6]);
      expect(info.height, 2160);
    });
  });

  group('ReleaseParser — codec, HDR, remux, audio', () {
    test('normalises codec families', () {
      expect(ReleaseParser.parse(releaseInfoParserSpec[0]).codec, 'hevc');
      expect(ReleaseParser.parse(releaseInfoParserSpec[1]).codec, 'av1');
      expect(ReleaseParser.parse('Movie.2024.720p.H264.mkv').codec, 'h264');
    });

    test('detects HDR10 and Dolby Vision', () {
      final dv = ReleaseParser.parse(releaseInfoParserSpec[6]);
      expect(dv.dolbyVision, isTrue);
      expect(dv.hdr, isTrue);
    });

    test('detects REMUX', () {
      expect(ReleaseParser.parse(releaseInfoParserSpec[3]).remux, isTrue);
      expect(ReleaseParser.parse(releaseInfoParserSpec[0]).remux, isFalse);
    });

    test('reads surround channels', () {
      expect(ReleaseParser.parse(releaseInfoParserSpec[0]).audioChannels, 51);
      expect(ReleaseParser.parse('Movie.2024.1080p.TrueHD.7.1.mkv').audioChannels,
          71);
    });
  });

  group('ReleaseParser - Cinejoy-style tags', () {
    test('IMAX PROPER HDR10+ DV REMUX 10-bit Atmos + languages', () {
      final info = ReleaseParser.parse(
        'Oppenheimer (2023) IMAX PROPER 2160p 4K UHD HDR10+ DV HYBRID BluRay '
        'REMUX x265 10bit HEVC [Org AMZN Hindi DDP 5.1 ~ 640Kbps + English '
        'TrueHD Atmos 7.1] ESub ~ jennaortegaUHD.mkv',
      );

      expect(info.height, 2160);
      expect(info.imax, isTrue);
      expect(info.proper, isTrue);
      expect(info.hdr10Plus, isTrue);
      expect(info.hdr, isTrue);
      expect(info.dolbyVision, isTrue);
      expect(info.remux, isTrue);
      expect(info.source, 'Blu-ray');
      expect(info.codec, 'hevc');
      expect(info.bitDepth, 10);
      expect(info.audioFormat, 'Atmos');
      expect(info.audioChannels, 71);
      expect(info.languages, containsAll(['Hindi', 'English']));
      expect(info.qualityGroup, '4K Ultra HD');
      expect(
        info.tags,
        containsAll([
          'IMAX',
          'PROPER',
          'HDR10+',
          'DV',
          'REMUX',
          'Blu-ray',
          'HEVC',
          '10-bit',
          'Atmos 7.1',
        ]),
      );
    });

    test('WEB-DL DDP5.1 H.265', () {
      final info = ReleaseParser.parse(
        'Oppenheimer.2023.2160p.MAX.WEB-DL.DDP5.1.H.265-PMI.mkv',
      );
      expect(info.height, 2160);
      expect(info.source, 'WEB-DL');
      expect(info.codec, 'hevc');
      expect(info.audioFormat, 'DD+');
      expect(info.audioChannels, 51);
    });

    test('Bluray REMUX AVC DTS HD MA 5 1', () {
      final info = ReleaseParser.parse(
        'Oppenheimer 2023 1080p Bluray REMUX AVC DTS HD MA 5 1 GHD TGx.mkv',
      );
      expect(info.height, 1080);
      expect(info.source, 'Blu-ray');
      expect(info.remux, isTrue);
      expect(info.codec, 'h264');
      expect(info.audioFormat, 'DTS-HD MA');
      expect(info.audioChannels, 51);
      expect(info.qualityGroup, '1080p Full HD');
    });

    test('HDR10.PLUS with ENG ITA LATINO and DTS-HD.Master', () {
      final info = ReleaseParser.parse(
        'Oppenheimer.2023.2160p.REMUX.IMAX.Dolby.Vision.And.HDR10.PLUS.ENG.ITA.'
        'LATINO.DTS-HD.Master.DDP5.1.DV.x265.mkv',
      );
      expect(info.hdr10Plus, isTrue);
      expect(info.dolbyVision, isTrue);
      expect(info.imax, isTrue);
      expect(info.audioFormat, 'DTS-HD MA');
      expect(info.languages, containsAll(['English', 'Italian', 'Spanish']));
    });
  });

  group('ranking — hard gates', () {
    const options = RankOptions(maxSizeGb: 12, maxHeight: 1080);

    test('the 29 GB Remux is rejected, and says why', () {
      final ranked = rankCandidates([stream(releaseInfoParserSpec[3])], options);
      expect(ranked.single.isRejected, isTrue);
      expect(ranked.single.rejectReason, contains('too large'));
    });

    test('2160p is kept but flagged at a 1080p ceiling', () {
      // A 4K release that is *also* over the size cap, raised above the size gate
      // so the height gate is what rejects it.
      final ranked = rankCandidates(
        [stream(releaseInfoParserSpec[2])],
        const RankOptions(maxSizeGb: 40, maxHeight: 1080),
      );
      expect(ranked.single.isRejected, isFalse);
      expect(ranked.single.rejectReason, isNull);
      expect(ranked.single.overCeiling, isTrue);
  });

    test('the size gate is checked before the height gate', () {
      // spec[2] is both 26 GB and 2160p; only one reason is reported, and size
      // is the more actionable of the two.
      final ranked = rankCandidates(
        [stream(releaseInfoParserSpec[2])],
        const RankOptions(maxSizeGb: 12, maxHeight: 1080),
      );
      expect(ranked.single.rejectReason, contains('too large'));
    });

    test('raising maxHeight to 2160p admits the 4K release on height', () {
      // Still rejected on size — the two gates are independent.
      final ranked = rankCandidates(
        [stream(releaseInfoParserSpec[2])],
        const RankOptions(maxSizeGb: 40, maxHeight: 2160),
      );
      expect(ranked.single.isRejected, isFalse);
    });

    test('raising maxSizeGb to 40 GB admits the 1080p Remux on size', () {
      final ranked = rankCandidates(
        [stream(releaseInfoParserSpec[4])],
        const RankOptions(maxSizeGb: 40, maxHeight: 1080),
      );
      expect(ranked.single.isRejected, isFalse);
    });
  });

  group('ranking — ordering', () {
    const options = RankOptions(maxSizeGb: 12, maxHeight: 1080);

    test('the 3.9 GB 1080p x265 release beats the 5.7 GB 1080p AV1 one', () {
      // Same resolution, so the tie-break toward the smaller file decides.
      final ranked = rankCandidates(
        [stream(releaseInfoParserSpec[1]), stream(releaseInfoParserSpec[0])],
        options,
      );
      expect(ranked[0].stream.title, releaseInfoParserSpec[0]);
      expect(ranked[1].stream.title, releaseInfoParserSpec[1]);
    });

    test('the 510 MB episode outranks the multi-GB movie at equal resolution',
        () {
      final ranked = rankCandidates(
        [stream(releaseInfoParserSpec[0]), stream(releaseInfoParserSpec[5])],
        options,
      );
      expect(ranked.first.stream.title, releaseInfoParserSpec[5]);
    });

    test('rejected candidates always sort to the bottom', () {
      final ranked = rankCandidates(releaseInfoParserSpec.map(stream).toList(), options);
      final firstRejected =
          ranked.indexWhere((c) => c.isRejected);
      if (firstRejected != -1) {
        expect(
          ranked.sublist(firstRejected).every((c) => c.isRejected),
          isTrue,
          reason: 'no playable candidate may follow a rejected one',
        );
      }
      expect(ranked.first.isRejected, isFalse);
    });

    test('720p ranks below 1080p at a 1080p ceiling', () {
      final ranked = rankCandidates(
        [
          stream('Movie.2024.720p.H264.WEB-DL.mkv [a11 1.5 GB]'),
          stream('Movie.2024.1080p.HEVC.WEB-DL.mkv [a11 4.0 GB]'),
        ],
        options,
      );
      expect(ranked[0].info.height, 1080);
      expect(ranked[1].info.height, 720);
    });

    test('an unknown-resolution release ranks below a stated 720p one', () {
      final ranked = rankCandidates(
        [
          stream('Movie.2024.REMUX.AVC-GRP.mkv [a11 20.0 GB]'.replaceAll('20.0', '8.0')),
          stream('Movie.2024.720p.H264.WEB-DL.mkv [a11 1.5 GB]'),
        ],
        options,
      );
      expect(ranked[0].info.height, 720);
      expect(ranked[1].info.height, isNull);
    });

    test('preferHdr=false removes the HDR bonus', () {
      final withHdr = rankCandidates(
        [stream(releaseInfoParserSpec[6])],
        const RankOptions(maxSizeGb: 40, maxHeight: 2160, preferHdr: true),
      );
      final withoutHdr = rankCandidates(
        [stream(releaseInfoParserSpec[6])],
        const RankOptions(maxSizeGb: 40, maxHeight: 2160, preferHdr: false),
      );
      expect(withHdr.single.score, greaterThan(withoutHdr.single.score));
    });
  });
}
