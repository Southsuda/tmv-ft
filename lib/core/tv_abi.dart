/// Which ABIs can run the torrent engine — a pure rule, so the gate is testable
/// without a device.
///
/// The engine is TorrServer, extracted from PlayTorrio's APK and vendored at
/// `android/app/src/main/jniLibs/arm64-v8a/libtorrserver.so`. It exists for
/// **one** ABI. On anything else the feature is not "broken", it is absent, and
/// the plan's rule is that absent features explain themselves (§4 row 25):
/// never a spawn error, never a silently missing entry.
library;

/// The only ABI with a `libtorrserver.so`.
const String kTorrentEngineAbi = 'arm64-v8a';

/// True when the TorrServer binary can be executed on this device.
///
/// [abi] is `Build.SUPPORTED_ABIS.first` (the device's primary ABI), reported by
/// the `tmovies/tv` channel.
bool torrentEngineSupported(String abi) => abi == kTorrentEngineAbi;

/// What to tell the user when it cannot run. Kept here (not in a widget) so the
/// picker, the settings row and the player all say the same thing.
String torrentUnavailableReason(String abi) {
  if (abi.isEmpty) {
    return 'The torrent engine is built for arm64 devices only and this '
        'device did not report an ABI.';
  }
  return 'The torrent engine is built for arm64 devices only. This device '
      'reports "$abi", so the engine cannot start here — every other source '
      'still works.';
}

/// Short label for a log line: `torrent engine: unsupported abi x86_64`.
String torrentAbiLogLine(String abi) => torrentEngineSupported(abi)
    ? 'torrent engine: supported abi $abi'
    : 'torrent engine: unsupported abi ${abi.isEmpty ? 'unknown' : abi}';
