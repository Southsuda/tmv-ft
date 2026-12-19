import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/core/dns/dns_service.dart';
import 'package:tmovies_flutter/core/settings_service.dart';

void main() {
  group('DnsProvider', () {
    test('resolves labels and defaults unknown values to System Default', () {
      expect(DnsProvider.fromLabel('System Default'), DnsProvider.systemDefault);
      expect(DnsProvider.fromLabel('AdGuard'), DnsProvider.adGuard);
      expect(DnsProvider.fromLabel('cloudflare'), DnsProvider.cloudflare);
      expect(DnsProvider.fromLabel('Google'), DnsProvider.google);
      expect(DnsProvider.fromLabel('nonsense'), DnsProvider.systemDefault);
      expect(DnsProvider.fromLabel(null), DnsProvider.systemDefault);
    });
  });

  group('DnsPacketCodec', () {
    test('encodes RFC 1035 A and AAAA query packets', () {
      final aQuery = DnsPacketCodec.encodeQuery('api.tmdb.org', qtype: 1);
      // 12-byte header + [3,'api',4,'tmdb',3,'org',0] (14 bytes) + 4 bytes qtype/qclass
      expect(aQuery.length, 30);
      expect(aQuery[4], 0x00);
      expect(aQuery[5], 0x01); // QDCOUNT = 1
      expect(aQuery[12], 3); // 'api'
      expect(aQuery[26], 0); // QTYPE high byte
      expect(aQuery[27], 1); // QTYPE A = 1
      expect(aQuery[29], 1); // QCLASS IN = 1

      final aaaaQuery = DnsPacketCodec.encodeQuery('api.tmdb.org', qtype: 28);
      expect(aaaaQuery[27], 28);
    });

    test('decodes compressed A record response and clamps TTL', () {
      final pkt = Uint8List.fromList([
        // Header: ID=0, Flags=0x8180 (NOERROR), QD=1, AN=1, NS=0, AR=0
        0x00, 0x00, 0x81, 0x80, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
        // Question: 3 'a' . 3 'org' 0, QTYPE=1, QCLASS=1
        0x01, 0x61, 0x03, 0x6F, 0x72, 0x67, 0x00, 0x00, 0x01, 0x00, 0x01,
        // Answer: ptr 0xC00C, TYPE=1, CLASS=1, TTL=120, RDLEN=4, 104.16.132.229
        0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x78, 0x00, 0x04,
        104, 16, 132, 229,
      ]);

      final decoded = DnsPacketCodec.decodeResponse(pkt);
      expect(decoded.rcode, 0);
      expect(decoded.blocked, isFalse);
      expect(decoded.minTtlSeconds, 120);
      expect(decoded.addresses, [InternetAddress('104.16.132.229')]);
    });

    test('flags 0.0.0.0 AdGuard sinkhole and NXDOMAIN as blocked', () {
      final sinkhole = Uint8List.fromList([
        0x00, 0x00, 0x81, 0x80, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00,
        0x02, 0x61, 0x64, 0x00, 0x00, 0x01, 0x00, 0x01,
        0xC0, 0x0C, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, 0x00, 0x3C, 0x00, 0x04,
        0, 0, 0, 0,
      ]);
      final sinkDecoded = DnsPacketCodec.decodeResponse(sinkhole);
      expect(sinkDecoded.blocked, isTrue);
      expect(sinkDecoded.addresses, isEmpty);

      final nxdomain = Uint8List.fromList([
        0x00, 0x00, 0x81, 0x83, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x02, 0x61, 0x64, 0x00, 0x00, 0x01, 0x00, 0x01,
      ]);
      final nxDecoded = DnsPacketCodec.decodeResponse(nxdomain);
      expect(nxDecoded.isNxDomain, isTrue);
      expect(nxDecoded.blocked, isTrue);
    });
  });

  group('DnsService bypass & settings persistence', () {
    test('bypasses loopback, literal IPs, and .local hosts', () {
      expect(DnsService.shouldBypass(''), isTrue);
      expect(DnsService.shouldBypass('localhost'), isTrue);
      expect(DnsService.shouldBypass('127.0.0.1'), isTrue);
      expect(DnsService.shouldBypass('1.1.1.1'), isTrue);
      expect(DnsService.shouldBypass('::1'), isTrue);
      expect(DnsService.shouldBypass('tvbox.local'), isTrue);
      expect(DnsService.shouldBypass('api.themoviedb.org'), isFalse);
    });

    test('persists custom_dns_provider in SettingsService and PlaybackSettings', () async {
      SharedPreferences.setMockInitialValues({});
      final svc = await SettingsService.create();
      expect(svc.playback.customDnsProvider, 'System Default');

      await svc.setCustomDnsProvider('AdGuard');
      expect(svc.playback.customDnsProvider, 'AdGuard');

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('custom_dns_provider'), 'AdGuard');

      final reloaded = SettingsService(prefs);
      expect(reloaded.playback.customDnsProvider, 'AdGuard');
      expect(reloaded.playback.copyWith(customDnsProvider: 'Cloudflare').customDnsProvider, 'Cloudflare');
    });
  });
}
