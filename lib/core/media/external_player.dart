import 'dart:developer';
import 'package:flutter/services.dart';

import 'stream_proxy_server.dart';

class ExternalPlayer {
  static const _channel = MethodChannel('com.tmovies.flutter/native');

  /// Launch the stream in an external player (e.g. Just Player, VLC, Nova, MX Player).
  ///
  /// Remote HTTP/HTTPS streams are automatically routed through [StreamProxyServer]
  /// so that required headers (User-Agent, Referer) and Range seeking work reliably
  /// without triggering 403 Forbidden errors in external players.
  static Future<bool> open({
    required String url,
    String? title,
    Map<String, String>? headers,
    String? preferredPackage,
  }) async {
    try {
      String playUrl = url;
      if (url.startsWith('http://') || url.startsWith('https://')) {
        playUrl = await StreamProxyServer.instance.getProxiedUrl(
          url,
          headers: headers,
        );
        log('ExternalPlayer: proxied $url -> $playUrl');
      }

      final res = await _channel.invokeMethod<bool>('openExternalPlayer', {
        'url': playUrl,
        'title': title,
        'headers': headers,
        'package': preferredPackage,
      });
      return res ?? true;
    } catch (e) {
      log('ExternalPlayer error: $e');
      return false;
    }
  }
}
