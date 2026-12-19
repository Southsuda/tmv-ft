import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../shared/logger.dart';
import '../../core/media/subtitle_parser.dart';
import 'cast_relay_server.dart';
import 'dlna_cast.dart';

enum CastProtocol { chromecast, dlna }

class CastDeviceInfo {
  const CastDeviceInfo({
    required this.id,
    required this.name,
    required this.protocol,
    this.subtitle = '',
    this.dlnaDevice,
  });

  final String id;
  final String name;
  final CastProtocol protocol;
  final String subtitle;
  final DlnaDevice? dlnaDevice;
}

class CastPlaybackState {
  const CastPlaybackState({
    this.connected = false,
    this.deviceName = '',
    this.mediaTitle = '',
    this.protocol,
    this.playing = false,
    this.buffering = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
  });

  final bool connected;
  final String deviceName;
  final String mediaTitle;
  final CastProtocol? protocol;
  final bool playing;
  final bool buffering;
  final Duration position;
  final Duration duration;

  CastPlaybackState copyWith({
    bool? connected,
    String? deviceName,
    String? mediaTitle,
    CastProtocol? protocol,
    bool? playing,
    bool? buffering,
    Duration? position,
    Duration? duration,
  }) =>
      CastPlaybackState(
        connected: connected ?? this.connected,
        deviceName: deviceName ?? this.deviceName,
        mediaTitle: mediaTitle ?? this.mediaTitle,
        protocol: protocol ?? this.protocol,
        playing: playing ?? this.playing,
        buffering: buffering ?? this.buffering,
        position: position ?? this.position,
        duration: duration ?? this.duration,
      );
}

/// Unified player casting controller supporting Google Cast (via native
/// Android MediaRouter/Cast SDK) and DLNA/UPnP Smart TVs (via pure Dart).
class CastService extends ChangeNotifier {
  static const _method = MethodChannel('com.tmovies.flutter/cast');
  static const _events = EventChannel('com.tmovies.flutter/cast/events');

  final DlnaClient _dlna = DlnaClient();
  final CastRelayServer _relay = CastRelayServer();

  StreamSubscription<dynamic>? _eventSub;
  Timer? _dlnaPollTimer;

  List<CastDeviceInfo> _googleDevices = const [];
  List<CastDeviceInfo> _dlnaDevices = const [];
  bool _scanning = false;
  DlnaDevice? _activeDlna;
  CastPlaybackState _state = const CastPlaybackState();

  List<CastDeviceInfo> get devices => [..._googleDevices, ..._dlnaDevices];
  bool get scanning => _scanning;
  CastPlaybackState get state => _state;
  bool get isConnected => _state.connected;

  void _ensureEventStream() {
    if (_eventSub != null) return;
    try {
      _eventSub = _events.receiveBroadcastStream().listen(
        (raw) {
          if (raw is! Map) return;
          final type = raw['type']?.toString();
          if (type == 'devices') {
            final list = raw['devices'];
            if (list is List) {
              _googleDevices = _parseGoogleDevices(list);
              notifyListeners();
            }
          } else if (type == 'state') {
            final st = raw['state'];
            if (st is Map && _activeDlna == null) {
              final connected = st['connected'] == true;
              _state = _state.copyWith(
                connected: connected,
                deviceName: st['deviceName']?.toString() ?? _state.deviceName,
                protocol: connected ? CastProtocol.chromecast : null,
                playing: st['playing'] == true,
                buffering: st['buffering'] == true,
                position: Duration(
                  milliseconds: (st['positionMs'] as num?)?.toInt() ?? 0,
                ),
                duration: Duration(
                  milliseconds: (st['durationMs'] as num?)?.toInt() ?? 0,
                ),
              );
              notifyListeners();
            }
          }
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  List<CastDeviceInfo> _parseGoogleDevices(List<dynamic> raw) {
    final out = <CastDeviceInfo>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final id = item['id']?.toString() ?? '';
      final name = item['name']?.toString() ?? '';
      if (id.isEmpty || name.isEmpty) continue;
      out.add(
        CastDeviceInfo(
          id: id,
          name: name,
          protocol: CastProtocol.chromecast,
          subtitle: 'Google Cast',
        ),
      );
    }
    return out;
  }

  /// Scans both Google Cast (MediaRouter) and DLNA renderers on the LAN.
  Future<void> startDiscovery() async {
    _ensureEventStream();
    _scanning = true;
    notifyListeners();

    try {
      final rawGoogle = await _method.invokeMethod<List<dynamic>>('startDiscovery');
      if (rawGoogle != null) {
        _googleDevices = _parseGoogleDevices(rawGoogle);
        notifyListeners();
      }
    } catch (_) {
      // Google Cast unavailable (e.g. non-GMS device or unit test).
    }

    try {
      final dlnaList = await _dlna.discover();
      _dlnaDevices = dlnaList
          .map(
            (d) => CastDeviceInfo(
              id: d.id,
              name: d.name,
              protocol: CastProtocol.dlna,
              subtitle: d.manufacturer.isNotEmpty
                  ? '${d.manufacturer} · DLNA'
                  : 'DLNA / Smart TV',
              dlnaDevice: d,
            ),
          )
          .toList();
    } catch (e) {
      log('cast: DLNA discovery error: $e');
    } finally {
      _scanning = false;
      notifyListeners();
    }
  }

  Future<void> stopDiscovery() async {
    try {
      await _method.invokeMethod<void>('stopDiscovery');
    } catch (_) {}
  }

  /// Starts casting the current media item to [device].
  Future<void> castMedia({
    required CastDeviceInfo device,
    required String sourceUrl,
    required String title,
    String? subtitle,
    String? posterUrl,
    String? localFilePath,
    Map<String, String> headers = const {},
    List<SubtitleCue> subtitleCues = const [],
    Duration startAt = Duration.zero,
  }) async {
    _ensureEventStream();
    final prepared = await _relay.prepare(
      sourceUrl: sourceUrl,
      localFilePath: localFilePath,
      headers: headers,
      subtitleCues: subtitleCues,
      // DLNA TVs often struggle with HTTPS/CDN redirects or non-standard headers,
      // while Chromecast handles public HTTPS directly unless headers are required.
      forceProxy: device.protocol == CastProtocol.dlna &&
          headers.isNotEmpty,
    );

    if (device.protocol == CastProtocol.chromecast) {
      _stopDlnaPolling();
      _activeDlna = null;
      await _method.invokeMethod<bool>('castToDevice', {
        'deviceId': device.id,
        'url': prepared.mediaUrl,
        'title': title,
        'subtitle': subtitle,
        'posterUrl': posterUrl,
        'contentType': prepared.contentType,
        'positionMs': startAt.inMilliseconds,
        'subtitleUrl': prepared.subtitleUrl,
      });
      _state = CastPlaybackState(
        connected: true,
        deviceName: device.name,
        mediaTitle: title,
        protocol: CastProtocol.chromecast,
        playing: true,
        position: startAt,
      );
      notifyListeners();
      return;
    }

    final dlnaDev = device.dlnaDevice;
    if (dlnaDev == null) {
      throw StateError('Missing DLNA device descriptor');
    }
    await _dlna.setUriAndPlay(
      dlnaDev,
      mediaUrl: prepared.mediaUrl,
      title: title,
      contentType: prepared.contentType,
      startAt: startAt,
    );
    _activeDlna = dlnaDev;
    _state = CastPlaybackState(
      connected: true,
      deviceName: device.name,
      mediaTitle: title,
      protocol: CastProtocol.dlna,
      playing: true,
      position: startAt,
    );
    notifyListeners();
    _startDlnaPolling();
  }

  Future<void> play() async {
    if (_activeDlna != null) {
      await _dlna.play(_activeDlna!);
      _state = _state.copyWith(playing: true);
      notifyListeners();
    } else if (_state.connected) {
      await _method.invokeMethod<void>('play');
    }
  }

  Future<void> pause() async {
    if (_activeDlna != null) {
      await _dlna.pause(_activeDlna!);
      _state = _state.copyWith(playing: false);
      notifyListeners();
    } else if (_state.connected) {
      await _method.invokeMethod<void>('pause');
    }
  }

  Future<void> seek(Duration position) async {
    final clamped = position < Duration.zero ? Duration.zero : position;
    if (_activeDlna != null) {
      await _dlna.seek(_activeDlna!, clamped);
      _state = _state.copyWith(position: clamped);
      notifyListeners();
    } else if (_state.connected) {
      await _method.invokeMethod<void>('seek', {'positionMs': clamped.inMilliseconds});
    }
  }

  /// Refreshes Google Cast status once (used while remote sheet is open).
  Future<void> refreshStatus() async {
    if (_activeDlna != null) {
      final info = await _dlna.getPositionInfo(_activeDlna!);
      if (info != null) {
        _state = _state.copyWith(
          position: info.position,
          duration: info.duration,
        );
        notifyListeners();
      }
      return;
    }
    if (!_state.connected) return;
    try {
      final st = await _method.invokeMapMethod<String, dynamic>('status');
      if (st != null) {
        _state = _state.copyWith(
          connected: st['connected'] == true,
          playing: st['playing'] == true,
          buffering: st['buffering'] == true,
          position: Duration(
            milliseconds: (st['positionMs'] as num?)?.toInt() ?? 0,
          ),
          duration: Duration(
            milliseconds: (st['durationMs'] as num?)?.toInt() ?? 0,
          ),
        );
        notifyListeners();
      }
    } catch (_) {}
  }

  Future<void> stopAndDisconnect() async {
    _stopDlnaPolling();
    if (_activeDlna != null) {
      try {
        await _dlna.stop(_activeDlna!);
      } catch (_) {}
      _activeDlna = null;
    } else if (_state.connected) {
      try {
        await _method.invokeMethod<void>('stop');
      } catch (_) {}
    }
    await _relay.dispose();
    _state = const CastPlaybackState();
    notifyListeners();
  }

  void _startDlnaPolling() {
    _stopDlnaPolling();
    _dlnaPollTimer = Timer.periodic(const Duration(seconds: 2), (_) async {
      final dev = _activeDlna;
      if (dev == null) return;
      final info = await _dlna.getPositionInfo(dev);
      if (info == null) return;
      _state = _state.copyWith(
        position: info.position,
        duration: info.duration,
      );
      notifyListeners();
    });
  }

  void _stopDlnaPolling() {
    _dlnaPollTimer?.cancel();
    _dlnaPollTimer = null;
  }

  @override
  void dispose() {
    _stopDlnaPolling();
    _eventSub?.cancel();
    _eventSub = null;
    unawaited(stopDiscovery());
    unawaited(_relay.dispose());
    super.dispose();
  }
}
