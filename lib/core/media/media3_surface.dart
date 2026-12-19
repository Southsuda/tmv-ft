import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../shared/logger.dart';
import 'player_surface.dart';

/// Android Media3 (ExoPlayer) playback surface for local files.
///
/// libmpv's software path kept the colors but could not sustain 4K HDR on
/// slower phones; its direct MediaCodec path was smooth but washed out because
/// it does not publish HDR metadata. ExoPlayer handles both, and renders
/// embedded/external subtitles through its own `PlayerView`.
///
/// **The surface decides whether HDR is real.** A texture (virtual display, or
/// `surface_type="texture_view"`) is sampled into an sRGB GL texture by
/// Flutter's compositor, which drops HDR10/PQ: 4K HDR then looks dark and
/// green next to VLC/JustPlayer. Only a SurfaceView keeps the PQ/BT.2020
/// buffers intact to SurfaceFlinger — verified with
/// `dumpsys SurfaceFlinger` (`dataspace=BT2020_ITU_PQ`) and
/// `dumpsys display` (`hdrSdrRatio 4.93` on a 2000-nit panel).
///
/// The cost: a SurfaceView requires hybrid composition, and hybrid
/// composition draws the native view above every Flutter widget, so the
/// Flutter OSD cannot be shown over it. HDR mode therefore lets Media3's own
/// `PlayerView` controller own the on-video chrome.
///
/// **SDR + the full Flutter OSD is therefore the default.** Opt into the HDR
/// surface with `--dart-define=MEDIA3_HDR_SURFACE=true` when the picture
/// matters more than the in-player controls.
class Media3Surface implements PlaybackSurface {
  /// [hdrSurface] true hands the video to a native SurfaceView, which keeps
  /// PQ/BT.2020 intact at the cost of the Flutter OSD (the native controller
  /// is the chrome). False uses a texture: SDR colour, full Flutter OSD.
  Media3Surface({bool? hdrSurface})
    : _hdrSurface = hdrSurface ?? _defaultHdrSurface;

  final bool _hdrSurface;
  bool get hdrSurface => _hdrSurface;

  static const String _viewType = 'tmovies/media3';

  /// Compile-time default, overridable per surface so a single build can play
  /// an HDR film through the SurfaceView (correct PQ) and an SDR file through
  /// the texture (Flutter OSD). The flag used to be the only switch, which
  /// meant every release built without it showed HDR as unmapped SDR.
  static const bool _defaultHdrSurface = bool.fromEnvironment(
    'MEDIA3_HDR_SURFACE',
  );

  /// Whether this build renders through a real SurfaceView. The player screen
  /// reads it to decide who owns input and on-video chrome.
  static bool get defaultHdrSurface => _defaultHdrSurface;

  static int _nextId = 1;
  final int _id = _nextId++;

  final StreamController<PlayerSnapshot> _snapshots =
      StreamController<PlayerSnapshot>.broadcast();
  PlayerSnapshot _state = const PlayerSnapshot();

  MethodChannel? _channel;
  bool _ready = false;
  bool _disposed = false;

  // External subtitles on TV render in a Flutter overlay, so Media3 never
  // reloads or re-opens the stream mid-playback to attach a subtitle file.
  final List<({String method, Map<String, dynamic>? args})> _queued = [];

  List<({String id, String label})> _audioTracks = const [];
  List<({String id, String label})> _subtitleTracks = const [];
  String _selectedAudioId = '';
  String? _pendingSubtitlePath;

  /// True while Media3's own controller is on screen. Mirroring it lets the
  /// player stop intercepting taps so the controller's seek bar works.
  bool controlsVisible = false;

  @override
  Stream<PlayerSnapshot> get snapshots => _snapshots.stream;

  @override
  PlayerSnapshot get state => _state;

  @override
  void Function()? onResumeStalled;

  @override
  List<({String id, String label})> get audioTracks => _audioTracks;

  @override
  String get selectedAudioTrackId => _selectedAudioId;

  @override
  List<({String id, String label})> get subtitleTracks => _subtitleTracks;

  @override
  Widget buildVideo() {
    if (!_hdrSurface) return _textureView();
    return PlatformViewLink(
      viewType: _viewType,
      surfaceFactory: (context, controller) => AndroidViewSurface(
        controller: controller as AndroidViewController,
        gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        // Opaque, not translucent: in HDR mode the native PlayerView owns the
        // taps (its controller is the on-video chrome), so Flutter must not
        // pretend it can route them.
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
      ),
      onCreatePlatformView: (params) {
        return PlatformViewsService.initSurfaceAndroidView(
            id: params.id,
            viewType: _viewType,
            layoutDirection: TextDirection.ltr,
            creationParams: {'id': _id, 'hdrSurface': true},
            creationParamsCodec: const StandardMessageCodec(),
            onFocus: () => params.onFocusChanged(true),
          )
          ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
          ..addOnPlatformViewCreatedListener(_onPlatformViewCreated)
          ..create();
      },
    );
  }

  Widget _textureView() {
    return AndroidView(
      viewType: _viewType,
      creationParams: {'id': _id, 'hdrSurface': false},
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _onPlatformViewCreated,
    );
  }

  void _onPlatformViewCreated(int id) {
    if (_disposed) return;
    _channel = MethodChannel('tmovies/media3/$_id');
    _channel!.setMethodCallHandler(_onNative);
    _ready = true;
    for (final call in _queued) {
      _send(call.method, call.args);
    }
    _queued.clear();
  }

  void _send(String method, [Map<String, dynamic>? args]) {
    if (_disposed) return;
    final channel = _channel;
    if (!_ready || channel == null) {
      if (method != 'dispose') _queued.add((method: method, args: args));
      return;
    }
    unawaited(
      channel.invokeMethod<void>(method, args).catchError((Object e) {
        log('media3: $method failed: $e');
      }),
    );
  }

  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    String? mimeType,
    Duration? startAt,
    bool play = true,
    List<ExternalSubtitleFile> subtitles = const [],
    int storedDurationMs = 0,
  }) async {
    // Keep a pending external-subtitle choice made before open (the local
    // loader picks the preferred file before the media is prepared).
    var path = url;
    if (path.startsWith('file://')) {
      try {
        path = Uri.parse(path).toFilePath();
      } catch (_) {
        path = path.substring('file://'.length);
      }
    }
    _send('open', {
      'path': path,
      if (mimeType != null && mimeType.isNotEmpty) 'mimeType': mimeType,
      'startAtMs': startAt?.inMilliseconds ?? 0,
      // Duration strictness on the native side: the saved position belongs
      // to a stream of this length; native fraction-scales (or refuses)
      // against the duration it actually reports.
      if (storedDurationMs > 0) 'storedDurationMs': storedDurationMs,
      'play': play,
      // Streams need the provider's Referer/Origin; ExoPlayer applies them to
      // every request (playlist, segments), like mpv's http-header-fields.
      if (headers != null && headers.isNotEmpty) 'headers': headers,
      'subtitles': [
        for (final sub in subtitles)
          {
            'path': sub.path,
            'label': sub.label ?? sub.path.split(RegExp(r'[\\/]')).last,
            'language': sub.language ?? 'und',
          },
      ],
    });
  }

  @override
  Future<void> play() async => _send('play');

  @override
  Future<void> pause() async => _send('pause');

  @override
  Future<void> seek(Duration to) async =>
      _send('seek', {'positionMs': to.inMilliseconds});

  @override
  Future<void> setRate(double rate) async => _send('setRate', {'rate': rate});

  /// Ask the native PlayerView to show/hide its controller (HDR mode).
  Future<void> toggleControls() async => _send('toggleControls');

  @override
  Future<void> setAudioTrackById(String id) async {
    _selectedAudioId = id;
    _send('selectAudio', {'id': id});
  }

  /// Pins a rendition height on ExoPlayer (null = automatic). Enforced through
  /// the track selector, so adaptive switching cannot climb back above the
  /// height the viewer picked.
  Future<void> setQuality(int? height) async {
    _send('setQuality', {'height': height});
  }

  @override
  Future<void> setSubtitle(
    String? url, {
    String? title,
    String? language,
  }) async {
    if (url == null || url.isEmpty) {
      _send('selectSubtitle', {'id': null});
      return;
    }
    var path = url;
    if (path.startsWith('file://')) {
      try {
        path = Uri.parse(path).toFilePath();
      } catch (_) {
        path = path.substring('file://'.length);
      }
    }
    _pendingSubtitlePath = path;
    _selectPendingSubtitle();
  }

  void _selectPendingSubtitle() {
    final pending = _pendingSubtitlePath;
    if (pending == null) return;
    final matches = _subtitleTracks.where((t) {
      final source = _trackPath(t.id);
      return source != null &&
          (source == pending ||
              source.endsWith(pending) ||
              pending.endsWith(source));
    }).toList();
    if (matches.isEmpty) return;
    final match = matches.first;
    _pendingSubtitlePath = null;
    _send('selectSubtitle', {'id': match.id});
  }

  String? _trackPath(String id) {
    for (final entry in _subtitleSources.entries) {
      if (entry.key == id) return entry.value;
    }
    return null;
  }

  final Map<String, String> _subtitleSources = {};

  @override
  Future<void> setSubtitleTrackById(String id) async {
    _pendingSubtitlePath = null;
    _send('selectSubtitle', {'id': id});
  }

  @override
  Future<void> setSubtitleDelay(Duration delay) async {
    // ExoPlayer has no text delay; the Dart overlay applies it instead.
  }

  @override
  Future<void> setSubtitleScale(double scale) async {
    // No-op: the Dart overlay reads the scale from subtitle preferences.
  }

  Future<void> _onNative(MethodCall call) async {
    if (_disposed || call.method != 'event') return;
    final map = (call.arguments as Map?)?.cast<Object?, Object?>();
    if (map == null) return;

    int? intOf(Object? value) => (value as num?)?.toInt();
    bool boolOf(Object? value) => value == true;
    String strOf(Object? value) => value?.toString() ?? '';

    final position = intOf(map['positionMs']) ?? 0;
    final duration = intOf(map['durationMs']) ?? 0;
    final bufferedPosition = intOf(map['bufferedPositionMs']) ?? 0;
    _state = PlayerSnapshot(
      playing: boolOf(map['playing']),
      buffering: boolOf(map['buffering']),
      completed: boolOf(map['completed']),
      position: Duration(milliseconds: position),
      duration: Duration(milliseconds: duration),
      buffer: Duration(milliseconds: bufferedPosition),
      videoWidth: intOf(map['videoWidth']),
      droppedFrames: intOf(map['droppedFrames']) ?? 0,
      decoderName: map['decoder'] as String?,
      videoHeight: intOf(map['videoHeight']),
      isHdr: boolOf(map['isHdr']),
      error: (map['error'] as String?)?.trim().isEmpty ?? true
          ? null
          : map['error'] as String?,
    );

    final audio = <({String id, String label})>[];
    for (final raw in (map['audioTracks'] as List?) ?? const []) {
      if (raw is! Map) continue;
      audio.add((id: strOf(raw['id']), label: strOf(raw['label'])));
    }
    if (audio.isNotEmpty) _audioTracks = audio;

    final subs = <({String id, String label})>[];
    _subtitleSources.clear();
    for (final raw in (map['subtitleTracks'] as List?) ?? const []) {
      if (raw is! Map) continue;
      final id = strOf(raw['id']);
      subs.add((id: id, label: strOf(raw['label'])));
      final source = strOf(raw['sourcePath']);
      if (source.isNotEmpty) _subtitleSources[id] = source;
    }
    if (subs.isNotEmpty) _subtitleTracks = subs;
    _selectedAudioId = strOf(map['selectedAudioId']);
    controlsVisible = boolOf(map['controlsVisible']);
    if (_pendingSubtitlePath != null) _selectPendingSubtitle();

    if (!_snapshots.isClosed) _snapshots.add(_state);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    final channel = _channel;
    if (_ready && channel != null) {
      unawaited(
        channel.invokeMethod<void>('dispose').catchError((Object _) {}),
      );
    }
    _disposed = true;
    await _snapshots.close();
  }
}
