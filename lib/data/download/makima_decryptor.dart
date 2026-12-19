/// Decrypts the 1shows download payload with the site's own `makimaDL` WASM.
///
/// The cipher is custom (the WASM is the only practical decoder), so rather
/// than reimplementing it this runs the same WASM in a local HTML page inside a
/// hidden `webview_flutter` view. Nothing is loaded from 1shows.org: Dart
/// fetches the manifest, WASM bytes, token and payload, then embeds them in the
/// page. No CORS, no third-party page.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../shared/logger.dart';

abstract class MakimaDecryptor {
  Future<String> decrypt(Map<dynamic, dynamic> payload, String token);
}

class MakimaDecryptException implements Exception {
  MakimaDecryptException(this.message);

  final String message;

  @override
  String toString() => 'MakimaDecryptException($message)';
}

class WebViewMakimaDecryptor implements MakimaDecryptor {
  WebViewMakimaDecryptor({
    Dio? dio,
    this.siteBaseUrl = 'https://www.1shows.org',
    this.userAgent =
        'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
    this.timeout = const Duration(seconds: 45),
  })  : _dio = dio ?? Dio(),
        _wasmDio = dio ?? Dio();

  final Dio _dio;
  final Dio _wasmDio;
  final String siteBaseUrl;
  final String userAgent;
  final Duration timeout;

  WebViewController? _controller;
  Completer<String>? _pending;
  Timer? _pendingTimer;
  Future<void> _queue = Future<void>.value();

  Uint8List? _wasmBytes;
  Map<String, String>? _exports;
  Future<void>? _loadingWasm;

  /// The mirror loader dialog owns the WebView and registers it here before
  /// asking for the list.
  void attach(WebViewController controller) {
    _controller = controller;
    controller.setJavaScriptMode(JavaScriptMode.unrestricted);
    controller.addJavaScriptChannel(
      'MakimaResult',
      onMessageReceived: _onMessage,
    );
  }

  void detach() {
    if (_pending != null && !_pending!.isCompleted) {
      _pending!.completeError(
        MakimaDecryptException('WebView detached before decryption finished'),
      );
    }
    _pending = null;
    _pendingTimer?.cancel();
    _pendingTimer = null;
    _controller = null;
  }

  @override
  Future<String> decrypt(Map<dynamic, dynamic> payload, String token) {
    final result = Completer<String>();
    _queue = _queue.then((_) async {
      try {
        result.complete(await _decryptOnce(payload, token));
      } catch (e, st) {
        result.completeError(e, st);
      }
    });
    return result.future;
  }

  Future<String> _decryptOnce(
    Map<dynamic, dynamic> payload,
    String token,
  ) async {
    final controller = _controller;
    if (controller == null) {
      throw MakimaDecryptException('WebView is not attached');
    }

    await _ensureWasm();
    final html = _buildHtml(payload, token);
    final completer = Completer<String>();
    _pending = completer;
    _pendingTimer = Timer(timeout, () {
      if (!completer.isCompleted) {
        completer.completeError(
          MakimaDecryptException('WebView decryption timed out'),
        );
      }
    });

    try {
      await controller.loadHtmlString(html);
      final plain = await completer.future;
      return plain;
    } finally {
      _pendingTimer?.cancel();
      _pendingTimer = null;
      if (identical(_pending, completer)) _pending = null;
    }
  }

  Future<void> _ensureWasm() {
    if (_wasmBytes != null && _exports != null) return Future<void>.value();
    return _loadingWasm ??= _loadWasm().whenComplete(() => _loadingWasm = null);
  }

  Future<void> _loadWasm() async {
    final manifestRes = await _dio.get<Object?>(
      '$siteBaseUrl/makimaDL-manifest.json',
      options: Options(
        responseType: ResponseType.json,
        headers: {
          'User-Agent': userAgent,
          'Accept': 'application/json',
        },
      ),
    );
    final manifest = manifestRes.data;
    if (manifest is! Map) {
      throw MakimaDecryptException('makimaDL manifest is not JSON');
    }
    final wasmPath = manifest['url']?.toString() ?? '';
    final exports = manifest['exports'];
    if (wasmPath.isEmpty || exports is! Map) {
      throw MakimaDecryptException('makimaDL manifest is incomplete');
    }

    final wasmRes = await _wasmDio.get<List<int>>(
      '$siteBaseUrl$wasmPath',
      options: Options(
        responseType: ResponseType.bytes,
        headers: {'User-Agent': userAgent, 'Accept': '*/*'},
      ),
    );
    final bytes = wasmRes.data;
    if (bytes == null || bytes.isEmpty) {
      throw MakimaDecryptException('makimaDL WASM is empty');
    }

    _wasmBytes = Uint8List.fromList(bytes);
    _exports = {
      for (final entry in exports.entries)
        entry.key.toString(): entry.value.toString(),
    };
    log('makimaDL: wasm fetched (${bytes.length} bytes)');
  }

  void _onMessage(JavaScriptMessage message) {
    final pending = _pending;
    if (pending == null || pending.isCompleted) return;
    final text = message.message;
    if (text.startsWith('__error__:')) {
      pending.completeError(
        MakimaDecryptException(text.substring('__error__:'.length)),
      );
    } else {
      pending.complete(text);
    }
  }

  String _buildHtml(Map<dynamic, dynamic> payload, String token) {
    final wasm = base64Encode(_wasmBytes!);
    final exports = jsonEncode(_exports!);
    final data = jsonEncode(payload);
    final tokenJson = jsonEncode(token);

    return '''
<!doctype html>
<html><head><meta charset="utf-8"></head>
<body style="background:transparent">
<script>
const wasmB64 = "$wasm";
const exportsMap = $exports;
const payload = $data;
const token = $tokenJson;
function b64ToBytes(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
function hexToBytes(hex) {
  const out = new Uint8Array(hex.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(hex.substr(i * 2, 2), 16);
  return out;
}
WebAssembly.instantiate(b64ToBytes(wasmB64), {
  env: { abort: function () { throw new Error('wasm abort'); } }
}).then(({ instance }) => {
  const e = instance.exports;
  const alloc = e[exportsMap.alloc];
  const reset = e[exportsMap.reset];
  const decrypt = e[exportsMap.decryptDownload];
  const mem = e.memory;
  const put = (bytes) => {
    const ptr = alloc(bytes.length);
    new Uint8Array(mem.buffer).set(bytes, ptr);
    return { ptr, len: bytes.length };
  };
  const key = put(hexToBytes(token));
  const iv = put(hexToBytes(payload.iv));
  const ct = put(hexToBytes(payload.ct));
  const tag = put(hexToBytes(payload.tag));
  const out = alloc(ct.len);
  const n = decrypt(key.ptr, key.len, iv.ptr, iv.len, ct.ptr, ct.len, tag.ptr, tag.len, out);
  if (n < 0) throw new Error('makimaDL decrypt failed');
  const bytes = new Uint8Array(mem.buffer, out, n);
  const text = new TextDecoder().decode(bytes);
  reset();
  MakimaResult.postMessage(text);
}).catch((err) => {
  MakimaResult.postMessage('__error__:' + String(err && err.message ? err.message : err));
});
</script>
</body></html>
''';
  }
}
