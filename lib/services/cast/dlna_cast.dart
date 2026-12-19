import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Discovers and controls DLNA / UPnP MediaRenderer devices on the local Wi-Fi
/// network (LG, Samsung, Sony, Android TV, Kodi, VLC, etc.) via SSDP + SOAP.
class DlnaDevice {
  const DlnaDevice({
    required this.id,
    required this.name,
    required this.location,
    required this.avTransportControlUrl,
    this.manufacturer = '',
  });

  final String id;
  final String name;
  final String location;
  final String avTransportControlUrl;
  final String manufacturer;
}

class DlnaClient {
  static const _ssdpAddr = '239.255.255.250';
  static const _ssdpPort = 1900;
  static const _avTransportUrn = 'urn:schemas-upnp-org:service:AVTransport:1';

  /// Sends SSDP M-SEARCH probes and parses unique AVTransport renderers.
  Future<List<DlnaDevice>> discover({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    final locations = <String>{};
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;

      final targets = [
        _avTransportUrn,
        'urn:schemas-upnp-org:device:MediaRenderer:1',
      ];
      for (final st in targets) {
        final msg = 'M-SEARCH * HTTP/1.1\r\n'
            'HOST: $_ssdpAddr:$_ssdpPort\r\n'
            'MAN: "ssdp:discover"\r\n'
            'MX: 2\r\n'
            'ST: $st\r\n\r\n';
        socket.send(
          utf8.encode(msg),
          InternetAddress(_ssdpAddr),
          _ssdpPort,
        );
      }

      final completer = Completer<void>();
      final sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket?.receive();
        if (dg == null) return;
        final text = utf8.decode(dg.data, allowMalformed: true);
        final loc = parseSsdpLocation(text);
        if (loc != null && loc.isNotEmpty) {
          locations.add(loc);
        }
      });

      Timer(timeout, () {
        if (!completer.isCompleted) completer.complete();
      });
      await completer.future;
      await sub.cancel();
    } catch (_) {
      // Network/multicast may be unavailable on emulators or offline devices.
    } finally {
      socket?.close();
    }

    if (locations.isEmpty) return const [];

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final results = await Future.wait(
        locations.map((loc) => _fetchDeviceDescription(client, loc)),
      );
      final byId = <String, DlnaDevice>{};
      for (final d in results) {
        if (d != null) byId[d.id] = d;
      }
      return byId.values.toList();
    } finally {
      client.close(force: true);
    }
  }

  Future<DlnaDevice?> _fetchDeviceDescription(
    HttpClient client,
    String location,
  ) async {
    try {
      final uri = Uri.parse(location);
      final req = await client.getUrl(uri);
      final res = await req.close();
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
      final xml = utf8.decode(bytes, allowMalformed: true);
      return parseDeviceDescriptionXml(xml, location: location);
    } catch (_) {
      return null;
    }
  }

  Future<void> setUriAndPlay(
    DlnaDevice device, {
    required String mediaUrl,
    required String title,
    String contentType = 'video/mp4',
    Duration? startAt,
  }) async {
    final escapedUrl = _xmlEscape(mediaUrl);
    final escapedTitle = _xmlEscape(title);
    final didl = _xmlEscape(
      '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
      'xmlns:dc="http://purl.org/dc/elements/1.1/" '
      'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/">'
      '<item id="0" parentID="-1" restricted="1">'
      '<dc:title>$escapedTitle</dc:title>'
      '<upnp:class>object.item.videoItem</upnp:class>'
      '<res protocolInfo="http-get:*:$contentType:*">$escapedUrl</res>'
      '</item></DIDL-Lite>',
    );

    await _soap(
      device.avTransportControlUrl,
      action: 'SetAVTransportURI',
      body: '<InstanceID>0</InstanceID>'
          '<CurrentURI>$escapedUrl</CurrentURI>'
          '<CurrentURIMetaData>$didl</CurrentURIMetaData>',
    );
    await play(device);
    if (startAt != null && startAt > const Duration(seconds: 2)) {
      // Some renderers reject Seek before transitioning to PLAYING.
      await Future<void>.delayed(const Duration(milliseconds: 600));
      try {
        await seek(device, startAt);
      } catch (_) {}
    }
  }

  Future<void> play(DlnaDevice device) => _soap(
        device.avTransportControlUrl,
        action: 'Play',
        body: '<InstanceID>0</InstanceID><Speed>1</Speed>',
      );

  Future<void> pause(DlnaDevice device) => _soap(
        device.avTransportControlUrl,
        action: 'Pause',
        body: '<InstanceID>0</InstanceID>',
      );

  Future<void> stop(DlnaDevice device) => _soap(
        device.avTransportControlUrl,
        action: 'Stop',
        body: '<InstanceID>0</InstanceID>',
      );

  Future<void> seek(DlnaDevice device, Duration position) => _soap(
        device.avTransportControlUrl,
        action: 'Seek',
        body: '<InstanceID>0</InstanceID>'
            '<Unit>REL_TIME</Unit>'
            '<Target>${formatHms(position)}</Target>',
      );

  Future<({Duration position, Duration duration})?> getPositionInfo(
    DlnaDevice device,
  ) async {
    try {
      final xml = await _soap(
        device.avTransportControlUrl,
        action: 'GetPositionInfo',
        body: '<InstanceID>0</InstanceID>',
      );
      final rel = _tagValue(xml, 'RelTime');
      final dur = _tagValue(xml, 'TrackDuration');
      return (
        position: parseHms(rel),
        duration: parseHms(dur),
      );
    } catch (_) {
      return null;
    }
  }

  Future<String> _soap(
    String controlUrl, {
    required String action,
    required String body,
  }) async {
    final envelope = '<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
        's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
        '<s:Body>'
        '<u:$action xmlns:u="$_avTransportUrn">$body</u:$action>'
        '</s:Body></s:Envelope>';
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
    try {
      final req = await client.postUrl(Uri.parse(controlUrl));
      req.headers.set('Content-Type', 'text/xml; charset="utf-8"');
      req.headers.set('SOAPAction', '"$_avTransportUrn#$action"');
      req.write(envelope);
      final res = await req.close();
      final bytes = await res.fold<List<int>>([], (a, b) => a..addAll(b));
      final text = utf8.decode(bytes, allowMalformed: true);
      if (res.statusCode >= 400) {
        throw HttpException('DLNA $action failed (${res.statusCode})');
      }
      return text;
    } finally {
      client.close(force: true);
    }
  }

  static String? parseSsdpLocation(String response) {
    for (final line in const LineSplitter().convert(response)) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      if (line.substring(0, idx).trim().toLowerCase() == 'location') {
        return line.substring(idx + 1).trim();
      }
    }
    return null;
  }

  static DlnaDevice? parseDeviceDescriptionXml(
    String xml, {
    required String location,
  }) {
    final controlPath = _extractAvTransportControlUrl(xml);
    if (controlPath == null || controlPath.isEmpty) return null;
    final resolvedControl = Uri.parse(location).resolve(controlPath).toString();
    final name = _tagValue(xml, 'friendlyName') ?? 'Smart TV';
    final udn = _tagValue(xml, 'UDN') ?? location;
    final manufacturer = _tagValue(xml, 'manufacturer') ?? '';
    return DlnaDevice(
      id: 'dlna:$udn',
      name: name,
      location: location,
      avTransportControlUrl: resolvedControl,
      manufacturer: manufacturer,
    );
  }

  static String? _extractAvTransportControlUrl(String xml) {
    final serviceBlocks = RegExp(
      r'<service\b[^>]*>([\s\S]*?)</service>',
      caseSensitive: false,
    ).allMatches(xml);
    for (final m in serviceBlocks) {
      final block = m.group(1) ?? '';
      if (block.contains('AVTransport')) {
        final ctrl = _tagValue(block, 'controlURL');
        if (ctrl != null && ctrl.isNotEmpty) return ctrl;
      }
    }
    return null;
  }

  static String? _tagValue(String xml, String tag) {
    final m = RegExp(
      '<$tag\\b[^>]*>([\\s\\S]*?)</$tag>',
      caseSensitive: false,
    ).firstMatch(xml);
    return m?.group(1)?.trim();
  }

  static String formatHms(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    return '${h.toString().padLeft(2, '0')}:'
        '${m.toString().padLeft(2, '0')}:'
        '${s.toString().padLeft(2, '0')}';
  }

  static Duration parseHms(String? text) {
    if (text == null || text.isEmpty) return Duration.zero;
    final clean = text.split('.').first;
    final parts = clean.split(':');
    if (parts.length != 3) return Duration.zero;
    final h = int.tryParse(parts[0]) ?? 0;
    final m = int.tryParse(parts[1]) ?? 0;
    final s = int.tryParse(parts[2]) ?? 0;
    return Duration(hours: h, minutes: m, seconds: s);
  }

  static String _xmlEscape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}
