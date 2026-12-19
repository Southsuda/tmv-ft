# Player engine reference — the working HDR/SDR local-file path
Snapshot: **2026-11-16 23:14** (release APK sha1 `c88fe323f0d605b1f6ef15e5867e244de1a30d59`,
63,777,682 B), device-verified on the OnePlus `3B15CQ0147B00000`.

This file exists so the current playback method can be restored by hand if a future change
breaks it again. Everything below is copied **verbatim from the tree at that moment**, not
paraphrased. Exact copies of every participating file live in
`docs/snapshots/2026-11-16_player_engine/` with `SHA256SUMS.txt`.

Target behaviour, in one line: **SDR/unknown files play on libmpv (24 fps software decode, full
Flutter OSD); HDR files end up on Media3's real SurfaceView (BT.2020/PQ intact, native chrome).**

---

## 1. Invariants — the four things that were broken before

1. **`_surface` must be `late`, never `late final`.** `_swapSurface` assigns it a second time;
   `late final` throws `LateInitializationError: Field '_surface' has already been initialized`
   and no engine swap can ever happen. This alone made HDR impossible for months.
2. **The non-HDR branch must actually swap.** Logging `libmpv for SDR/unknown` and returning
   leaves the Media3 TextureView from `initState` in place — the ~9 fps copy-back trap.
   It must call `_swapSurface(PlayerSurface())`.
3. **Never trust a MediaCodec probe for HDR.** Measured on this device: for Interstellar
   (`ffprobe: bt2020nc / smpte2084 / bt2020 / yuv420p10le`) the decoder's output format says
   `standard=1 transfer=3 range=2` — BT.709/SDR — and takes ~4 s to say it. A false negative.
   The libmpv `video-params.gamma` reader is the only trustworthy source.
4. **HDR detection for MKV must come from the decoded frames**, because the container has no
   `Colour` element (Interstellar's `Video` master is 22 bytes: PixelWidth/Height +
   DisplayWidth/Height). `HdrProbe` only answers for containers that do carry it (MP4 `colr`).

---
## 2. Engine policy — `lib/core/media/local_engine_policy.dart`

```dart
/// Which engine a downloaded file has to play on, decided from its HDR
/// transfer function.
///
/// Media3 is only the right answer for HDR: a real `SurfaceView` keeps the
/// PQ/BT.2020 buffers intact, at the price of the native chrome. Everything
/// else — SDR, and anything the probes could not read — belongs on libmpv,
/// whose software HEVC decode holds 23.976 fps where Media3's copy-back
/// crawls at ~9 fps, and which keeps the Flutter OSD.
///
/// `null` (unknown) must resolve to libmpv: choosing Media3 for an HDR file
/// whose metadata went unread is exactly the bug this rule exists to prevent
/// (the picture is sampled as sRGB), and SDR-on-libmpv is merely the stated
/// trade-off.
enum LocalEngine { media3Hdr, libmpv }

LocalEngine localEngineForTransfer(String? transfer) =>
    (transfer == 'pq' || transfer == 'hlg')
    ? LocalEngine.media3Hdr
    : LocalEngine.libmpv;
```

---
## 3. Screen side — `lib/features/player/direct_player_screen.dart`

### 3.1 `initState`: start on Media3, then let the probe decide

```dart
    final forcedMpv = kLocalMpv || settings.localVideoEngine == 'mpv';
    _surface = (local != null && !forcedMpv) ? Media3Surface() : PlayerSurface();
    if (_surface case final PlayerSurface p) {
      p.localDecodeMode = settings.localDecodeMode;
    }
    _watchFrameTransfer(_surface);
    if (local != null && !forcedMpv && settings.localVideoEngine != 'media3') {
      _engineReady = _chooseLocalEngine(local);
    }
```

`_engineReady` is awaited by `_loadAndAutoPlay` before the first `open`, so no frame is ever
presented on the wrong surface.

### 3.2 `_chooseLocalEngine` — container probe, then hand off to the frame watch

```dart
  Future<void> _chooseLocalEngine(String path) async {
    var transfer = await HdrProbe.probeTransfer(path);
    // The container is authoritative when it answers (MP4 `colr` boxes do).
    // MKV remuxes usually do not: Interstellar's `Video` master is 22 bytes —
    // dimensions only — and the colour lives in the bitstream VUI. A
    // MediaCodec probe was tried for that case and removed: on this device it
    // reports BT.709/SDR for a PQ stream, and takes 4 s to say so. The decoded
    // frames decide instead — see `onFrameTransfer` / `_upgradeToHdrSurface`.
    if (localEngineForTransfer(transfer) == LocalEngine.libmpv) {
      log('local engine: libmpv for SDR/unknown (probe=$transfer)');
      // Actually move the surface: `initState` started on Media3, and leaving
      // it there is the ~9 fps copy-back trap. Only HDR earns the SurfaceView.
      if (_surface is! PlayerSurface) await _swapSurface(PlayerSurface());
      return;
    }
    log('local engine: Media3 SurfaceView for HDR (probe=$transfer)');
    await _swapSurface(Media3Surface(hdrSurface: true));
  }
```

### 3.3 `_swapSurface` — the assignment that used to crash

```dart
  Future<void> _swapSurface(PlaybackSurface next) async {
    if (!mounted) return;
    final old = _surface;
    await _snapSub?.cancel();
    _surface = next;
    if (next case final PlayerSurface p) {
      p.localDecodeMode = ref.read(playbackSettingsProvider).localDecodeMode;
    }
    next.onResumeStalled = old.onResumeStalled;
    _watchFrameTransfer(next);
    _snapSub = next.snapshots.listen((s) => _onSnapshot(s));
    unawaited(old.dispose());
    if (mounted) setState(() {});
  }
```

### 3.4 `_watchFrameTransfer` — arm the hook on every libmpv surface

```dart
  void _watchFrameTransfer(PlaybackSurface surface) {
    if (surface is! PlayerSurface) return;
    surface.onFrameTransfer = (transfer) {
      if (transfer != 'pq' && transfer != 'hlg') return;
      if (_hdrUpgradeTried) return;
      if (ref.read(playbackSettingsProvider).localVideoEngine != 'auto') return;
      _hdrUpgradeTried = true;
      unawaited(_upgradeToHdrSurface(transfer));
    };
  }
```

### 3.5 `_upgradeToHdrSurface` — move the film to the HDR SurfaceView in place

```dart
  Future<void> _upgradeToHdrSurface(String transfer) async {
    if (_surface is! PlayerSurface) return;
    if (_currentCandidateIndex >= _candidates.length) return;
    final candidate = _candidates[_currentCandidateIndex];
    final pos = _snap.position;
    log('local engine: frames are $transfer — switching to the Media3 '
        'SurfaceView at ${pos.inMilliseconds}ms');
    await _swapSurface(Media3Surface(hdrSurface: true));
    if (!mounted) return;
    await _play(candidate, startAt: pos > Duration.zero ? pos : null);
  }
```

### 3.6 `_play` — reset the one-shot flag only for a different URL

```dart
  Future<void> _play(
    RankedCandidate candidate, {
    Duration? startAt,
    bool startedOver = false,
  }) async {
    // A different title/episode is a new decision: the frame probe must be
    // allowed to upgrade this one even if the previous file already tried.
    if (candidate.stream.url != _currentUrl) _hdrUpgradeTried = false;
    // …
```

(The full method continues with subtitle/track/resume handling; only the flag reset matters here.)

---
## 4. Surface side — `lib/core/media/player_surface.dart`

### 4.1 The hook and the frame watch inside `open()`

```dart
  /// Fired once, as soon as the decoded frames reveal their transfer function
  /// ('pq' | 'hlg' | 'sdr'). The container cannot answer for MKV remuxes and
  /// the hardware decoder reports BT.709 even for PQ, so this is the first
  /// trustworthy moment to decide that a film needs the HDR SurfaceView.
  void Function(String transfer)? onFrameTransfer;
```

```dart
    if (!isHttp) {
      // Colour often lives only in the bitstream VUI (Interstellar's MKV has no
      // `Colour` element at all), so the container probe can be silent — and
      // the hardware decoder reports BT.709 even for PQ when asked directly.
      // The decoded frames are the ground truth: read `video-params.gamma` as
      // soon as frames flow, tell the screen (it may swap to the HDR
      // SurfaceView), and keep the SDR backstop that reopens in software when
      // the hardware copy-back path is decoding plain SDR at ~9 fps.
      final hardware =
          _lastHwdec == 'mediacodec-copy' || _lastHwdec == 'mediacodec';
      Future<void> check(int attempt) async {
        if (_disposed) return;
        try {
          if (hardware && _adaptedUrl == mediaUrl) return;
          final gamma = (await _readGamma(_player) ?? '').toLowerCase();
          if (gamma.isNotEmpty) {
            log('frames watch: gamma=$gamma hwdec=$_lastHwdec');
          }
          if (gamma.isEmpty) {
            // The map populates once frames flow; keep polling rather than
            // deciding on an empty read.
            if (attempt < 10) {
              await Future.delayed(
                Duration(milliseconds: attempt <= 3 ? 350 : 1200),
              );
              await check(attempt + 1);
            }
            return;
          }
          final frameHdr = gamma.contains('pq') ||
              gamma.contains('hlg') ||
              gamma.contains('2084') ||
              gamma.contains('arib');
          final transfer = !frameHdr
              ? 'sdr'
              : (gamma.contains('hlg') || gamma.contains('arib') ? 'hlg' : 'pq');
          onFrameTransfer?.call(transfer);
          final decision = frameHdr
              ? 'staying-hwdec'
              : (hardware ? 'reopening-software' : 'staying-software');
          try {
            final f = await _diagnosticsFile();
            await f.writeAsString(
              'backstop attempt=$attempt gamma=$gamma hwdec=$_lastHwdec '
              'decision=$decision\n',
              mode: FileMode.append,
              flush: true,
            );
          } catch (_) {}
          if (hardware && !frameHdr) {
            _adaptedUrl = mediaUrl;
            final pos = _player.state.position;
            final playing = _player.state.playing;
            log('native decode: SDR frames ($gamma) on $_lastHwdec, '
                'reopening in software at ${pos.inMilliseconds}ms');
            unawaited(open(
              _lastUrl,
              headers: _lastHeaders,
              startAt: pos > Duration.zero ? pos : null,
              play: playing,
              subtitles: _lastSubtitles,
              hwdecOverride: 'no',
            ));
          }
        } catch (_) {}
      }

      unawaited(
        Future.delayed(const Duration(milliseconds: 900), () => check(1)),
      );
    }
```

Notes:

- The check starts **900 ms after open** and retries: 350 ms for the first three attempts, then
  1.2 s, up to 10 attempts. `video-params` is a JSON **string**, not a Map — the regex in
  `_readGamma` handles that (the same trap cost a day on the SDR backstop).
- `hardware` is true for `mediacodec-copy` / `mediacodec`. Only that path reopens in software for
  SDR; a software decode just reports and stays.
- The callback is **not** cleared after firing: a later `open()` on the same surface (next
  episode) must be able to report again. The screen's `_hdrUpgradeTried` is the loop guard and
  resets when the URL changes.

### 4.2 `_readGamma`

```dart
  static Future<String?> _readGamma(Player player) async {
    try {
      final dynamic platform = player.platform;
      final raw = await platform.getProperty('video-params');
    // The bridge returns this property as a JSON string, not a Map (the same
    // trap the SDR backstop hit).
    if (raw is Map && raw['gamma'] != null) return raw['gamma'].toString();
    if (raw is String) {
      final m = RegExp(r'"gamma"\s*:\s*"([^"]+)"').firstMatch(raw);
      if (m != null) return m.group(1);
    }
    return null;
    } catch (e) {
      log('frames watch: video-params read failed: $e');
      return null;
    }
  }
```

---
## 5. Verification recipe (copy-paste)

```bash
export ADB="$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe"
export SERIAL=3B15CQ0147B00000
cd /c/Users/user/Downloads/mobiesforapp/tmovies_flutter

# debug build that boots straight to Downloads, with the file log
/c/src/flutter/bin/flutter build apk --debug --target-platform android-arm64 \
    --dart-define=START_ROUTE=/downloads --dart-define=LOG_TO_FILE=true
$ADB -s $SERIAL install -r build/app/outputs/flutter-apk/app-debug.apk
$ADB -s $SERIAL shell am start -n com.tmovies.flutter/com.tmovies.tmovies_flutter.MainActivity
# tap "Interstellar" (636,582) or "Raiders" (636,1506) in the Downloads list
$ADB -s $SERIAL shell "run-as com.tmovies.flutter cat app_flutter/tmovies.log" | tail -20
$ADB -s $SERIAL shell "dumpsys display | grep -o 'hdrSdrRatio [0-9.]*' | head -1"
```

Expected, HDR (`movie_157336.mkv`):

```
local engine: libmpv for SDR/unknown (probe=null)
frames watch: gamma=pq hwdec=mediacodec-copy
local engine: frames are pq — switching to the Media3 SurfaceView at <ms>
```

and `hdrSdrRatio` ≈ **4.926** (1.0 means the swap did not happen). Objective layer check:

```
adb shell "dumpsys SurfaceFlinger | tr ' ' '\n' | grep -E 'BT2020_ITU_PQ|hdr10'"
```

Expected, SDR (`movie_85.mp4`):

```
frames watch: gamma=bt.1886 hwdec=mediacodec-copy
native decode: SDR frames (bt.1886) on mediacodec-copy, reopening in software at <ms>
frames watch: gamma=bt.1886 hwdec=no
```

Frame rate from the compositor: sample the video layer's `frame=` counter in
`dumpsys SurfaceFlinger` twice over a 15 s window. ~370 increments = 24.6–24.9 fps;
~270 means it is still on Media3 at ~18 fps.

### Baselines measured on this device

| File | Engine | Result |
|---|---|---|
| `movie_157336.mkv` 4K HEVC PQ | Media3 SurfaceView | `hdrSdrRatio 4.926`, `dataspace=BT2020_ITU_PQ`, `hdr metadata types=3` |
| `movie_85.mp4` 1080p SDR HEVC | libmpv software (`mode=no hwdec=no`) | 24.60–24.87 fps, 0 drops |
| same file on the Media3 texture path | Media3 TextureView | 17–18 fps, 100–133 ms gaps (the defect) |

---

## 6. Known trade-off

An HDR MKV shows **~1–3 s of mpv's tone-mapped picture** before the swap to true HDR10. Removing
that second requires parsing the HEVC/H.264 SPS VUI in `HdrProbe` (deterministic, no playback
probe) — that is the only design that would make the first frame HDR.

`local_video_engine = media3` still means "Media3 with the texture" and will show unmapped SDR
for HDR files; `auto` is the setting that upgrades.
