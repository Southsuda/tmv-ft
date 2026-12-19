import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/media/hdr_probe.dart';

/// Builds a box: u32 size + fourcc + payload.
List<int> _box(String fourcc, List<int> payload) {
  final size = 8 + payload.length;
  return [
    (size >> 24) & 0xFF,
    (size >> 16) & 0xFF,
    (size >> 8) & 0xFF,
    size & 0xFF,
    ...fourcc.codeUnits,
    ...payload,
  ];
}

List<int> _colr(int primaries, int transfer, int matrix) => _box(
      'colr',
      [
        ...'nclc'.codeUnits,
        (primaries >> 8) & 0xFF,
        primaries & 0xFF,
        (transfer >> 8) & 0xFF,
        transfer & 0xFF,
        (matrix >> 8) & 0xFF,
        matrix & 0xFF,
      ],
    );

/// moov/trak/mdia/minf/stbl/stsd/hvc1/colr chain, built inside-out.
List<int> _mp4WithColr(List<int> colrBox) {
  final hvc1 = _box('hvc1', [...List.filled(78, 0), ...colrBox]);
  final stsd = _box('stsd', [0, 0, 0, 0, 0, 0, 0, 1, ...hvc1]);
  final stbl = _box('stbl', stsd);
  final minf = _box('minf', stbl);
  final mdia = _box('mdia', minf);
  final trak = _box('trak', mdia);
  final moov = _box('moov', trak);
  return [..._box('ftyp', List.filled(16, 0)), ...moov];
}
List<int> _ebmlVint(int value) {
  // Minimal EBML vint encoding for value.
  if (value < 0x7F) return [0x80 | value];
  if (value < 0x3FFF) return [0x40 | (value >> 8), value & 0xFF];
  return [
    0x20 | (value >> 16),
    (value >> 8) & 0xFF,
    value & 0xFF,
  ];
}

List<int> _el(List<int> id, List<int> data) => [...id, ..._ebmlVint(data.length), ...data];
List<int> _uintEl(List<int> id, int v) => _el(id, [v]);

/// EBML header + Segment(Tracks(TrackEntry(video + Colour(transfer)))).
List<int> _mkvWithTransfer(int? transfer) {
  final colourChildren =
      transfer != null ? _uintEl([0x55, 0xBA], transfer) : <int>[];
  final video = _el([0xE0], _el([0x55, 0xB0], colourChildren));
  final entry = _el([0xAE], [
    ..._uintEl([0xD7], 1), // TrackNumber
    ..._uintEl([0x83], 1), // TrackType = video
    ...video,
  ]);
  final tracks = _el([0x16, 0x54, 0xAE, 0x6B], entry);
  final seg = _el([0x18, 0x53, 0x80, 0x67], tracks);
  final head = _el([0x1A, 0x45, 0xDF, 0xA3], [0x42, 0x86, 0x81, 0x01]);
  return [...head, ...seg];
}

Future<String?> _probe(List<int> bytes, String ext) async {
  final dir = await Directory.systemTemp.createTemp('hdr_probe_test');
  final f = File('${dir.path}/t$ext');
  await f.writeAsBytes(bytes, flush: true);
  try {
    return await HdrProbe.probeTransfer(f.path);
  } finally {
    await dir.delete(recursive: true);
  }
}

void main() {
  group('HdrProbe', () {
    test('mp4 PQ colr', () async {
      expect(await _probe(_mp4WithColr(_colr(9, 16, 9)), '.mp4'), 'pq');
    });

    test('mp4 HLG colr', () async {
      expect(await _probe(_mp4WithColr(_colr(9, 18, 9)), '.mp4'), 'hlg');
    });

    test('mp4 SDR colr', () async {
      expect(await _probe(_mp4WithColr(_colr(1, 1, 1)), '.mp4'), 'sdr');
    });

    test('mp4 without colr is unknown', () async {
      expect(await _probe(_mp4WithColr(_box('pasp', [0, 0, 0, 1])), '.mp4'),
          isNull);
    });

    test('mkv PQ transfer', () async {
      expect(await _probe(_mkvWithTransfer(16), '.mkv'), 'pq');
    });

    test('mkv SDR transfer', () async {
      expect(await _probe(_mkvWithTransfer(1), '.mkv'), 'sdr');
    });

    test('mkv without Colour is unknown', () async {
      expect(await _probe(_mkvWithTransfer(null), '.mkv'), isNull);
    });

    test('missing file is unknown', () async {
      expect(
        await HdrProbe.probeTransfer('/nope/missing_12345.mkv'),
        isNull,
      );
    });
  });
}
