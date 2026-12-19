/// Hidden (unattached) WebView session for scrapers whose source cannot be
/// reached over plain HTTP - pages behind Cloudflare Turnstile, or manifests
/// that only exist inside a real browser's JS render.
///
/// Used like: [open] a URL, [evalJsAsync] inside it (Promises are awaited;
/// results are JSON-stringified unless the expression already returns a
/// string), then [dispose]. Everything is best-effort: any failure (no WebView
/// on this platform, Turnstile not solved, timeout) yields null, never throws.
library;

import 'dart:async';

import 'package:webview_flutter/webview_flutter.dart';

import '../../shared/logger.dart';

class HiddenWebView {
  HiddenWebView({
    required this.userAgent,
    this.loadTimeout = const Duration(seconds: 30),
  });

  final String userAgent;
  final Duration loadTimeout;

  WebViewController? _controller;
  int _chan = 0;
  bool _disposed = false;

  Future<void> _ensureController() async {
    if (_controller != null) return;
    final c = WebViewController();
    await c.setJavaScriptMode(JavaScriptMode.unrestricted);
    await c.setUserAgent(userAgent);
    _controller = c;
  }

  /// Navigate to [url]. [headers] are passed to the request (e.g. `Referer`).
  /// Returns false when no WebView is available or the load throws.
  Future<bool> open(
    String url, {
    Map<String, String> headers = const {},
  }) async {
    if (_disposed) return false;
    try {
      await _ensureController();
      final c = _controller!;
      await c
          .loadRequest(Uri.parse(url), headers: headers)
          .timeout(loadTimeout);
      return true;
    } catch (e) {
      log('hidden_webview: open failed $url: $e');
      return false;
    }
  }

  /// Run [script] - an expression or async IIFE - and return its string result.
  /// Objects are JSON-stringified; plain strings come back raw; `null` on
  /// error/timeout. Async results are awaited (JS channel bridge).
  Future<String?> evalJsAsync(
    String script, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (_disposed) return null;
    final c = _controller;
    if (c == null) return null;
    final channel = 'JsBridge${_chan++}';
    final completer = Completer<String?>();
    try {
      await c.addJavaScriptChannel(
        channel,
        onMessageReceived: (m) {
          if (!completer.isCompleted) completer.complete(m.message);
        },
      );
    } catch (e) {
      log('hidden_webview: channel failed: $e');
      return null;
    }
    // Wrap: `script` is evaluated, awaited if it returns a Promise, result
    // stringified. Strings pass through raw; objects get JSON.
    final wrapped =
        '''
(async () => {
  try {
    const __r = await ($script);
    if (__r == null) { $channel.postMessage(''); return; }
    if (typeof __r === 'string') { $channel.postMessage(__r); return; }
    $channel.postMessage(JSON.stringify(__r));
  } catch (e) {
    $channel.postMessage('');
    try { $channel.postMessage(JSON.stringify({__error: String(e)})); } catch (_) {}
  }
})();
''';
    // (The trailing `postMessage('')` in catch never fires when the first
    // `postMessage` already completed; `Completer` ignores duplicates.)
    try {
      await c.runJavaScript(wrapped);
    } catch (e) {
      log('hidden_webview: runJavaScript failed: $e');
      return null;
    }
    final out = await completer.future.timeout(timeout, onTimeout: () => null);
    return (out == null || out.isEmpty) ? null : out;
  }

  Future<void> dispose() async {
    _disposed = true;
    _controller = null;
  }
}
