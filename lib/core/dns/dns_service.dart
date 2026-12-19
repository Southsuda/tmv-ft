/// Per-app DNS-over-HTTPS (DoH) resolver and Dart `HttpOverrides`.
///
/// Allows users to switch DNS inside TMovies alone — without changing device
/// settings or running a VPN — across Cloudflare (`1.1.1.1`), AdGuard DNS (which
/// blocks ad & tracker domains at lookup time), and Google (`8.8.8.8`).
///
/// Works for all Dart HTTP traffic (`Dio`, `HttpClient`, TMDB API, scrapers,
/// subtitles, cached images) while preserving TLS SNI and proxy settings via
/// [HttpClient.connectionFactory] + [SecureSocket.secure], and mirrors the
/// selected provider to Android native Media3 playback via `com.tmovies.flutter/native`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../../shared/logger.dart';

enum DnsProvider {
  systemDefault(
    label: 'System Default',
    subtitle: 'Use device or router DNS',
    dohUrl: null,
  ),
  adGuard(
    label: 'AdGuard',
    subtitle: '94.140.14.14 · Blocks ads & trackers',
    dohUrl: 'https://94.140.14.14/dns-query',
  ),
  cloudflare(
    label: 'Cloudflare',
    subtitle: '1.1.1.1 · Fast & private (bypasses ISP DNS)',
    dohUrl: 'https://1.1.1.1/dns-query',
  ),
  google(
    label: 'Google',
    subtitle: '8.8.8.8 · Google Public DNS',
    dohUrl: 'https://8.8.8.8/dns-query',
  );

  const DnsProvider({
    required this.label,
    required this.subtitle,
    required this.dohUrl,
  });

  final String label;
  final String subtitle;
  final String? dohUrl;

  bool get isCustom => dohUrl != null;

  static List<String> get labels => [for (final p in values) p.label];

  static DnsProvider fromLabel(String? raw) {
    if (raw == null || raw.isEmpty) return DnsProvider.systemDefault;
    final lower = raw.trim().toLowerCase();
    for (final p in values) {
      if (p.label.toLowerCase() == lower || p.name.toLowerCase() == lower) {
        return p;
      }
    }
    return DnsProvider.systemDefault;
  }
}

class DnsWireResponse {
  const DnsWireResponse({
    required this.rcode,
    required this.addresses,
    required this.minTtlSeconds,
    required this.blocked,
  });

  final int rcode;
  final List<InternetAddress> addresses;
  final int minTtlSeconds;
  final bool blocked;

  bool get isNxDomain => rcode == 3;
}

class DnsResolution {
  const DnsResolution({
    required this.addresses,
    required this.blocked,
    required this.fromFallback,
  });

  const DnsResolution.fallback()
      : addresses = const [],
        blocked = false,
        fromFallback = true;

  const DnsResolution.blocked()
      : addresses = const [],
        blocked = true,
        fromFallback = false;

  final List<InternetAddress> addresses;
  final bool blocked;
  final bool fromFallback;
}

class _DnsCacheEntry {
  const _DnsCacheEntry({
    required this.resolution,
    required this.expiresAt,
  });

  final DnsResolution resolution;
  final DateTime expiresAt;

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

/// Minimal RFC 1035 / RFC 8484 binary DNS encoder and decoder.
class DnsPacketCodec {
  static Uint8List encodeQuery(String host, {int qtype = 1}) {
    final trimmed = host.endsWith('.') ? host.substring(0, host.length - 1) : host;
    final out = BytesBuilder(copy: false);
    // Header: ID=0x0000 (RFC 8484 recommendation), Flags=0x0100 (RD=1), QDCOUNT=1
    out.add(const [0x00, 0x00, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]);
    for (final label in trimmed.split('.')) {
      if (label.isEmpty) continue;
      final bytes = utf8.encode(label);
      if (bytes.length > 63) {
        throw ArgumentError.value(host, 'host', 'DNS label exceeds 63 bytes');
      }
      out.addByte(bytes.length);
      out.add(bytes);
    }
    out.addByte(0);
    out.add([(qtype >> 8) & 0xFF, qtype & 0xFF]);
    out.add(const [0x00, 0x01]); // QCLASS = IN
    return out.toBytes();
  }

  static DnsWireResponse decodeResponse(Uint8List packet) {
    if (packet.length < 12) {
      throw const FormatException('DNS response shorter than 12-byte header');
    }
    final flags = (packet[2] << 8) | packet[3];
    final rcode = flags & 0x0F;
    final qdCount = (packet[4] << 8) | packet[5];
    final anCount = (packet[6] << 8) | packet[7];

    var offset = 12;
    for (var q = 0; q < qdCount; q++) {
      offset = _skipName(packet, offset);
      if (offset + 4 > packet.length) {
        throw const FormatException('Truncated DNS question section');
      }
      offset += 4;
    }

    final addresses = <InternetAddress>[];
    var minTtl = 300;
    var hasTtl = false;
    var blocked = false;

    for (var a = 0; a < anCount; a++) {
      if (offset >= packet.length) break;
      offset = _skipName(packet, offset);
      if (offset + 10 > packet.length) break;

      final type = (packet[offset] << 8) | packet[offset + 1];
      final cls = (packet[offset + 2] << 8) | packet[offset + 3];
      final ttl = (packet[offset + 4] << 24) |
          (packet[offset + 5] << 16) |
          (packet[offset + 6] << 8) |
          packet[offset + 7];
      final rdLength = (packet[offset + 8] << 8) | packet[offset + 9];
      offset += 10;

      if (offset + rdLength > packet.length) break;
      final rdata = packet.sublist(offset, offset + rdLength);
      offset += rdLength;

      if (cls != 1) continue;
      if (type == 1 && rdLength == 4) {
        final addr = InternetAddress.fromRawAddress(rdata);
        if (_isUnspecified(rdata)) {
          blocked = true;
        } else {
          addresses.add(addr);
        }
        if (!hasTtl || ttl < minTtl) {
          minTtl = ttl;
          hasTtl = true;
        }
      } else if (type == 28 && rdLength == 16) {
        final addr = InternetAddress.fromRawAddress(rdata);
        if (_isUnspecified(rdata)) {
          blocked = true;
        } else {
          addresses.add(addr);
        }
        if (!hasTtl || ttl < minTtl) {
          minTtl = ttl;
          hasTtl = true;
        }
      }
    }

    if (rcode == 3) {
      blocked = true;
    }

    final clampedTtl = hasTtl ? minTtl.clamp(30, 3600) : 60;
    return DnsWireResponse(
      rcode: rcode,
      addresses: addresses,
      minTtlSeconds: clampedTtl,
      blocked: blocked && addresses.isEmpty,
    );
  }

  static bool _isUnspecified(Uint8List raw) {
    for (final b in raw) {
      if (b != 0) return false;
    }
    return true;
  }

  static int _skipName(Uint8List packet, int start) {
    var offset = start;
    var jumps = 0;
    while (offset < packet.length) {
      final len = packet[offset];
      if (len == 0) {
        return offset + 1;
      }
      if ((len & 0xC0) == 0xC0) {
        if (offset + 1 >= packet.length) {
          throw const FormatException('Truncated DNS name pointer');
        }
        return offset + 2;
      }
      offset += 1 + len;
      jumps++;
      if (jumps > 64) {
        throw const FormatException('DNS name exceeded max label count');
      }
    }
    throw const FormatException('Unterminated DNS name');
  }
}

class DnsService {
  DnsService({
    HttpClient Function()? httpClientFactory,
    MethodChannel? nativeChannel,
  })  : _httpClientFactory = httpClientFactory ?? HttpClient.new,
        _nativeChannel = nativeChannel ?? const MethodChannel('com.tmovies.flutter/native');

  static final DnsService instance = DnsService();

  final HttpClient Function() _httpClientFactory;
  final MethodChannel _nativeChannel;

  DnsProvider _provider = DnsProvider.systemDefault;
  final Map<String, _DnsCacheEntry> _cache = {};
  final Map<String, Future<DnsResolution>> _inFlight = {};

  DnsProvider get currentProvider => _provider;

  void setProvider(String label) {
    final next = DnsProvider.fromLabel(label);
    if (_provider != next) {
      _cache.clear();
      _provider = next;
      log('dns: switched provider to ${next.label}');
    }
    unawaited(_syncNative(next.label));
  }

  Future<void> _syncNative(String label) async {
    try {
      await _nativeChannel.invokeMethod<void>('setCustomDns', {'provider': label});
    } on MissingPluginException {
      // Ignored in tests or non-Android platforms.
    } catch (e) {
      log('dns: native sync failed: $e');
    }
  }

  static bool shouldBypass(String host) {
    if (host.isEmpty) return true;
    final lower = host.toLowerCase();
    if (lower == 'localhost' || lower.endsWith('.local')) return true;
    return InternetAddress.tryParse(host) != null;
  }

  Future<DnsResolution> resolveHost(String host) async {
    final provider = _provider;
    if (!provider.isCustom || shouldBypass(host)) {
      return const DnsResolution.fallback();
    }

    final normalizedHost = host.toLowerCase();
    final key = '${provider.name}|$normalizedHost';
    final cached = _cache[key];
    if (cached != null && !cached.isExpired) {
      return cached.resolution;
    }

    final existing = _inFlight[key];
    if (existing != null) return existing;

    final task = _queryWithCache(key, normalizedHost, provider).whenComplete(() {
      _inFlight.remove(key);
    });
    _inFlight[key] = task;
    return task;
  }

  Future<DnsResolution> _queryWithCache(
    String cacheKey,
    String host,
    DnsProvider provider,
  ) async {
    final dohUrl = provider.dohUrl;
    if (dohUrl == null) return const DnsResolution.fallback();

    try {
      // Prefer IPv4 (A) first so Android TV / IPv4-only routers don't stall on AAAA.
      final v4 = await _queryType(dohUrl, host, 1);
      if (v4.blocked) {
        log('dns: ${provider.label} blocked $host');
        const res = DnsResolution.blocked();
        _cache[cacheKey] = _DnsCacheEntry(
          resolution: res,
          expiresAt: DateTime.now().add(Duration(seconds: v4.minTtlSeconds)),
        );
        return res;
      }
      if (v4.addresses.isNotEmpty) {
        final res = DnsResolution(
          addresses: v4.addresses,
          blocked: false,
          fromFallback: false,
        );
        _cache[cacheKey] = _DnsCacheEntry(
          resolution: res,
          expiresAt: DateTime.now().add(Duration(seconds: v4.minTtlSeconds)),
        );
        return res;
      }

      // Fallback to AAAA if host is IPv6-only.
      final v6 = await _queryType(dohUrl, host, 28);
      if (v6.blocked) {
        const res = DnsResolution.blocked();
        _cache[cacheKey] = _DnsCacheEntry(
          resolution: res,
          expiresAt: DateTime.now().add(Duration(seconds: v6.minTtlSeconds)),
        );
        return res;
      }
      if (v6.addresses.isNotEmpty) {
        final res = DnsResolution(
          addresses: v6.addresses,
          blocked: false,
          fromFallback: false,
        );
        _cache[cacheKey] = _DnsCacheEntry(
          resolution: res,
          expiresAt: DateTime.now().add(Duration(seconds: v6.minTtlSeconds)),
        );
        return res;
      }

      return const DnsResolution.fallback();
    } catch (e) {
      log('dns: ${provider.label} lookup failed for $host ($e) — falling back to system DNS');
      return const DnsResolution.fallback();
    }
  }

  Future<DnsWireResponse> _queryType(String dohBaseUrl, String host, int qtype) async {
    final wire = DnsPacketCodec.encodeQuery(host, qtype: qtype);
    final b64 = base64Url.encode(wire).replaceAll('=', '');
    final uri = Uri.parse('$dohBaseUrl?dns=$b64');

    final client = _httpClientFactory()
      ..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.getUrl(uri).timeout(const Duration(seconds: 4));
      req.headers.set('accept', 'application/dns-message');
      final res = await req.close().timeout(const Duration(seconds: 4));
      final bytes = await res
          .fold<BytesBuilder>(BytesBuilder(copy: false), (b, chunk) => b..add(chunk))
          .timeout(const Duration(seconds: 4));
      if (res.statusCode != 200) {
        throw HttpException('DoH HTTP ${res.statusCode}', uri: uri);
      }
      return DnsPacketCodec.decodeResponse(bytes.takeBytes());
    } finally {
      client.close(force: true);
    }
  }

  /// Live diagnostic check invoked from Settings to confirm the active DNS
  /// provider resolves hosts cleanly.
  Future<({bool ok, int elapsedMs, String detail})> testConnection({
    String host = 'api.themoviedb.org',
  }) async {
    final sw = Stopwatch()..start();
    final provider = _provider;
    if (!provider.isCustom) {
      try {
        final list = await InternetAddress.lookup(host).timeout(const Duration(seconds: 5));
        sw.stop();
        if (list.isEmpty) {
          return (ok: false, elapsedMs: sw.elapsedMilliseconds, detail: 'No addresses returned');
        }
        return (
          ok: true,
          elapsedMs: sw.elapsedMilliseconds,
          detail: 'System DNS resolved $host → ${list.first.address} (${sw.elapsedMilliseconds}ms)',
        );
      } catch (e) {
        sw.stop();
        return (ok: false, elapsedMs: sw.elapsedMilliseconds, detail: 'System DNS failed: $e');
      }
    }

    try {
      // Force a fresh uncached query so latency and reachability are real.
      final res = await _queryType(provider.dohUrl!, host, 1);
      sw.stop();
      if (res.blocked || res.addresses.isEmpty) {
        return (
          ok: false,
          elapsedMs: sw.elapsedMilliseconds,
          detail: '${provider.label} returned no address (rcode=${res.rcode})',
        );
      }
      return (
        ok: true,
        elapsedMs: sw.elapsedMilliseconds,
        detail: '${provider.label} resolved $host → ${res.addresses.first.address} (${sw.elapsedMilliseconds}ms)',
      );
    } catch (e) {
      sw.stop();
      return (
        ok: false,
        elapsedMs: sw.elapsedMilliseconds,
        detail: '${provider.label} unreachable: $e',
      );
    }
  }
}

/// Global [HttpOverrides] routing Dart HTTP/HTTPS connections through
/// [DnsService] while keeping TLS SNI and certificate verification pointed at
/// the original URI hostname.
class DnsHttpOverrides extends HttpOverrides {
  DnsHttpOverrides(this.service);

  final DnsService service;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) async {
      final defaultPort = uri.scheme == 'https' ? 443 : 80;
      final port = proxyPort ?? (uri.hasPort ? uri.port : defaultPort);

      if (proxyHost != null && proxyHost.isNotEmpty) {
        return Socket.startConnect(proxyHost, port);
      }

      final host = uri.host;
      if (!service.currentProvider.isCustom || DnsService.shouldBypass(host)) {
        return _connectTarget(uri, host, port, context);
      }

      final resolved = await service.resolveHost(host);
      if (resolved.blocked) {
        throw SocketException(
          'Blocked by ${service.currentProvider.label} DNS: $host',
          port: port,
        );
      }
      if (resolved.addresses.isEmpty) {
        return _connectTarget(uri, host, port, context);
      }

      return _connectTarget(uri, resolved.addresses.first, port, context);
    };
    return client;
  }

  Future<ConnectionTask<Socket>> _connectTarget(
    Uri uri,
    Object target,
    int port,
    SecurityContext? context,
  ) async {
    if (uri.scheme != 'https') {
      return Socket.startConnect(target, port);
    }
    if (target is String && target == uri.host) {
      return SecureSocket.startConnect(target, port, context: context);
    }
    final rawTask = await Socket.startConnect(target, port);
    final secureFuture = rawTask.socket.then(
      (s) => SecureSocket.secure(s, host: uri.host, context: context),
    );
    return ConnectionTask.fromSocket(secureFuture, rawTask.cancel);
  }
}
