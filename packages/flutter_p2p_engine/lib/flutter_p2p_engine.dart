import 'flutter_p2p_engine_platform_interface.dart';

const String version = "1.3.0";

class FlutterP2pEngine {
  static FlutterP2pEnginePlatform get _platform =>
      FlutterP2pEnginePlatform.instance;

  /// Create a new instance with token and the specified config.
  static Future<int> init(
    token, {
    required P2pConfig config,
    void Function(Map<String, dynamic>)? infoListener,
    bufferedDurationGeneratorEnable = false,
  }) =>
      _platform.init(token,
          config: config,
          infoListener: infoListener,
          bufferedDurationGeneratorEnable: bufferedDurationGeneratorEnable);

  /// Get parsed local stream url by passing the original stream url(m3u8) to CBP2pEngine instance.
  static Future<String?> parseStreamURL(
    String sourceUrl, {
    String? videoId,
    Duration Function()? bufferedDurationGenerator,
  }) =>
      _platform.parseStreamURL(
        sourceUrl,
        videoId: videoId,
        bufferedDurationGenerator: bufferedDurationGenerator,
      );

  /// Get the connection state of p2p engine. 获取P2P Engine的连接状态
  static Future<bool> isConnected() => _platform.isConnected();

  /// Restart p2p engine.
  static Future<void> restartP2p() => _platform.restartP2p();

  /// Stop p2p and free used resources.
  static Future<void> stopP2p() => _platform.stopP2p();

  /// Get the peer ID of p2p engine. 获取P2P Engine的peer ID
  static Future<String> getPeerId() => _platform.getPeerId();

  static Future<String> getSDKVersion() => _platform.getSDKVersion();

  static Future<void> notifyPlaybackStalled() =>
      _platform.notifyPlaybackStalled();

  static Future<void> setHttpHeadersForHls(Map<String, String>? headers) =>
      _platform.setHttpHeadersForHls(headers);

  static Future<void> setHttpHeadersForDash(Map<String, String>? headers) =>
      _platform.setHttpHeadersForDash(headers);

  static Future<void> shutdown() => _platform.shutdown();
}

/// Print log level.
enum P2pLogLevel {
  none,
  debug,
  info,
  warn,
  error,
}

/// tracker服务器地址所在国家的枚举
enum TrackerZone {
  Europe,
  HongKong,
  USA,
  China,
}

/// The configuration of p2p engine.
class P2pConfig {
  final P2pLogLevel logLevel;
  final bool logEnabled;
  final String? signalConfig;

  /// Multi-endpoint signal lists (RBTV+ `signalsConfig(main, backup)`).
  /// When [signalMain] is non-empty it wins over [signalConfig].
  final List<String>? signalMain;
  final List<String>? signalBackup;
  final String? announce;

  /// Multi-endpoint tracker list (RBTV+ `announces(array)`).
  /// When non-empty it wins over [announce].
  final List<String>? announces;
  final int? diskCacheLimit;
  final int? memoryCacheCountLimit;
  final bool p2pEnabled;
  final Duration? downloadTimeout;
  final Duration? dcDownloadTimeout;
  final String? tag;
  final int localPortHls;
  final int localPortDash;
  final int? maxPeerConnections;
  final bool useHttpRange;
  final bool wifiOnly;
  final bool prefetchOnly;
  final bool downloadOnly;
  final Map<String, String>? httpHeadersForHls;
  final Map<String, String>? httpHeadersForDash;
  final bool isSetTopBox;
  final bool sharePlaylist;
  final bool logPersistent;
  final bool? fastStartup;
  final bool? geoIpPreflight;
  final bool? useStrictHlsSegmentId;
  final List<String>? dashMediaFiles;
  final double? playlistTimeOffset;
  final int? maxMediaFilesInPlaylist;

  /// How many segments the proxy must have served before the tracker is created.
  /// The SDK gate is literally
  /// `mediaRequestCount >= config.getStartFromSegmentOffset()` in
  /// `M3u8Proxy$HttpServer.handleMediaFile`; with the default the engine never
  /// joins a swarm for a feed whose segments cannot be fetched at all.
  final int? startFromSegmentOffset;
  final TrackerZone? trackerZone;

  P2pConfig({
    this.logLevel = P2pLogLevel.warn,
    this.signalConfig, //: 'wss://signal.cdnbye.com',
    this.signalMain,
    this.signalBackup,
    this.announce, //: 'https://tracker.cdnbye.com/v1',
    this.announces,
    this.diskCacheLimit,
    this.memoryCacheCountLimit,
    this.p2pEnabled = true,
    this.downloadTimeout,
    this.dcDownloadTimeout,
    // RBTV+ calls `withTag(null)`: no custom tag is reported to the tracker.
    // The upstream default ("flutter-1.3.0") identifies a non-RB client.
    this.tag,
    this.localPortHls = 0,
    this.localPortDash = 0,
    this.maxPeerConnections,
    this.useHttpRange = true,
    this.wifiOnly = false,
    this.prefetchOnly = false,
    this.downloadOnly = false,
    this.httpHeadersForHls,
    this.httpHeadersForDash,
    this.isSetTopBox = false,
    this.logEnabled = false,
    this.logPersistent = false,
    this.sharePlaylist = false,
    this.dashMediaFiles,
    this.trackerZone,
    this.playlistTimeOffset,
    this.maxMediaFilesInPlaylist,
    this.startFromSegmentOffset,
    this.fastStartup,
    this.geoIpPreflight,
    this.useStrictHlsSegmentId,
  });

  P2pConfig.byDefault() : this();

  Map<String, dynamic> get toMap => {
        'logEnabled': logEnabled,
        'logLevel': logLevel.index,
        'signalConfig': signalConfig,
        'signalMain': signalMain,
        'signalBackup': signalBackup,
        'announce': announce,
        'announces': announces,
        'diskCacheLimit': diskCacheLimit,
        'memoryCacheCountLimit': memoryCacheCountLimit,
        'p2pEnabled': p2pEnabled,
        'downloadTimeout': downloadTimeout?.inSeconds,
        'dcDownloadTimeout': dcDownloadTimeout?.inSeconds,
        'tag': tag,
        'localPortHls': localPortHls,
        'localPortDash': localPortDash,
        'maxPeerConnections': maxPeerConnections,
        'useHttpRange': useHttpRange,
        'wifiOnly': wifiOnly,
        'prefetchOnly': prefetchOnly,
        'downloadOnly': downloadOnly,
        'httpHeadersForHls': httpHeadersForHls ?? {},
        'httpHeadersForDash': httpHeadersForDash ?? {},
        'isSetTopBox': isSetTopBox,
        'sharePlaylist': sharePlaylist,
        'logPersistent': logPersistent,
        'dashMediaFiles': dashMediaFiles,
        'trackerZone': trackerZone?.index,
        'playlistTimeOffset': playlistTimeOffset,
        'maxMediaFilesInPlaylist': maxMediaFilesInPlaylist,
        'startFromSegmentOffset': startFromSegmentOffset,
        'fastStartup': fastStartup,
        'geoIpPreflight': geoIpPreflight,
        'useStrictHlsSegmentId': useStrictHlsSegmentId,
      };
}
