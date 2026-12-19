import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/media/subtitle_parser.dart';
import 'package:tmovies_flutter/services/cast/cast_relay_server.dart';
import 'package:tmovies_flutter/services/cast/dlna_cast.dart';

void main() {
  group('DlnaClient parsing', () {
    test('extracts LOCATION header case-insensitively', () {
      const ssdp = 'HTTP/1.1 200 OK\r\n'
          'CACHE-CONTROL: max-age=1800\r\n'
          'location: http://192.168.1.42:1400/xml/device_description.xml\r\n'
          'ST: urn:schemas-upnp-org:service:AVTransport:1\r\n\r\n';
      expect(
        DlnaClient.parseSsdpLocation(ssdp),
        'http://192.168.1.42:1400/xml/device_description.xml',
      );
    });

    test('parses UPnP device description and resolves relative controlURL', () {
      const xml = '''
<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <device>
    <friendlyName>Living Room TV</friendlyName>
    <manufacturer>LG Electronics</manufacturer>
    <UDN>uuid:abc-123</UDN>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <controlURL>/upnp/control/AVTransport1</controlURL>
      </service>
    </serviceList>
  </device>
</root>
''';
      final dev = DlnaClient.parseDeviceDescriptionXml(
        xml,
        location: 'http://192.168.1.50:3000/desc.xml',
      );
      expect(dev, isNotNull);
      expect(dev!.id, 'dlna:uuid:abc-123');
      expect(dev.name, 'Living Room TV');
      expect(dev.manufacturer, 'LG Electronics');
      expect(
        dev.avTransportControlUrl,
        'http://192.168.1.50:3000/upnp/control/AVTransport1',
      );
    });

    test('formats and parses HH:MM:SS timestamps', () {
      const d = Duration(hours: 1, minutes: 5, seconds: 9);
      expect(DlnaClient.formatHms(d), '01:05:09');
      expect(DlnaClient.parseHms('01:05:09.500'), d);
    });
  });

  group('CastRelayServer helpers', () {
    test('rewrites HLS segment and key URIs through proxy', () {
      const m3u8 = '#EXTM3U\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
          '#EXTINF:6.0,\n'
          'seg001.ts\n'
          '#EXTINF:6.0,\n'
          '/alt/seg002.ts\n';

      final rewritten = CastRelayServer.rewriteHlsPlaylist(
        m3u8,
        baseUri: Uri.parse('https://cdn.example.com/hls/master.m3u8'),
        proxyBase: 'http://192.168.1.10:8080/proxy',
      );

      expect(
        rewritten,
        contains(
          'URI="http://192.168.1.10:8080/proxy?url=https%3A%2F%2Fcdn.example.com%2Fhls%2Fkey.bin"',
        ),
      );
      expect(
        rewritten,
        contains(
          'http://192.168.1.10:8080/proxy?url=https%3A%2F%2Fcdn.example.com%2Fhls%2Fseg001.ts',
        ),
      );
      expect(
        rewritten,
        contains(
          'http://192.168.1.10:8080/proxy?url=https%3A%2F%2Fcdn.example.com%2Falt%2Fseg002.ts',
        ),
      );
    });

    test('converts SubtitleCues to WebVTT', () {
      final vtt = CastRelayServer.cuesToWebVtt([
        const SubtitleCue(startMs: 1250, endMs: 4500, text: 'Hello world'),
      ]);
      expect(vtt, startsWith('WEBVTT\n\n'));
      expect(vtt, contains('00:00:01.250 --> 00:00:04.500\nHello world'));
    });

    test('serves local file with byte-range 206 and WebVTT subtitles', () async {
      final dir = await Directory.systemTemp.createTemp('cast_relay_test_');
      final file = File('${dir.path}${Platform.pathSeparator}sample.mp4');
      await file.writeAsBytes(List<int>.generate(100, (i) => i));

      final relay = CastRelayServer();
      try {
        final prepared = await relay.prepare(
          sourceUrl: file.path,
          localFilePath: file.path,
          subtitleCues: const [
            SubtitleCue(startMs: 0, endMs: 1000, text: 'Test sub'),
          ],
        );
        expect(prepared.contentType, 'video/mp4');
        expect(prepared.subtitleUrl, isNotNull);

        // Request bytes 10-19 from loopback using the bound port.
        final client = HttpClient();
        final req = await client.getUrl(
          Uri.parse('http://127.0.0.1:${relay.port}/media.mp4'),
        );
        req.headers.set('Range', 'bytes=10-19');
        final res = await req.close();
        expect(res.statusCode, HttpStatus.partialContent);
        expect(res.headers.value('content-range'), 'bytes 10-19/100');
        final body = await res.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(body, List<int>.generate(10, (i) => 10 + i));

        final subReq = await client.getUrl(
          Uri.parse('http://127.0.0.1:${relay.port}/subs.vtt'),
        );
        final subRes = await subReq.close();
        expect(subRes.statusCode, HttpStatus.ok);
        final subText = await subRes.fold<List<int>>([], (a, b) => a..addAll(b));
        expect(String.fromCharCodes(subText), contains('Test sub'));
        client.close(force: true);
      } finally {
        await relay.dispose();
        await dir.delete(recursive: true);
      }
    });
  });
}
