import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/models/iptv/iptv_models.dart';
import 'package:tmovies_flutter/services/iptv/iptv_network.dart';

void main() {
  test('live candidates put the catalogue extension first', () {
    const portal = IptvPortal(url: 'http://panel.example:8080', username: 'user', password: 'pass');
    const s = IptvStream(streamId: '123', name: 'BBC', containerExt: 'ts', kind: 'live');
    final urls = IptvClient.liveUrlCandidates(portal, s);
    expect(urls.first, contains('/123.ts'));
    expect(urls.any((u) => u.endsWith('/123.m3u8')), isTrue);
  });

  test('an mpg catalogue entry survives into the play url', () {
    const portal = IptvPortal(url: 'http://panel.example:8080', username: 'u', password: 'p');
    const s = IptvStream(streamId: '77', name: 'Sky Sports MPG', containerExt: 'mpg', kind: 'live');
    expect(IptvClient.streamUrl(portal, s), endsWith('/77.mpg'));
    expect(IptvClient.liveUrlCandidates(portal, s).first, endsWith('/77.mpg'));
  });

  test('an m3u8 catalogue entry is not duplicated', () {
    const portal = IptvPortal(url: 'http://panel.example:8080', username: 'user', password: 'pass');
    const s = IptvStream(streamId: '9', name: 'CNN', containerExt: 'm3u8', kind: 'live');
    final urls = IptvClient.liveUrlCandidates(portal, s);
    expect(urls.first, endsWith('/9.m3u8'));
    expect(urls.where((u) => u.endsWith('.m3u8')).length, 1);
  });
}
