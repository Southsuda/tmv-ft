# Restore the working player engine (snapshot 2026-11-16 23:14)

These files are byte-for-byte copies of the tree that shipped the verified release APK
(sha1 `c88fe323f0d605b1f6ef15e5867e244de1a30d59`). Read `docs/PLAYER_ENGINE_REFERENCE.md` first —
it explains the invariants and contains the same code inline.

## Put them back

```bash
cd /c/Users/user/Downloads/mobiesforapp/tmovies_flutter
SNAP=docs/snapshots/2026-11-16_player_engine
cp "$SNAP/lib/features/player/direct_player_screen.dart" lib/features/player/
cp "$SNAP/lib/core/media/player_surface.dart"            lib/core/media/
cp "$SNAP/lib/core/media/media3_surface.dart"            lib/core/media/
cp "$SNAP/lib/core/media/local_engine_policy.dart"       lib/core/media/
cp "$SNAP/lib/core/media/hdr_probe.dart"                 lib/core/media/
cp "$SNAP/android/app/src/main/kotlin/com/tmovies/tmovies_flutter/MainActivity.kt" \
   android/app/src/main/kotlin/com/tmovies/tmovies_flutter/
cp "$SNAP/android/app/src/main/kotlin/com/tmovies/tmovies_flutter/Media3PlayerView.kt" \
   android/app/src/main/kotlin/com/tmovies/tmovies_flutter/
cp "$SNAP/android/app/src/main/res/layout/media3_player_view.xml"         android/app/src/main/res/layout/
cp "$SNAP/android/app/src/main/res/layout/media3_player_view_surface.xml" android/app/src/main/res/layout/
```

Then verify nothing else moved and rebuild:

```bash
/c/src/flutter/bin/flutter analyze lib/core/media lib/features/player
/c/src/flutter/bin/flutter test test/local_engine_test.dart test/hdr_probe_test.dart test/mpv_error_policy_test.dart
/c/src/flutter/bin/flutter build apk --release --target-platform android-arm64
```

## Do not "fix" these

- `late PlaybackSurface _surface;` — `late final` throws on the second assignment and silently
  disables every engine swap (that was the HDR bug for months).
- `_chooseLocalEngine` must call `_swapSurface(PlayerSurface())` on the SDR/unknown branch.
- No MediaCodec-based HDR detection: it reports BT.709 for PQ files on this device.
- HDR detection reads libmpv's `video-params.gamma` from the decoded frames; that is the only
  working source for MKV remuxes with no `Colour` element.
