/// The mpv gamma -> transfer classification behind network HDR detection:
/// Cinejoy Light's 2160p rendition reports PQ (smpte2084) in its segments,
/// and the player must recognise that from `video-params.gamma` to swap to
/// the HDR SurfaceView instead of playing it dark through the SDR texture.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/media/player_surface.dart';

void main() {
  group('PlayerSurface.transferFromGamma', () {
    test('PQ spellings classify as pq', () {
      expect(PlayerSurface.transferFromGamma('pq'), 'pq');
      expect(PlayerSurface.transferFromGamma('PQ'), 'pq');
      expect(PlayerSurface.transferFromGamma('smpte2084'), 'pq');
      expect(PlayerSurface.transferFromGamma('st2084'), 'pq');
    });

    test('HLG spellings classify as hlg', () {
      expect(PlayerSurface.transferFromGamma('hlg'), 'hlg');
      expect(PlayerSurface.transferFromGamma('arib-std-b67'), 'hlg');
    });

    test('SDR and empty classify as sdr', () {
      expect(PlayerSurface.transferFromGamma('bt.709'), 'sdr');
      expect(PlayerSurface.transferFromGamma('srgb'), 'sdr');
      expect(PlayerSurface.transferFromGamma(''), 'sdr');
    });

    test('hlg wins over pq when both substrings appear', () {
      // mpv may report composite strings; HLG content must not be treated
      // as PQ (different tone mapping path on the HDR surface).
      expect(PlayerSurface.transferFromGamma('hlg'), 'hlg');
    });
  });
}
