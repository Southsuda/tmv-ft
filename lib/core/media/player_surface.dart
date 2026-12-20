/// One native playback surface, shared by every non-embed playback path.
///
/// Why this exists: the WebView player (`features/player/player_screen.dart`)
/// can only play *embed pages*. It cannot play a raw stream URL, because the
/// debrid resolver hands back a range-served
/// `application/octet-stream` `.mkv` and Chromium has no Matroska demuxer for
/// `<video>`. The same limitation applies to live HLS with exotic codecs.
///
/// So there are two players in this app, and this class is what keeps them from
/// drifting apart:
///
///   * `PlayerSurface` (this file) — libmpv via `media_kit`. Used by
///     `direct_player_screen.dart` (debrid/direct links) and
///     `live_player_screen.dart` (Xtream live HLS).
///   * the WebView player — embeds, unchanged, still the default for Vidfast /
///     Vidcore.
///
/// Everything stateful about playback is exposed as streams so callers never
/// touch `media_kit` types directly; that keeps the surfaces swappable and the
/// unit tests free of libmpv.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';

import '../../shared/logger.dart';
import 'hdr_probe.dart';
import 'resume_controller.dart';

/// Chrome-like UA. The debrid worker and several Xtream panels are picky, and
/// the WebView player already sends a mobile UA (`player_screen.dart`).
/// Local files default to software decoding.
///
/// MediaCodec copy-back on the test device rendered 10-bit HEVC at ~9.4 fps
/// (audio kept playing, so it looked choppy and drifted), while libavcodec held
/// the source's 23.976 fps with zero dropped frames. Network streams keep
/// hardware decoding because their H.264/HLS path is fine. Override with
/// `--dart-define=LOCAL_SW_DECODE=false` when testing a device whose direct
/// MediaCodec path is healthy.
const bool kLocalSoftwareDecode = bool.fromEnvironment(
  'LOCAL_SW_DECODE',
  defaultValue: true,
);

/// Writes decoder/clock snapshots next to the downloads when enabled at build
/// time (`--dart-define=PLAYER_DIAGNOSTICS=true`).
const bool kPlayerDiagnostics = bool.fromEnvironment('PLAYER_DIAGNOSTICS');

/// Test toggles for the HDR-heavy path (`--dart-define=HDR_HINT=false`).
const bool kHdrPassthrough = bool.fromEnvironment(
  'HDR_HINT',
  defaultValue: true,
);
const bool kSkipLoopFilter = bool.fromEnvironment('SKIP_LOOP_FILTER');

/// Experimental zero-copy MediaCodec surface (`--dart-define=DIRECT_VO=true`).
/// Fast enough for 4K HDR, but mpv cannot draw OSD/subtitles on this output.
const bool kDirectVideoOutput = bool.fromEnvironment('DIRECT_VO');

/// Route downloaded/local files through libmpv instead of Media3
/// (`--dart-define=LOCAL_MPV=true`). Test hook for HDR tone-mapping work:
/// Media3's texture path drops PQ metadata, while mpv can tone-map in-shader
/// if the frames keep their colour tags.
const bool kLocalMpv = bool.fromEnvironment('LOCAL_MPV');

const String kNativePlayerUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Mobile Safari/537.36';

/// A snapshot of everything the UI needs, so widgets can rebuild from one
/// object instead of subscribing to six streams.
class PlayerSnapshot {
  const PlayerSnapshot({
    this.playing = false,
    this.buffering = false,
    this.completed = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffer = Duration.zero,
    this.videoWidth,
    this.videoHeight,
    this.isHdr = false,
    this.droppedFrames = 0,
    this.decoderName,
    this.error,
  });

  final bool playing;
  final bool buffering;
  final bool completed;
  final Duration position;
  final Duration duration;

  /// How far the demuxer has read ahead — not the same as [position].
  final Duration buffer;
  final int? videoWidth;
  final int? videoHeight;
  final bool isHdr;

  /// Dropped decoder frames, cumulative (ExoPlayer's counter; 0 on mpv, where
  /// the frame watcher reports separately).
  final int droppedFrames;

  /// The MediaCodec the platform player actually picked — `c2.android.*` means
  /// software on most boxes, `OMX.amlogic.*`/`c2.amlogic.*` means hardware.
  final String? decoderName;
  final String? error;

  /// Fraction buffered ahead of the playhead, clamped to 1.0. A seek is only
  /// safe once this is meaningfully above zero, which is why [isSeekable]
  /// exists rather than letting callers guess.
  double get bufferedFraction {
    final ahead = buffer - position;
    if (ahead <= Duration.zero) return 0;
    if (duration <= Duration.zero) return 0;
    return (ahead.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
  }

  bool get isSeekable => duration > Duration.zero && error == null;

  bool get hasVideo => (videoWidth ?? 0) > 0 && (videoHeight ?? 0) > 0;
}

/// One external subtitle file handed to a playback surface at open time.
class ExternalSubtitleFile {
  const ExternalSubtitleFile({required this.path, this.label, this.language});

  final String path;
  final String? label;
  final String? language;
}

/// Common contract for the libmpv surface and the Android Media3 surface.
///
/// The direct player talks to this instead of media_kit types so local files
/// can use ExoPlayer while streams keep libmpv.
abstract class PlaybackSurface {
  Stream<PlayerSnapshot> get snapshots;
  PlayerSnapshot get state;
  Widget buildVideo();

  Future<void> open(
    String url, {
    Map<String, String>? headers,
    String? mimeType,
    Duration? startAt,
    bool play = true,
    List<ExternalSubtitleFile> subtitles = const [],
    int storedDurationMs = 0,
  });

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);
  Future<void> setRate(double rate);
  Future<void> dispose();

  List<({String id, String label})> get audioTracks;
  String get selectedAudioTrackId;
  Future<void> setAudioTrackById(String id);

  List<({String id, String label})> get subtitleTracks;
  Future<void> setSubtitle(String? url, {String? title, String? language});
  Future<void> setSubtitleTrackById(String id);
  Future<void> setSubtitleDelay(Duration delay);

  void Function()? onResumeStalled;

  /// Subtitle text scale (0.8 / 1.0 / 1.25), mirroring the embed player's
  /// size cycle. Default no-op: surfaces that render subtitles themselves
  /// (the Media3 overlay) read the scale from the player instead.
  Future<void> setSubtitleScale(double scale) async {}
}

/// Owns a libmpv [Player] and exposes it as a [PlayerSnapshot] stream.
///
/// Lifecycle: [open] → listen → [dispose]. [open] is safe to call repeatedly;
/// it stops the previous media first so a source switch cannot leak a
/// decoder. Mirrors the WebView player's own discipline, where
/// `_rebuildUrl` tears down and re-loads rather than mutating in place.
class PlayerSurface implements PlaybackSurface {
  /// 'auto' | 'software' | 'mediacodec' | 'mediacodec-copy'. 'auto' reads the
  /// container first (see hdr_probe.dart): HDR → copy-back, SDR → software.
  /// Applies to local files; streams keep the existing auto-safe path.
  /// Set before [open].
  String localDecodeMode = 'software';

  /// Compatibility path: decode in software and tone-map HDR to SDR in the
  /// shader. Weaker GPUs/SoCs cannot do the hardware HDR surface at all —
  /// Media3 and JustPlayer both fail there, while VLC (software + tone map)
  /// plays. Turning this on makes the app behave like VLC instead of failing.
  bool forceToneMap = false;

  /// True on TV boxes: they have a real video decoder (S905X4 and friends) and
  /// their CPUs are far too weak for software HEVC. Phone-class devices keep
  /// the software default because MediaCodec copy-back costs ~9 fps there.
  /// The frame watcher still demotes to software if the hardware path cannot
  /// hold the frame rate.
  bool preferHardwareSdr = false;

  /// Container probe result for the current file ('pq'|'hlg'|'sdr'|'unknown').
  String lastProbe = 'unknown';

  // Last open, cached so the SDR backstop below can reopen the same file in
  // software without losing external subtitles.
  String _lastUrl = '';
  Map<String, String>? _lastHeaders;
  List<ExternalSubtitleFile> _lastSubtitles = const [];
  String _lastHwdec = '';

  /// 'hw' or 'sw' — what the current media is decoding with. Shown in the
  /// player's own debug line, which is the only readable evidence on a TV box
  /// with no adb and no log access.
  /// 0 = nothing measured yet.
  double? lastFps;
  int lastDecoderDrops = 0;
  int lastVoDrops = 0;
  Timer? _statsTimer;

  /// "23.9fps d3/v12" — rendered rate and where the frames were lost.
  /// `d` counts decoder-side drops (the decoder could not keep up), `v`
  /// counts VO drops (the renderer could not present them). The split says
  /// whether the box is short of decode or of rendering.
  String get statsLabel {
    final f = lastFps;
    if (f == null) return '';
    return '${f.toStringAsFixed(1)}fps d$lastDecoderDrops/v$lastVoDrops';
  }

  void _startStatsWatch() {
    _statsTimer?.cancel();
    _statsTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (_disposed) return;
      final fps = await _readNumber(_player, 'estimated-vf-fps');
      final dec = await _readNumber(_player, 'decoder-frame-drop-count');
      final vo = await _readNumber(_player, 'vo-drop-frame-count');
      lastFps = fps;
      lastDecoderDrops = dec?.round() ?? lastDecoderDrops;
      lastVoDrops = vo?.round() ?? lastVoDrops;
    });
  }

  String get decodeModeLabel {
    if (_lastHwdec.isEmpty) return '?';
    return _lastHwdec == 'no' ? 'sw' : 'hw';
  }

  String? _adaptedUrl;

  PlayerSurface() {
    _player = Player(
      configuration: const PlayerConfiguration(
        // libmpv handles MKV/HLS container + codec work; this is what makes the
        // 4 GB direct-link path possible at all.
        title: 'TMovies native player',
      ),
    );
    _videoController = VideoController(
      _player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: true,
        hwdec: kDirectVideoOutput ? 'mediacodec' : 'auto-safe',
        vo: kDirectVideoOutput ? 'mediacodec_embed' : null,
      ),
    );
    // No tuning here: `open` tunes with the file's own transfer, and a tuning
    // fired from the constructor races the real one (it queued mpv property
    // writes with the SDR/stream defaults while a resume open was pending).

    _startStatsWatch();
    _subs.addAll([
      _player.stream.playing.listen((v) => _emit(playing: v)),
      _player.stream.buffering.listen((v) => _emit(buffering: v)),
      _player.stream.completed.listen((v) => _emit(completed: v)),
      _player.stream.position.listen((v) => _emit(position: v)),
      _player.stream.duration.listen((v) => _emit(duration: v)),
      _player.stream.buffer.listen((v) => _emit(buffer: v)),
      _player.stream.width.listen((v) => _emit(videoWidth: v)),
      _player.stream.height.listen((v) => _emit(videoHeight: v)),
      // mpv reports *many* non-fatal problems on this stream (a bad
      // subtitle file, a missing font, a rejected segment retry). None of
      // them means the video died, so they are logged, never promoted to a
      // fatal error — a promoted one made the player abandon a playing
      // stream and jump to another candidate.
      _player.stream.error.listen(_onMpvError),
      _player.stream.log.listen(_onMpvLog),
    ]);
  }

  /// Patterns that are diagnostics, not failures. mpv logs these at
  /// error level while playback continues normally.
  static final List<RegExp> _nonFatalErrorPatterns = [
    RegExp(
      r'\bsub-add\b|subtitle|\.srt\b|\.ass\b|\.vtt\b',
      caseSensitive: false,
    ),
    RegExp(r'fontconfig|ass_|libass|OSD', caseSensitive: false),
    RegExp(
      r"Could not open/read|cannot load|couldn't load",
      caseSensitive: false,
    ),
    RegExp(r'audio device|ao/|volume|no audio', caseSensitive: false),
  ];

  /// True for mpv error lines that do not mean the media failed.
  static bool isNonFatalMpvError(String message) =>
      _nonFatalErrorPatterns.any((p) => p.hasMatch(message));

  void _onMpvError(String message) {
    if (isNonFatalMpvError(message)) {
      log('mpv (non-fatal): $message');
      return;
    }
    // An error while the stream is demonstrably alive (position moving) is a
    // symptom, not the cause; the screen's own stall/skip logic decides.
    if (_state.duration > Duration.zero && _state.position > Duration.zero) {
      log('mpv error during playback (ignored as fatal): $message');
      return;
    }
    _emit(error: message);
  }

  late final Player _player;
  late final VideoController _videoController;

  final List<StreamSubscription<dynamic>> _subs = [];
  final StreamController<PlayerSnapshot> _snapshots =
      StreamController<PlayerSnapshot>.broadcast();

  PlayerSnapshot _state = const PlayerSnapshot();
  bool _disposed = false;

  /// The snapshot stream. Broadcast, so a screen and a debug overlay can both
  /// listen.
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  PlayerSnapshot get state => _state;

  /// The libmpv-backed render target. This is the one type callers must import
  /// `media_kit_video` for; it is deliberately not wrapped.
  VideoController get videoController => _videoController;

  @override
  Widget buildVideo() =>
      Video(controller: _videoController, controls: NoVideoControls);

  void _emit({
    bool? playing,
    bool? buffering,
    bool? completed,
    Duration? position,
    Duration? duration,
    Duration? buffer,
    int? videoWidth,
    int? videoHeight,
    String? error,
  }) {
    if (_disposed) return;
    _state = PlayerSnapshot(
      playing: playing ?? _state.playing,
      buffering: buffering ?? _state.buffering,
      completed: completed ?? _state.completed,
      position: position ?? _state.position,
      duration: duration ?? _state.duration,
      buffer: buffer ?? _state.buffer,
      videoWidth: videoWidth ?? _state.videoWidth,
      videoHeight: videoHeight ?? _state.videoHeight,
      error: error ?? _state.error,
    );
    if (!_snapshots.isClosed) _snapshots.add(_state);
  }

  /// Tune mpv for smooth real-time playback across mobile and TV devices.
  ///
  /// Distinguishes between local storage files and network streams:
  /// - Local files bypass network cache-pause wait and use direct demuxing.
  /// - Framedrop is set to 'vo' so video never falls behind audio clock, eliminating
  ///   stuttering and compounding A/V desync.
  /// - Hardware decoding uses 'auto-safe' to ensure proper zero-copy/texture
  ///   cooperation with media_kit's OpenGL surface.
  Future<void> _applyPerformanceTuning({
    bool isLocal = false,
    String? hdrTransfer,
    String? hwdecOverride,
  }) async {
    try {
      final dynamic platform = _player.platform;

      if (kDirectVideoOutput) {
        // Zero-copy path: MediaCodec renders straight into the surface, so the
        // libmpv GL tone-mapping pipeline is out of the loop entirely.
        await platform.setProperty('hwdec', 'mediacodec');
        await platform.setProperty(
          'hwdec-codecs',
          'h264,hevc,mpeg4,mpeg2video,vp8,vp9,av1',
        );
        await platform.setProperty('audio-channels', 'stereo');
        await platform.setProperty('audio-buffer', '0.2');
        // Ask the surface/compositor to treat the PQ/2020 output as HDR.
        await platform.setProperty('target-colorspace-hint', 'yes');
        await platform.setProperty('tone-mapping', 'clip');
        await platform.setProperty('gamut-mapping-mode', 'clip');
        return;
      }

      // Safe MediaCodec hardware decoding for Android OpenGL texture output.
      // `auto-safe` picks the copy-back variant media_kit's GPU surface can use.
      var mode = isLocal ? localDecodeMode : 'auto-safe';
      final isHdr = hdrTransfer == 'pq' || hdrTransfer == 'hlg';
      if (hwdecOverride != null) {
        // Internal adaptation reopen (see the SDR backstop in open()).
        mode = hwdecOverride;
      } else if (isLocal && mode == 'auto') {
        // Per-title choice from the container probe: hardware copy-back for
        // HDR (software drops 4K). SDR is device-dependent — the ~9 fps trap is
        // a phone symptom; a TV box decodes 1080p SDR in hardware all day and
        // cannot do it in software. The frame watcher measures and demotes.
        //
        // TV uses `auto-safe`, not `mediacodec-copy`: auto-safe lets mpv reject
        // a decode mode the device cannot do instead of aborting on it (the
        // explicit copy-back is what crashed libmpv on an Amlogic box).
        mode = forceToneMap
            ? 'no'
            : isHdr
            ? 'mediacodec-copy'
            : (preferHardwareSdr ? 'auto-safe' : 'no');
      } else if (isLocal &&
          !preferHardwareSdr &&
          hdrTransfer == 'sdr' &&
          (mode == 'mediacodec' || mode == 'mediacodec-copy')) {
        // Manual hardware mode on an SDR file: same ~9 fps trap, so drop to
        // software. HDR files keep the user's explicit choice.
        mode = 'no';
      }
      final softwareLocal = mode == 'software' || mode == 'no';
      final hwdec = softwareLocal
          ? 'no'
          : (mode == 'mediacodec' || mode == 'mediacodec-copy')
          ? mode
          : 'auto-safe';
      await platform.setProperty('hwdec', hwdec);
      // MediaCodec copy-back is the only mode media_kit's GPU surface can use,
      // and on the test device it renders 10-bit HEVC at ~9 fps while libavcodec
      // holds 23.976. Keep hardware for the cheap H.264/HLS codecs and decode
      // HEVC in software for both local files and streams.
      //
      // Exception: when the user explicitly picks a hardware local-decode mode,
      // HEVC must be in the allowlist or the setting silently does nothing for
      // 4K HEVC files (mpv falls back to software for non-allowlisted codecs).
      // Device-dependent allowlist. On a TV box the hardware decoder is the
      // only thing fast enough for 1080p HEVC — including for *streams*, which
      // used to keep HEVC on libavcodec (a phone decision) and stutter on a
      // 2 GHz A55 while VyseTV played the same Movy source smoothly on the
      // same box. Phones keep the narrow list.
      //
      // HEVC is back in the phone allowlist. Keeping it out meant every movy
      // stream — its 1080p and 4K rows are all HEVC — decoded in software, which
      // is why those rows stalled or fell to the watchdog while VyseTV played
      // the same URLs with the hardware decoder. `auto-safe` still refuses a
      // codec the device cannot do, and the SDR backstop below demotes copy-back
      // to software if it measures badly, so this is safe on weak phones.
      final hwdecCodecs = preferHardwareSdr
          ? 'h264,hevc,mpeg4,mpeg2video,vp8,vp9,av1'
          : 'h264,hevc,mpeg4,mpeg2video';
      if (hwdec != 'no') {
        await platform.setProperty('hwdec-codecs', hwdecCodecs);
      }
      _lastHwdec = hwdec;
      log(
        'native decode: mode=$mode hwdec=$hwdec codecs=$hwdecCodecs local=$isLocal probe=$hdrTransfer',
      );

      // Drop late frames on VO to maintain perfect A/V sync at display refresh rate.
      // Setting framedrop=no strictly forbids dropping overdue frames, which causes
      // slow-motion rendering (~18fps) and severe compounding audio desync.
      await platform.setProperty('framedrop', 'decoder+vo');
      await platform.setProperty('video-sync', 'audio');
      await platform.setProperty('interpolation', 'no');

      // Bilinear GPU scaling (cuts shader overhead on mobile/TV GPUs)
      await platform.setProperty('scale', 'bilinear');
      await platform.setProperty('cscale', 'bilinear');
      await platform.setProperty('dscale', 'bilinear');

      // Let libavcodec use every core when hardware decoding is unavailable
      // (HEVC Main10 releases used to be pinned to four threads here).
      await platform.setProperty('vd-lavc-threads', '0');
      await platform.setProperty('vd-lavc-fast', 'yes');
      if (kSkipLoopFilter) {
        // HEVC deblocking/SAO is the expensive part of software 4K decode.
        await platform.setProperty('vd-lavc-skiploopfilter', 'all');
      }

      if (isLocal) {
        // Local storage playback: direct I/O, no network cache thread.
        await platform.setProperty('cache', 'no');
        await platform.setProperty('cache-pause', 'no');
        await platform.setProperty('cache-pause-wait', '0');
        await platform.setProperty('demuxer-readahead-secs', '30');
        await platform.setProperty('demuxer-max-bytes', '67108864');

        // Phone/TV speakers are stereo. Downmixing here is cheaper than letting
        // AudioTrack negotiate a 5.1 layout and resample it; a 5.1 AAC track was
        // drifting against 24p video on device.
        await platform.setProperty('audio-channels', 'stereo');
        await platform.setProperty('audio-buffer', '0.2');
        // Lock frame cadence to the panel instead of the audio clock. On a
        // 120 Hz panel the audio clock was presenting 24p as alternating 4 and
        // 6 vsync holds (33/50 ms), which reads as judder.
        await platform.setProperty('video-sync', 'display-resample');
        // Cheapest HDR path: let the display take the PQ/2020 signal and skip
        // per-frame peak detection. The default spline tone mapping at 4K was
        // what pushed the GL surface below the source frame rate.
        //
        // Per-frame peak measurement feeds the tone mapper; on SDR it is pure
        // overhead, so only HDR (or unknown) keeps it.
        // Compatibility mode must not use the compute-shader tone mapper:
        // Mali-G72 on a Helio P60 returns black frames for `spline` with peak
        // detection on. `clip` maps PQ -> SDR in the fragment shader, which is
        // what old GPUs actually manage.
        final wantPeak = !forceToneMap && hdrTransfer != 'sdr';
        await platform.setProperty('hdr-compute-peak', wantPeak ? 'yes' : 'no');
        // `clip` crushes mids whenever the peak is high; spline follows the
        // source curve and rolls off only the highlights (mpv's default).
        await platform.setProperty(
          'tone-mapping',
          forceToneMap ? 'clip' : 'spline',
        );
        await platform.setProperty('gamut-mapping-mode', 'clip');
        if (forceToneMap) {
          // Mali-G72 class GPUs hand back an empty texture for 10-bit (P010)
          // input: the decoder runs, the counter climbs, the screen stays
          // black. Converting to 8-bit before the GPU fixes it, and costs
          // nothing extra on a device that is already decoding in software.
          await platform.setProperty('vf', 'format=fmt=yuv420p');
          // Ask for a plain SDR target explicitly: the default is the display's
          // own colourspace, which on these devices is still reported as HDR.
          await platform.setProperty('target-prim', 'bt.709');
          await platform.setProperty('target-trc', 'bt.1886');
          await platform.setProperty('target-peak', 'auto');
        }
        await platform.setProperty(
          'target-colorspace-hint',
          // Compatibility mode maps PQ/2020 to the panel's SDR gamut itself;
          // asking the compositor for an HDR surface is exactly what fails on
          // these devices.
          (kHdrPassthrough && !forceToneMap) ? 'yes' : 'no',
        );
        await platform.setProperty('deband', 'no');
      } else {
        // Network demuxer caching (48MB forward cache + 16MB back cache)
        await platform.setProperty('cache', 'yes');
        await platform.setProperty('cache-pause', 'no');
        await platform.setProperty('cache-pause-wait', '1');
        await platform.setProperty(
          'demuxer-max-bytes',
          preferHardwareSdr ? '25165824' : '50331648',
        );
        await platform.setProperty('demuxer-readahead-secs', '25');
        await platform.setProperty('demuxer-max-back-bytes', '16777216');
        // Bound a dead relay: mpv's default network timeout is effectively
        // forever, which is how a stream that never sends a byte sat on screen
        // for two minutes before the player gave up on it.
        await platform.setProperty('network-timeout', '10');
        // Accept disguised HLS segment/playlist extensions (.txt/.png/.jpg)
        // and disable FFmpeg 7.1+'s strict `extension_picky` check which
        // rejects relay/proxy segment URLs that lack a `.ts`/`.m4s` suffix.
        try {
          await platform.setProperty(
            'demuxer-lavf-o',
            'allowed_extensions=ALL,extension_picky=0',
          );
        } catch (_) {
          await platform.setProperty(
            'demuxer-lavf-o',
            'allowed_extensions=ALL',
          );
        }
        await platform.setProperty('tls-verify', 'no');
      }
    } catch (e) {
      log('mpv tuning notice: $e');
    }
  }

  /// Load [url] and start playing.
  ///
  /// [headers] is not optional in practice: the debrid worker and most Xtream
  /// panels reject requests without a browser-ish UA.
  ///
  /// [startAt] is applied through mpv's own `start` option *before* the file is
  /// opened. A post-load seek is the fallback, not the primary: on HLS the seek
  /// lands, the demuxer wedges with `buf:0.00`, and playback restarts at 0.
  /// mpv applies `start` while opening the demuxer, so the first frame is
  /// already at the offset and no seek is needed at all.
  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    String? mimeType,
    Duration? startAt,
    bool play = true,
    List<ExternalSubtitleFile> subtitles = const [],
    String? hwdecOverride,
    int storedDurationMs = 0,
  }) async {
    if (_disposed) return;
    if (url.isEmpty) {
      _emit(error: 'empty url');
      return;
    }

    _openGeneration++;
    _diagTimer?.cancel();
    _state = const PlayerSnapshot();
    if (!_snapshots.isClosed) _snapshots.add(_state);

    final isHttp = url.startsWith('http://') || url.startsWith('https://');
    log('native open: isLocal=${!isHttp} url=$url');

    String mediaUrl = url;
    if (mediaUrl.startsWith('file://')) {
      try {
        mediaUrl = Uri.parse(mediaUrl).toFilePath();
      } catch (_) {
        mediaUrl = mediaUrl.substring('file://'.length);
      }
    }

    // Probe the container before mpv opens it: `hwdec` is read when the video
    // chain is built, so the choice has to land before `_player.open`.
    // HDR → hardware copy-back + tone mapping; SDR → software (copy-back
    // costs ~9 fps on SDR with zero benefit).
    String? hdrTransfer;
    final sw = Stopwatch()..start();
    if (!isHttp) {
      try {
        hdrTransfer = await HdrProbe.probeTransfer(mediaUrl);
      } catch (_) {}
      lastProbe = hdrTransfer ?? 'unknown';
    }
    log('native open: probe ${sw.elapsedMilliseconds}ms');
    sw.reset();
    await _player.stop();
    log('native open: stop ${sw.elapsedMilliseconds}ms');
    // Must land before the demuxer opens: `hwdec` is read when the video chain
    // is built, so an unawaited set raced the first frame.
    await _applyPerformanceTuning(
      isLocal: !isHttp,
      hdrTransfer: hdrTransfer,
      hwdecOverride: hwdecOverride,
    );
    if (hwdecOverride == null) _adaptedUrl = null;
    _lastUrl = mediaUrl;
    _lastHeaders = headers;
    _lastSubtitles = subtitles;
    {
      // Colour often lives only in the bitstream VUI (Interstellar's MKV has no
      // `Colour` element at all), so the container probe can be silent — and
      // the hardware decoder reports BT.709 even for PQ when asked directly.
      // The decoded frames are the ground truth: read `video-params.gamma` as
      // soon as frames flow and tell the screen (it may swap to the HDR
      // SurfaceView).
      //
      // Network streams (Cinejoy Light's 2160p PQ rendition above all) get
      // detection too — they were excluded, so a genuine HDR10 stream played
      // through the SDR texture path and looked dark next to the controls.
      // Detection only: the SDR software-reopen backstop below stays
      // local-only, since demoting a network stream to software decode for
      // a slow CDN would be worse than the disease.
      final hardware =
          _lastHwdec == 'mediacodec-copy' || _lastHwdec == 'mediacodec';
      Future<void> check(int attempt) async {
        if (_disposed) return;
        try {
          if (hardware && _adaptedUrl == mediaUrl) return;
          final gamma = (await _readGamma(_player) ?? '').toLowerCase();
          final pixfmt = await _readParam(_player, 'pixelformat') ?? '';
          if (gamma.isNotEmpty) {
            log(
              'frames watch: gamma=$gamma hwdec=$_lastHwdec '
              'pixfmt=$pixfmt',
            );
          }
          if (gamma.isEmpty) {
            // The map populates once frames flow; keep polling rather than
            // deciding on an empty read. Network demuxers start slower, so
            // they get a longer window before giving up.
            if (attempt < (isHttp ? 18 : 10)) {
              await Future.delayed(
                Duration(milliseconds: attempt <= 3 ? 350 : 1200),
              );
              await check(attempt + 1);
            }
            return;
          }
          final frameHdr = transferFromGamma(gamma) != 'sdr';
          final transfer = transferFromGamma(gamma);
          onFrameTransfer?.call(transfer);
          final decision = isHttp
              ? (frameHdr ? 'network-hdr' : 'network-sdr')
              : (frameHdr
                    ? 'staying-hwdec'
                    : (hardware ? 'reopening-software' : 'staying-software'));
          try {
            final f = await _diagnosticsFile();
            await f.writeAsString(
              'backstop attempt=$attempt gamma=$gamma hwdec=$_lastHwdec '
              'decision=$decision\n',
              mode: FileMode.append,
              flush: true,
            );
          } catch (_) {}
          // Network: detection only (see the block comment above). The
          // screen has been told pq/hlg/sdr; an HDR stream swaps surfaces
          // there. An SDR *rendition* is not the last word, though: HLS ABR
          // often starts on a low SDR rung and climbs to the PQ 2160p rung
          // seconds later (Cinejoy Light's master does exactly this), so
          // keep re-checking for a bounded window instead of deciding once.
          if (isHttp) {
            if (!frameHdr && attempt < 18) {
              await Future<void>.delayed(const Duration(seconds: 4));
              await check(attempt + 1);
            }
            return;
          }
          if (hardware && !frameHdr) {
            // SDR on a hardware decoder is not automatically a fault: the
            // ~9 fps copy-back trap is a *phone* symptom. Forcing software for
            // every SDR file is what made a 1080p H.265 download stutter on an
            // Amlogic S905X4 box that plays the same file smoothly in
            // JustPlayer. Measure the rendered rate first, and only fall back
            // when the hardware path really cannot keep up.
            if (attempt < 5) {
              await Future.delayed(const Duration(seconds: 1));
              await check(attempt + 1);
              return;
            }
            final rendered = await _readNumber(_player, 'estimated-vf-fps');
            final source =
                await _readNumber(_player, 'container-fps') ??
                await _readNumber(_player, 'estimated-frame-rate');
            if (rendered == null || source == null || source <= 1) {
              // No measurement: do not punish the device. A box that cannot
              // report fps still decodes fine; a phone that is genuinely slow
              // reports both and gets demoted below.
              _adaptedUrl = mediaUrl;
              log(
                'native decode: SDR on $_lastHwdec, fps unreadable '
                '(vf=${rendered ?? '-'} src=${source ?? '-'}) — staying',
              );
              return;
            }
            if (rendered >= source * 0.85) {
              _adaptedUrl = mediaUrl;
              log(
                'native decode: SDR frames on $_lastHwdec at '
                '${rendered.toStringAsFixed(2)}fps of '
                '${source.toStringAsFixed(2)} — hardware keeps up, staying',
              );
              return;
            }
            _adaptedUrl = mediaUrl;
            final pos = _player.state.position;
            final playing = _player.state.playing;
            log(
              'native decode: SDR frames ($gamma) on $_lastHwdec at '
              '${rendered.toStringAsFixed(2)}fps of '
              '${source.toStringAsFixed(2)} — reopening software at '
              '${pos.inMilliseconds}ms',
            );
            unawaited(
              open(
                _lastUrl,
                headers: _lastHeaders,
                startAt: pos > Duration.zero ? pos : null,
                play: playing,
                subtitles: _lastSubtitles,
                hwdecOverride: 'no',
              ),
            );
          }
        } catch (_) {}
      }

      unawaited(
        Future.delayed(const Duration(milliseconds: 900), () => check(1)),
      );
    }
    log(
      'native player open: $url'
      '${startAt != null ? ' startAt=${startAt.inMilliseconds}ms' : ''}',
    );

    final resumeTo = (startAt != null && startAt > Duration.zero)
        ? startAt
        : null;
    final media = Media(
      mediaUrl,
      httpHeaders: isHttp
          ? {'User-Agent': kNativePlayerUserAgent, 'Accept': '*/*', ...?headers}
          : null,
      // Local files resume through `Media(start:)` — mpv can seek inside the
      // container while opening it and the first frame is already correct.
      //
      // Network HLS must NOT: on the 4K sources (movy, cno) `--start` lands the
      // playhead on the target and then wedges — duration known, clock frozen,
      // black picture — and a fresh open at 0 plays those same URLs fine. So
      // the offset is applied by `ResumeController` as a real seek once the
      // demuxer is rolling, which is the only state a seek survives on HLS.
      start: isHttp ? null : resumeTo,
    );

    await _player.open(media, play: play);

    if (!isHttp && kPlayerDiagnostics) {
      // Diagnostic snapshots for offline playback quality; pullable with
      // `adb pull` from the app's external files directory. Sampling every
      // 10 s lets the user reproduce a late segment (6:30–7:30) and still
      // capture its decoder/clock state.
      unawaited(_startPlaybackDiagnostics(mediaUrl));
    }

    if (resumeTo != null) {
      // `Media(start:)` becomes mpv's `--start` in media_kit's `on_load` hook,
      // which *does* work when the source is seekable (the playhead arrives at
      // the target and no seek is ever needed). When it does not, a seek is
      // only safe once the demuxer is rolling — see `ResumeController`. Anything
      // that cannot be resumed escalates to the embed player, which honours
      // `startAt` on its URL.
      _watchResume(
        resumeTo,
        _openGeneration,
        play: play,
        storedDurationMs: storedDurationMs,
      );
    }
  }

  Timer? _diagTimer;
  bool _diagBusy = false;

  /// Reads a numeric mpv property ('estimated-vf-fps', 'container-fps').
  static Future<double?> _readNumber(Player player, String name) async {
    try {
      final dynamic platform = player.platform;
      final raw = await platform.getProperty(name);
      if (raw == null) return null;
      return double.tryParse('$raw');
    } catch (_) {
      return null;
    }
  }

  /// One field out of `video-params` (the bridge hands it back as a JSON
  /// string, not a Map — same trap as `_readGamma`).
  static Future<String?> _readParam(Player player, String field) async {
    try {
      final dynamic platform = player.platform;
      final raw = await platform.getProperty('video-params');
      if (raw is Map && raw[field] != null) return raw[field].toString();
      if (raw is String) {
        final m = RegExp('"$field"\\s*:\\s*"([^"]+)"').firstMatch(raw);
        if (m != null) return m.group(1);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Classifies an mpv `video-params.gamma` string: 'pq', 'hlg' or 'sdr'.
  /// mpv names PQ transfer as `pq`/`2084` (SMPTE ST 2084) and HLG as
  /// `hlg`/`arib-std-b67`; everything else (bt.709, srgb, empty) is SDR.
  /// Pure, so the network-HDR detection can be unit-tested.
  static String transferFromGamma(String gamma) {
    final g = gamma.toLowerCase();
    if (g.contains('hlg') || g.contains('arib')) return 'hlg';
    if (g.contains('pq') || g.contains('2084')) return 'pq';
    return 'sdr';
  }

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

  Future<File> _diagnosticsFile() async {
    // Prefer the app-specific external directory so `adb pull` can read the
    // report without root or a debuggable build.
    Directory? dir = Platform.isAndroid
        ? await getExternalStorageDirectory()
        : null;
    dir ??= await getApplicationDocumentsDirectory();
    return File('${dir.path}/player_diag.txt');
  }

  Future<void> _startPlaybackDiagnostics(String url) async {
    _diagTimer?.cancel();
    final file = await _diagnosticsFile();
    await file.writeAsString(
      '=== TMovies playback diagnostics ===\n'
      'started=${DateTime.now().toIso8601String()}\n'
      'url=$url\n',
      mode: FileMode.write,
      flush: true,
    );
    var tick = 0;
    _diagTimer = Timer.periodic(const Duration(seconds: 10), (timer) {
      if (_disposed) {
        timer.cancel();
        return;
      }
      tick += 10;
      if (_diagBusy) return;
      _diagBusy = true;
      unawaited(
        _writePlaybackDiagnostics(url, atSeconds: tick).whenComplete(() {
          _diagBusy = false;
        }),
      );
    });
  }

  /// Appends decoder/clock facts for a local file so offline playback issues
  /// can be diagnosed without a debugger (release builds included).
  Future<void> _writePlaybackDiagnostics(
    String url, {
    required int atSeconds,
  }) async {
    if (_disposed) return;
    try {
      final dynamic platform = _player.platform;
      Future<String> read(String name) async {
        try {
          final value = await platform.getProperty(name);
          return value?.toString() ?? '<null>';
        } catch (e) {
          return '<error: $e>';
        }
      }

      final buffer = StringBuffer()
        ..writeln('--- ${DateTime.now().toIso8601String()} (t+$atSeconds s)')
        ..writeln('url=$url');
      for (final name in const [
        'time-pos',
        'container-fps',
        'hwdec-current',
        'hwdec',
        'video-codec',
        'audio-codec',
        'video-params-pixfmt',
        'video-params-w',
        'video-params-h',
        'video-params',
        'video-format',
        'tone-mapping',
        'tone-mapping-mode',
        'target-trc',
        'target-prim',
        'target-peak',
        'target-colorspace-hint',
        'audio-params',
        'audio-out-params',
        'display-fps',
        'estimated-vf-fps',
        'decoder-frame-drop-count',
        'mistimed-frame-count',
        'vo-drop-frame-count',
        'audio-delay',
        'video-sync',
        'ao',
        'core-idle',
        'cache',
        'demuxer-cache-duration',
      ]) {
        buffer.writeln('$name=${await read(name)}');
      }
      buffer.writeln('hdr-probe=$lastProbe');
      buffer.writeln('state.video=${_player.state.videoParams}');
      buffer.writeln('state.audio=${_player.state.audioParams}');
      final file = await _diagnosticsFile();
      await file.writeAsString(
        buffer.toString(),
        mode: FileMode.append,
        flush: true,
      );
    } catch (e) {
      log('player diagnostics failed: $e');
    }
  }

  /// mpv's own log, filtered to what explains a resume: `stream`/`cplayer`
  /// warnings say "Cannot seek" / "seeking not supported", errors say why a
  /// connection died. Without this a failed resume is silent.
  void _onMpvLog(PlayerLog l) {
    final level = l.level.toLowerCase();
    if (level == 'error') {
      log('mpv error ${l.prefix}: ${l.text}');
    } else if (level == 'warn') {
      final isResuming = _resume != null;
      log(
        'mpv warn ${l.prefix}: ${l.text}${isResuming ? ' (during resume)' : ''}',
      );
    }
  }

  void _watchResume(
    Duration target,
    int generation, {
    bool play = true,
    int storedDurationMs = 0,
  }) {
    _resumeWatch?.cancel();
    final controller = ResumeController(
      target: target,
      storedDuration: Duration(milliseconds: storedDurationMs),
    );
    _resume = controller;
    final openedAt = DateTime.now();
    log(
      'native resume: watching (wanted ${target.inMilliseconds}ms of '
      '${storedDurationMs}ms stored, mpv start=${target.inSeconds}s)',
    );

    var busy = false;
    // 100 ms cadence: the roll check needs ~300 ms of playhead travel, so
    // at 250 ms sampling the seek itself waited an extra ~200 ms behind
    // the first frames. The watcher cancels on accept/stall, so the cost
    // is a few property reads for the first seconds only.
    _resumeWatch = Timer.periodic(const Duration(milliseconds: 100), (
      timer,
    ) async {
      if (busy) return;
      if (_disposed || generation != _openGeneration) {
        timer.cancel();
        return;
      }
      busy = true;
      try {
        final outcome = controller.sample(
          position: _state.position,
          elapsed: DateTime.now().difference(openedAt),
          duration: _state.duration,
        );
        switch (outcome) {
          case ResumeOutcome.waiting:
            break;
          case ResumeOutcome.seekNow:
          case ResumeOutcome.seekAgain:
            log(
              'native resume: ${outcome == ResumeOutcome.seekNow ? 'seeking' : 'retrying seek'} '
              'to ${controller.effectiveTarget.inMilliseconds}ms '
              '(playhead ${_state.position.inMilliseconds}ms, '
              'duration ${_state.duration.inMilliseconds}ms)',
            );
            await _player.seek(controller.effectiveTarget);
            break;
          case ResumeOutcome.accepted:
            timer.cancel();
            _resume = null;
            if (play && controller.sought) await _player.play();
            log('native player ${controller.describe()}');
            break;
          case ResumeOutcome.stalled:
            timer.cancel();
            _resume = null;
            log('native player ${controller.describe()}');
            if (!_disposed && generation == _openGeneration) {
              onResumeStalled?.call();
            }
            break;
        }
      } catch (e) {
        log('native resume failed: $e');
        timer.cancel();
        _resume = null;
        if (!_disposed && generation == _openGeneration) {
          onResumeStalled?.call();
        }
      } finally {
        busy = false;
      }
    });
  }

  void _stopResumeWatch() {
    _resumeWatch?.cancel();
    _resumeWatch = null;
    _resume = null;
  }

  Timer? _resumeWatch;

  /// Non-null while a resume is being driven, so mpv warnings are only logged
  /// during the window they explain.
  ResumeController? _resume;

  /// Bumped on every [open] so a pending resume seek from the previous media
  /// cannot fire against the new one.
  int _openGeneration = 0;

  /// Fired when a resume seek lands but the playhead never advances — the
  /// stream cannot serve from that offset. The owner should hand off to a
  /// player that can (the WebView embed honours `startAt` on the URL).
  void Function()? onResumeStalled;

  /// Fired once, as soon as the decoded frames reveal their transfer function
  /// ('pq' | 'hlg' | 'sdr'). The container cannot answer for MKV remuxes and
  /// the hardware decoder reports BT.709 even for PQ, so this is the first
  /// trustworthy moment to decide that a film needs the HDR SurfaceView.
  void Function(String transfer)? onFrameTransfer;

  Future<void> play() => _player.play();
  Future<void> pause() => _player.pause();
  Future<void> playOrPause() => _player.playOrPause();
  Future<void> seek(Duration to) => _player.seek(to);
  Future<void> setRate(double rate) => _player.setRate(rate);
  Future<void> setVolume(double volume) => _player.setVolume(volume);

  /// Available audio tracks from libmpv, or a single default `English [Original]`
  /// entry if the stream does not advertise multi-audio metadata.
  List<({String id, String label})> get audioTracks {
    if (_disposed) return const [(id: 'default', label: 'English [Original]')];
    final raw = _player.state.tracks.audio
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    if (raw.isEmpty) {
      return const [(id: 'default', label: 'English [Original]')];
    }
    final result = <({String id, String label})>[];
    for (var i = 0; i < raw.length; i++) {
      final t = raw[i];
      final lang = _formatLangName(t.language);
      final title = (t.title ?? '').trim();
      String label;
      if (lang.isNotEmpty &&
          title.isNotEmpty &&
          !title.toLowerCase().contains(lang.toLowerCase())) {
        label = '$lang ($title)';
      } else if (lang.isNotEmpty) {
        label = i == 0 ? '$lang [Original]' : lang;
      } else if (title.isNotEmpty) {
        label = title;
      } else {
        label = i == 0 ? 'English [Original]' : 'Audio Track ${i + 1}';
      }
      result.add((id: t.id, label: label));
    }
    return result;
  }

  String get selectedAudioTrackId {
    if (_disposed) return 'default';
    final active = _player.state.track.audio.id;
    final tracks = audioTracks;
    if (tracks.any((t) => t.id == active)) return active;
    return tracks.first.id;
  }

  Future<void> setAudioTrackById(String id) async {
    if (_disposed) return;
    final match = _player.state.tracks.audio
        .where((t) => t.id == id)
        .firstOrNull;
    if (match != null) {
      await _player.setAudioTrack(match);
    }
  }

  /// Subtitle tracks the demuxer found inside the video container, plus any
  /// external track the app added. This is what lets a downloaded MKV use its
  /// embedded English subtitles instead of a separately downloaded file.
  List<({String id, String label})> get subtitleTracks {
    if (_disposed) return const [];
    final raw = _player.state.tracks.subtitle
        .where((t) => t.id != 'auto' && t.id != 'no')
        .toList();
    if (raw.isEmpty) return const [];
    final result = <({String id, String label})>[];
    for (var i = 0; i < raw.length; i++) {
      final t = raw[i];
      final lang = _formatLangName(t.language);
      final title = (t.title ?? '').trim();
      final parts = [
        if (lang.isNotEmpty) lang,
        if (title.isNotEmpty && title.toLowerCase() != lang.toLowerCase())
          title,
      ];
      final label = parts.isEmpty ? 'Track ${i + 1}' : parts.join(' · ');
      result.add((id: t.id, label: 'In video · $label'));
    }
    return result;
  }

  Future<void> setSubtitleTrackById(String id) async {
    if (_disposed) return;
    final match = _player.state.tracks.subtitle
        .where((t) => t.id == id)
        .firstOrNull;
    if (match != null) {
      await _player.setSubtitleTrack(match);
    }
  }

  /// Shifts subtitle timing without touching the video clock. Positive values
  /// delay subtitles; negative values show them earlier.
  Future<void> setSubtitleDelay(Duration delay) async {
    if (_disposed) return;
    try {
      final dynamic platform = _player.platform;
      final seconds = delay.inMilliseconds / 1000.0;
      await platform.setProperty('sub-delay', seconds.toStringAsFixed(2));
    } catch (e) {
      log('native player: setting subtitle delay failed: $e');
    }
  }

  @override
  Future<void> setSubtitleScale(double scale) async {
    if (_disposed) return;
    try {
      final dynamic platform = _player.platform;
      await platform.setProperty('sub-scale', scale.toStringAsFixed(2));
    } catch (e) {
      log('native player: setting subtitle scale failed: $e');
    }
  }

  static String _formatLangName(String? code) {
    if (code == null || code.trim().isEmpty) return '';
    switch (code.trim().toLowerCase()) {
      case 'en':
      case 'eng':
        return 'English';
      case 'es':
      case 'spa':
        return 'Spanish';
      case 'fr':
      case 'fre':
      case 'fra':
        return 'French';
      case 'de':
      case 'ger':
      case 'deu':
        return 'German';
      case 'it':
      case 'ita':
        return 'Italian';
      case 'pt':
      case 'por':
        return 'Portuguese';
      case 'ru':
      case 'rus':
        return 'Russian';
      case 'ja':
      case 'jpn':
        return 'Japanese';
      case 'ko':
      case 'kor':
        return 'Korean';
      case 'zh':
      case 'chi':
      case 'zho':
        return 'Chinese';
      case 'hi':
      case 'hin':
        return 'Hindi';
      case 'ar':
      case 'ara':
        return 'Arabic';
      case 'id':
      case 'ind':
        return 'Indonesian';
      default:
        return code.toUpperCase();
    }
  }

  Future<void> setSubtitle(
    String? url, {
    String? title,
    String? language,
  }) async {
    if (_disposed) return;
    if (url == null || url.isEmpty) {
      await _player.setSubtitleTrack(SubtitleTrack.no());
    } else {
      String subUri = url;
      if (subUri.startsWith('file://')) {
        try {
          subUri = Uri.parse(subUri).toFilePath();
        } catch (_) {
          subUri = subUri.substring('file://'.length);
        }
      }
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(subUri, title: title, language: language),
      );
    }
  }

  /// Tear down. Safe to call twice; `dispose()` on an already-disposed
  /// Riverpod provider is a normal event on hot reload.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _diagTimer?.cancel();
    _statsTimer?.cancel();
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _stopResumeWatch();
    await _snapshots.close();
    await _player.dispose();
    log('native player disposed');
  }
}
