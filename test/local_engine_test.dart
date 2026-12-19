import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/media/local_engine_policy.dart';
import 'package:tmovies_flutter/core/media/player_surface.dart';
import 'package:tmovies_flutter/core/play_sources.dart';

void main() {
  group('local engine policy', () {
    test('only HDR transfers earn the Media3 SurfaceView', () {
      expect(localEngineForTransfer('pq'), LocalEngine.media3Hdr);
      expect(localEngineForTransfer('hlg'), LocalEngine.media3Hdr);
    });

    test('SDR and unknown stay on libmpv', () {
      // Unknown must not fall back to Media3: an HDR file whose metadata went
      // unread would be sampled into an sRGB texture (the "unmapped HDR" bug),
      // and an SDR file on Media3 copy-back crawls at ~9 fps.
      expect(localEngineForTransfer('sdr'), LocalEngine.libmpv);
      expect(localEngineForTransfer(null), LocalEngine.libmpv);
      expect(localEngineForTransfer(''), LocalEngine.libmpv);
    });
  });

  group('local video engine default', () {
    test('is auto, so files choose their engine per HDR metadata', () {
      expect(const PlaybackSettings().localVideoEngine, 'auto');
    });

    test('copyWith carries the engine and keeps the rest', () {
      const s = PlaybackSettings();
      final next = s.copyWith(localVideoEngine: 'mpv');
      expect(next.localVideoEngine, 'mpv');
      expect(next.localDecodeMode, s.localDecodeMode);
    });
  });

  group('mpv error policy', () {
    test('subtitle failures never abandon a playing stream', () {
      expect(PlayerSurface.isNonFatalMpvError('sub-add: failed to load'),
          isTrue);
      expect(PlayerSurface.isNonFatalMpvError('Failed to open https://x/a'),
          isFalse);
    });
  });
}
