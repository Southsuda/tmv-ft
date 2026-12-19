import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_csl.dart';

/// Captured live from a signed `/super/` playlist of match 4436698 (feed
/// 896423, "DZ JP") on 2026-10-25 — real values, not constructed ones.
const String ctuMp = 'K1MFuG3QI1p6L2MNnz9bov5woJjlZQM2o29wYau5rt%3D%3D';
const String ctuPh =
    'pKPxUNIAY2AzLJkfY3ZlZQNkY3LmLv9jBUNlpwWhoz5IEGOjHJWcJGAOLIyYEJ1kq3ObJwA1oKSHZTkMrwybGHDyZ0DyZ0Dip3IjMKVip2pgqUA2Al4mrUA0oGVho25yKmA4Kmt5AwH3AmD5YaqiMzL%2FK3Mypw0kAmxlBGRkAwLjWy9mZG0lZJIzBJExAD%3D%3D';
const String ctuTt = 'nWCwMYrLZv41';

const String entry =
    'sg-tsv7.3xstm2.one_3x_896423-1792911653885.json?_ver=1792911660'
    '&_ctump=$ctuMp&_ctuph=$ctuPh&_ctutt=$ctuTt&_s1=869780e5';

void main() {
  test('bruDecode drops 8 chars, url-decodes, rot13s, base64s', () {
    expect(bruDecode(ctuTt), '2.5');
    expect(bruDecode(ctuMp), 'WW:cf@john.cml206vooc.xyz');
    expect(bruDecode(ctuPh), startsWith('/cfall/s2001/v3b/'));
    expect(bruDecode(ctuPh), contains('/super/sg-tsv7.3xstm2.one_3x_'));
    expect(bruDecode(''), '');
    expect(bruDecode('short'), '');
  });

  test('cslTargetFrom resolves host, path and timeout', () {
    final t = cslTargetFrom(entry);
    expect(t, isNotNull);
    expect(t!.host, 'john.cml206vooc.xyz');
    expect(t.url, startsWith('https://john.cml206vooc.xyz/cfall/s2001/v3b/'));
    expect(t.url, contains('_ver=1792911660'));
    expect(t.timeoutSeconds, 2.5);
  });

  test('non-CSL entries are left alone', () {
    expect(cslTargetFrom('seg-0001.ts'), isNull);
    expect(cslTargetFrom('https://host/x.ts'), isNull);
    expect(cslTargetFrom('x.ts?_ctump=abc'), isNull);
  });
}
