import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_sign.dart';

/// Both vectors were captured from RBTV+ 3.0.323's own stream cache on the
/// phone (`/data/data/com.rblive.app/cache/streamCache/*.0`), so they pin the
/// real thing rather than a reimplementation's idea of it.
const String capturedSession =
    '93ad4dae-b8a3-482b-b4bd-4c964f983e35-103.3.220.90-1792896941asid139994';
const String capturedToken =
    'LEUqz7TAeKOGv215wPY6kWnRlMDW133jaHajwKUYGTjxs7ObHUFaCZQvshdKXFIRR2PdxT1im%2FZ3dZVOBQEQ6MtmRUO%2BMQ%3D%3Da';

void main() {
  test('encodeStreamTokenA reproduces the app token byte for byte', () {
    expect(encodeStreamTokenA(capturedSession), capturedToken);
  });

  test('decodeStreamToken recovers the session the app signed', () {
    expect(decodeStreamToken(capturedToken), capturedSession);
  });

  test('the session carries uuid, client ip, epoch and account id', () {
    expect(
      RegExp(r'^[0-9a-f-]{36}-\d+\.\d+\.\d+\.\d+-\d{10}asid\d+$')
          .hasMatch(capturedSession),
      isTrue,
    );
  });

  test('signPlayUrl inserts the token and upgrades http to https', () {
    final signed = signPlayUrl('http://ts77.3xstm2.one/super/3x_894354.m3u8',
        'abc-session');
    expect(signed, startsWith('https://ts77.3xstm2.one/token-'));
    expect(signed, endsWith('/super/3x_894354.m3u8'));
    expect(signed, contains('/super/3x_894354.m3u8'));
  });

  test('signPlayUrl keeps the query string after the signed path', () {
    final signed =
        signPlayUrl('https://h.example/super/x.m3u8?_ver=1&_s1=ab', 'abc');
    expect(signed, endsWith('/super/x.m3u8?_ver=1&_s1=ab'));
  });

  test('signPlayUrl is a no-op without a session or a host', () {
    expect(signPlayUrl('http://h/super/x.m3u8', ''), 'http://h/super/x.m3u8');
    expect(signPlayUrl('/relative/x.m3u8', 'sess'), '/relative/x.m3u8');
  });
}
