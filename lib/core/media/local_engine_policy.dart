/// Which engine a downloaded file has to play on, decided from its HDR
/// transfer function.
///
/// Media3 is only the right answer for HDR: a real `SurfaceView` keeps the
/// PQ/BT.2020 buffers intact, at the price of the native chrome. Everything
/// else — SDR, and anything the probes could not read — belongs on libmpv,
/// whose software HEVC decode holds 23.976 fps where Media3's copy-back
/// crawls at ~9 fps, and which keeps the Flutter OSD.
///
/// `null` (unknown) must resolve to libmpv: choosing Media3 for an HDR file
/// whose metadata went unread is exactly the bug this rule exists to prevent
/// (the picture is sampled as sRGB), and SDR-on-libmpv is merely the stated
/// trade-off.
enum LocalEngine { media3Hdr, libmpv }

LocalEngine localEngineForTransfer(String? transfer) =>
    (transfer == 'pq' || transfer == 'hlg')
    ? LocalEngine.media3Hdr
    : LocalEngine.libmpv;
