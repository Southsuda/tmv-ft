import 'dart:io';

/// Reads HDR transfer metadata from a local container *before* mpv opens it,
/// so the decode path can be chosen up front:
///
/// - HDR (`pq` / `hlg`) → hardware copy-back + tone mapping.
/// - SDR → software decode (copy-back costs ~9 fps on HEVC with no benefit).
/// - `null` (unknown/probe failure) → keep the user's configured mode.
///
/// MP4: walks boxes to `colr` (`nclc`/`nclx`: transfer 16 = PQ, 18 = HLG).
/// MKV: walks EBML Segment → Tracks → video TrackEntry → Video → Colour →
/// TransferCharacteristics (16 = PQ, 18 = HLG). Only headers are read; media
/// payload (`mdat`, BlockGroups) is always skipped by size.
///
/// Reads go through [_Buf] (a 256 KB window): issuing one syscall per field
/// over FUSE measured 4 s on a 4 GB MKV and blocked the first frame of a
/// resume.
class HdrProbe {
  HdrProbe._();

  /// Results by path. A downloaded file never changes, and the answer is read
  /// twice per play (`_chooseLocalEngine`, then again in `PlayerSurface.open`);
  /// the second walk of a 4 GB MKV was measured blocking the resume open.
  static final Map<String, String?> _cache = {};

  /// 'pq' | 'hlg' | 'sdr' | null (unknown).
  static Future<String?> probeTransfer(String path) async {
    if (_cache.containsKey(path)) return _cache[path];
    final result = await _probe(path);
    _cache[path] = result;
    return result;
  }

  static Future<String?> _probe(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      final len = await file.length();
      final buf = _Buf(raf);
      // Decide the container from its magic. Walking an MKV as MP4 boxes is
      // what made this take >4 s: EBML bytes read as a box size land inside
      // the file, so the walker chewed through garbage boxes until its guard.
      final magic = await buf.at(0, 16);
      final isEbml = magic.length >= 4 &&
          magic[0] == 0x1A &&
          magic[1] == 0x45 &&
          magic[2] == 0xDF &&
          magic[3] == 0xA3;
      if (isEbml) return await _mkvTransfer(buf, len);
      return await _mp4Transfer(buf, len);
    } catch (_) {
      return null;
    } finally {
      await raf?.close();
    }
  }

  // ── MP4 ────────────────────────────────────────────────────────────────

  static const _containers = {
    'moov',
    'trak',
    'mdia',
    'minf',
    'stbl',
    'udta',
    'meta',
  };

  static Future<String?> _mp4Transfer(_Buf buf, int len) async {
    var foundBox = false;
    Future<String?> walk(int start, int end, int depth) async {
      if (depth > 12) return null;
      var off = start;
      var guard = 0;
      while (off + 8 <= end && guard++ < 100000) {
        final hdr = await buf.at(off, 8);
        if (hdr.length < 8) return null;
        var size = _u32(hdr, 0);
        final type = String.fromCharCodes(hdr.sublist(4, 8));
        var headerLen = 8;
        if (size == 1) {
          final ext = await buf.at(off + 8, 8);
          if (ext.length < 8) return null;
          size = _u64(ext, 0);
          headerLen = 16;
        } else if (size == 0) {
          size = end - off;
        }
        if (size < headerLen || off + size > end + 1) {
          // Corrupt size or box of pure padding: stop this level.
          if (size < headerLen) return null;
          size = end - off;
        }
        foundBox = true;
        if (type == 'stsd') {
          final r = await _scanSampleEntries(
            buf,
            off + headerLen + 8,
            off + size,
          );
          if (r != null) return r;
        } else if (_containers.contains(type)) {
          final r = await walk(off + headerLen, off + size, depth + 1);
          if (r != null) return r;
        }
        if (size <= 0) break;
        off += size;
      }
      return null;
    }

    return walk(0, len, 0).then((r) => foundBox ? r : null);
  }

  /// Sample entries live directly under `stsd` (after version/flags + count).
  /// `colr` is scanned only inside entry bounds, never in `mdat`.
  static Future<String?> _scanSampleEntries(
    _Buf buf,
    int start,
    int end,
  ) async {
    var off = start;
    var guard = 0;
    while (off + 8 <= end && guard++ < 1024) {
      final hdr = await buf.at(off, 8);
      if (hdr.length < 8) return null;
      var size = _u32(hdr, 0);
      if (size == 1) {
        final ext = await buf.at(off + 8, 8);
        if (ext.length < 8) return null;
        size = _u64(ext, 0);
      } else if (size == 0) {
        size = end - off;
      }
      if (size < 8 || off + size > end) return null;
      final r = await _scanRegionForColr(buf, off + 8, off + size);
      if (r != null) return r;
      off += size;
    }
    return null;
  }

  static Future<String?> _scanRegionForColr(
    _Buf buf,
    int start,
    int end,
  ) async {
    final bytes = await buf.at(start, end - start);
    for (var i = 0; i + 12 <= bytes.length; i++) {
      if (bytes[i + 4] != 0x63 || // 'c'
          bytes[i + 5] != 0x6F || // 'o'
          bytes[i + 6] != 0x6C || // 'l'
          bytes[i + 7] != 0x72) {
        // 'r'
        continue;
      }
      final boxSize = _u32(bytes, i);
      if (boxSize < 12 || boxSize > 64 || i + boxSize > bytes.length) continue;
      final kind = String.fromCharCodes(bytes.sublist(i + 8, i + 12));
      if (kind != 'nclc' && kind != 'nclx') continue;
      final transfer = (bytes[i + 14] << 8) | bytes[i + 15];
      return _mp4TransferOf(transfer);
    }
    return null;
  }

  static String _mp4TransferOf(int v) {
    if (v == 16) return 'pq';
    if (v == 18) return 'hlg';
    return 'sdr';
  }

  static int _u32(List<int> b, int o) =>
      (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

  static int _u64(List<int> b, int o) {
    var v = 0;
    for (var i = 0; i < 8; i++) {
      v = (v << 8) | b[o + i];
    }
    return v;
  }

  // ── MKV (EBML) ─────────────────────────────────────────────────────────

  static const int _seg = 0x18538067;
  static const int _tracks = 0x1654AE6B;
  static const int _cluster = 0x1F43B675;
  static const int _trackEntry = 0xAE;
  static const int _trackType = 0x83;
  static const int _video = 0xE0;
  static const int _colour = 0x55B0;
  static const int _transfer = 0x55BA;

  static Future<String?> _mkvTransfer(_Buf buf, int len) async {
    // Skip the EBML header element, then expect a Segment.
    var off = 0;
    final head = await _element(buf, 0, len);
    if (head == null || head.id != 0x1A45DFA3) return null;
    off = head.dEnd;
    var guard = 0;
    while (off < len && off < (8 << 20) && guard++ < 2000) {
      final el = await _element(buf, off, len);
      if (el == null) return null;
      if (el.id == _seg) return _segmentTransfer(buf, el.dOff, el.dEnd);
      if (el.unknown) return null;
      off = el.dEnd;
    }
    return null;
  }

  static Future<String?> _segmentTransfer(
    _Buf buf,
    int start,
    int end,
  ) async {
    var off = start;
    var guard = 0;
    // `Tracks` sits in the first kilobytes of the Segment in every real MKV,
    // and muxers write it before the first Cluster — reaching one means the
    // metadata is not here, so stop instead of walking media data. Giving up
    // returns null = "unknown", which keeps the user's decode mode and lets
    // the frame-level gamma check upgrade HDR once frames flow.
    while (off < end && guard++ < 5000) {
      final el = await _element(buf, off, end);
      if (el == null) return null;
      if (el.id == _cluster) return null;
      if (el.id == _tracks) {
        final r = await _tracksTransfer(buf, el.dOff, el.dEnd);
        if (r != null) return r;
      }
      if (el.unknown) return null;
      off = el.unknown ? end : el.dEnd;
    }
    return null;
  }

  static Future<String?> _tracksTransfer(
    _Buf buf,
    int start,
    int end,
  ) async {
    var off = start;
    var guard = 0;
    while (off < end && guard++ < 10000) {
      final el = await _element(buf, off, end);
      if (el == null) return null;
      if (el.id == _trackEntry) {
        final r = await _entryTransfer(buf, el.dOff, el.dEnd);
        if (r != null) return r;
      }
      if (el.unknown) return null;
      off = el.unknown ? end : el.dEnd;
    }
    return null;
  }

  static Future<String?> _entryTransfer(
    _Buf buf,
    int start,
    int end,
  ) async {
    // Two passes: TrackType may come before or after the Video element.
    var isVideo = false;
    var videoOff = -1;
    var videoEnd = -1;
    var off = start;
    var guard = 0;
    while (off < end && guard++ < 1000) {
      final el = await _element(buf, off, end);
      if (el == null) return null;
      if (el.id == _trackType) {
        final v = await _uint(buf, el.dOff, el.dEnd);
        if (v == 1) isVideo = true;
      } else if (el.id == _video) {
        videoOff = el.dOff;
        videoEnd = el.dEnd;
      }
      if (el.unknown) return null;
      off = el.unknown ? end : el.dEnd;
    }
    if (!isVideo || videoOff < 0) return null;
    return _videoTransfer(buf, videoOff, videoEnd);
  }

  static Future<String?> _videoTransfer(
    _Buf buf,
    int start,
    int end,
  ) async {
    var off = start;
    var guard = 0;
    while (off < end && guard++ < 1000) {
      final el = await _element(buf, off, end);
      if (el == null) return null;
      if (el.id == _colour) {
        return _colourTransfer(buf, el.dOff, el.dEnd);
      }
      if (el.unknown) return null;
      off = el.unknown ? end : el.dEnd;
    }
    return null;
  }

  static Future<String?> _colourTransfer(
    _Buf buf,
    int start,
    int end,
  ) async {
    var off = start;
    var guard = 0;
    while (off < end && guard++ < 100) {
      final el = await _element(buf, off, end);
      if (el == null) return null;
      if (el.id == _transfer) {
        final v = await _uint(buf, el.dOff, el.dEnd);
        if (v == null) return null;
        if (v == 16) return 'pq';
        if (v == 18) return 'hlg';
        return 'sdr';
      }
      if (el.unknown) return null;
      off = el.unknown ? end : el.dEnd;
    }
    return null;
  }

  static Future<int?> _uint(
    _Buf buf,
    int start,
    int end,
  ) async {
    final n = end - start;
    if (n < 1 || n > 8) return null;
    final b = await buf.at(start, n);
    if (b.length != n) return null;
    var v = 0;
    for (final byte in b) {
      v = (v << 8) | byte;
    }
    return v;
  }

  static Future<_El?> _element(
    _Buf buf,
    int off,
    int parentEnd,
  ) async {
    final first = await buf.at(off, 1);
    if (first.isEmpty) return null;
    final b0 = first[0];
    int len;
    if (b0 & 0x80 != 0) {
      len = 1;
    } else if (b0 & 0x40 != 0) {
      len = 2;
    } else if (b0 & 0x20 != 0) {
      len = 3;
    } else if (b0 & 0x10 != 0) {
      len = 4;
    } else {
      return null;
    }
    final idBytes = await buf.at(off, len);
    if (idBytes.length != len) return null;
    var id = 0;
    for (final b in idBytes) {
      id = (id << 8) | b;
    }
    final sizeByte = await buf.at(off + len, 1);
    if (sizeByte.isEmpty) return null;
    final s0 = sizeByte[0];
    int sLen;
    if (s0 & 0x80 != 0) {
      sLen = 1;
    } else if (s0 & 0x40 != 0) {
      sLen = 2;
    } else if (s0 & 0x20 != 0) {
      sLen = 3;
    } else if (s0 & 0x10 != 0) {
      sLen = 4;
    } else if (s0 & 0x08 != 0) {
      sLen = 5;
    } else if (s0 & 0x04 != 0) {
      sLen = 6;
    } else if (s0 & 0x02 != 0) {
      sLen = 7;
    } else if (s0 & 0x01 != 0) {
      sLen = 8;
    } else {
      return null;
    }
    final sBytes = await buf.at(off + len, sLen);
    if (sBytes.length != sLen) return null;
    var mark = 0;
    for (var i = 0; i < sLen; i++) {
      mark = (mark << 8) | sBytes[i];
    }
    // Strip the length-marker bit; all remaining bits set means unknown size.
    final marker = 1 << (7 * sLen);
    final data = mark & ~marker;
    final unknown = data == marker - 1;
    final headerLen = len + sLen;
    final dOff = off + headerLen;
    final dEnd = unknown ? parentEnd : dOff + data;
    if (dOff > parentEnd + 1 || (!unknown && dEnd > parentEnd + 1)) return null;
    return _El(id, dOff, dEnd, unknown);
  }
}

/// Random-access file with a 256 KB read window: the probe reads a few bytes
/// at a time, and one syscall per read over FUSE is what made it slow.
class _Buf {
  _Buf(this.raf);

  final RandomAccessFile raf;
  static const _windowSize = 256 * 1024;
  List<int> _window = const [];
  int _windowStart = 0;

  Future<List<int>> at(int pos, int len) async {
    if (len <= 0 || pos < 0) return const [];
    final covered =
        pos >= _windowStart && pos + len <= _windowStart + _window.length;
    if (!covered) {
      await raf.setPosition(pos);
      _window = await raf.read(len > _windowSize ? len : _windowSize);
      _windowStart = pos;
    }
    final s = pos - _windowStart;
    if (s < 0 || s >= _window.length) return const [];
    final e = s + len;
    if (e <= _window.length) return _window.sublist(s, e);
    return _window.sublist(s);
  }
}

class _El {
  _El(this.id, this.dOff, this.dEnd, this.unknown);
  final int id;
  final int dOff;
  final int dEnd;
  final bool unknown;
}
