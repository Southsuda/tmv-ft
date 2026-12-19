import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/streamed_proxy.dart';

/// Build the exact wrapper streamed.pk serves: `RIFF <size> WEBP`, a 13-byte
/// `VP8L` decoy chunk, then an `EXIF` chunk whose payload is MPEG-TS.
Uint8List wrapTs(List<int> ts) {
  final exif = ts;
  final body = BytesBuilder();
  // VP8L decoy
  body.add([0x56, 0x50, 0x38, 0x4C]); // 'VP8L'
  body.add([13, 0, 0, 0]);
  body.add(List<int>.filled(13, 0x2f));
  body.add([0]); // RIFF chunks are padded to an even size
  // EXIF payload
  body.add([0x45, 0x58, 0x49, 0x46]); // 'EXIF'
  body.add([exif.length & 0xff, (exif.length >> 8) & 0xff,
            (exif.length >> 16) & 0xff, (exif.length >> 24) & 0xff]);
  body.add(exif);
  if (exif.length.isOdd) body.add([0]);
  final payload = body.takeBytes();
  final out = BytesBuilder();
  out.add([0x52, 0x49, 0x46, 0x46]); // 'RIFF'
  final size = 4 + payload.length; // 'WEBP' + chunks
  out.add([size & 0xff, (size >> 8) & 0xff, (size >> 16) & 0xff, (size >> 24) & 0xff]);
  out.add([0x57, 0x45, 0x42, 0x50]); // 'WEBP'
  out.add(payload);
  return out.takeBytes();
}

void main() {
  test('unwrapTs returns the EXIF payload, which is the transport stream', () {
    // Two 188-byte TS packets, sync byte 0x47.
    final ts = <int>[];
    for (var p = 0; p < 2; p++) {
      ts.add(0x47);
      ts.addAll(List<int>.generate(187, (i) => (p * 7 + i) & 0xff));
    }
    final wrapped = wrapTs(ts);
    final out = unwrapTs(wrapped);
    expect(out, isNotNull);
    expect(out!.length, ts.length);
    expect(out[0], 0x47);
    expect(out.sublist(188, 189), [0x47]);
  });

  test('unwrapTs strips an "Exif\\0\\0" prefix when present', () {
    final ts = <int>[0x47, ...List<int>.generate(187, (i) => i & 0xff)];
    final exif = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00, ...ts];
    final body = BytesBuilder()
      ..add([0x45, 0x58, 0x49, 0x46])
      ..add([exif.length & 0xff, (exif.length >> 8) & 0xff,
              (exif.length >> 16) & 0xff, (exif.length >> 24) & 0xff])
      ..add(exif);
    if (exif.length.isOdd) body.add([0]);
    final payload = body.takeBytes();
    final out = BytesBuilder()
      ..add([0x52, 0x49, 0x46, 0x46])
      ..add([(4 + payload.length) & 0xff, ((4 + payload.length) >> 8) & 0xff,
              ((4 + payload.length) >> 16) & 0xff, ((4 + payload.length) >> 24) & 0xff])
      ..add([0x57, 0x45, 0x42, 0x50])
      ..add(payload);
    final unwrapped = unwrapTs(out.takeBytes());
    expect(unwrapped, isNotNull);
    expect(unwrapped![0], 0x47);
    expect(unwrapped.length, ts.length);
  });

  test('unwrapTs leaves anything that is not a RIFF/WEBP wrapper alone', () {
    expect(unwrapTs(Uint8List.fromList([0x47, 0, 0, 0, 1, 2, 3])), isNull);
    expect(unwrapTs(Uint8List.fromList(List<int>.filled(64, 0x47))), isNull);
    expect(unwrapTs(Uint8List(0)), isNull);
  });

  test('a truncated wrapper does not throw', () {
    final good = wrapTs(List<int>.generate(400, (i) => i & 0xff));
    expect(() => unwrapTs(good.sublist(0, 30)), returnsNormally);
  });
}
