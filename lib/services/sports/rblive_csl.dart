/// RB Live "CDN smart link" (CSL) segment decoding.
///
/// A signed `/super/` playlist does not list segment URLs. Each entry is a
/// disguised name carrying three parameters:
///
/// ```
/// sg-tsv7.3xstm2.one_3x_896423-1792911653885.json
///   ?_ver=1792911660
///   &_ctump=K1MFuG3QI1p6L2MNnz9bov5woJjlZQM2o29wYau5rt%3D%3D
///   &_ctuph=pKPxUNIAY2AzLJkfY3ZlZQNkY3LmLv9j…
///   &_ctutt=nWCwMYrLZv41
///   &_s1=869780e5
/// ```
///
/// Recovered from `com.rblive.common.manager.CdnSmartLinkManager.getCslSegment`
/// + `com.rblive.common.utils.RBCrypto.bruDecode`:
///
/// ```java
/// bruDecode(s) = fromBase64(rot13(URLDecoder.decode(s.substring(8))))
/// _ctump → "WW:cf@<front host>"      the host that will serve this segment
/// _ctuph → "/cfall/s2001/v3b/…"      the path on that host
/// _ctutt → "2.5"                     per-segment timeout, seconds
/// ```
///
/// The three decode to:
///
/// ```
/// WW:cf@john.cml206vooc.xyz
/// /cfall/s2001/v3b/p8p2r2nnnUE0pQbiY3AaYKEmqwphZ3umqT0lYz9hMD==/super/
///   sg-tsv7.3xstm2.one_3x_89657749.woff?_ver=1792911660&_s1=21ef9dd5
/// 2.5
/// ```
///
/// so the playable segment is `https://<host><path>`. Host and blob rotate
/// per segment, which is why nothing derived from the playlist base works.
library;

import 'dart:convert';

/// `RBCrypto.bruDecode`: drop the first 8 chars, URL-decode, ROT13, Base64.
String bruDecode(String value) {
  if (value.length <= 8) return '';
  final cut = Uri.decodeComponent(value.substring(8));
  final rot13 = String.fromCharCodes(cut.codeUnits.map((c) {
    if (c >= 65 && c <= 90) return ((c - 65 + 13) % 26) + 65;
    if (c >= 97 && c <= 122) return ((c - 97 + 13) % 26) + 97;
    return c;
  }));
  try {
    return utf8.decode(base64.decode(base64.normalize(rot13)), allowMalformed: true);
  } catch (_) {
    return '';
  }
}

/// A resolved segment target taken from one playlist entry.
class CslSegmentTarget {
  const CslSegmentTarget({
    required this.host,
    required this.path,
    required this.timeoutSeconds,
  });

  /// Front host, e.g. `john.cml206vooc.xyz`.
  final String host;

  /// Path including query, e.g. `/cfall/s2001/v3b/…/super/…woff?_ver=…&_s1=…`.
  final String path;

  /// From `_ctutt`; the app uses it as the per-segment fetch timeout.
  final double timeoutSeconds;

  String get url => 'https://$host$path';

  @override
  String toString() => 'CslSegmentTarget($url, ${timeoutSeconds}s)';
}

/// Pull the CSL parameters out of one playlist entry.
///
/// Returns null when the entry is not a CSL one (a plain absolute URL, or a
/// missing/broken parameter set) — callers then keep the URI as-is.
CslSegmentTarget? cslTargetFrom(String playlistUri) {
  final uri = Uri.tryParse(playlistUri);
  if (uri == null) return null;
  final q = uri.queryParameters;
  final hostRaw = bruDecode(q['_ctump'] ?? '');
  final path = bruDecode(q['_ctuph'] ?? '');
  if (hostRaw.isEmpty || path.isEmpty) return null;
  // "WW:cf@john.cml206vooc.xyz" — everything after '@' is the host. The prefix
  // encodes the CDN family (`cf` = Cloudflare) and a weight, which only matters
  // to the app's own load balancer.
  final at = hostRaw.lastIndexOf('@');
  final host = at >= 0 ? hostRaw.substring(at + 1) : hostRaw;
  if (host.isEmpty || !path.startsWith('/')) return null;
  final timeout = double.tryParse(bruDecode(q['_ctutt'] ?? '')) ?? 2.5;
  return CslSegmentTarget(host: host, path: path, timeoutSeconds: timeout);
}
