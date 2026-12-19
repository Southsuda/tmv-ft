# Vendored native binaries

## `arm64-v8a/libtorrserver.so`

**Not a library.** It is the **TorrServer** engine — a Go program (anacrolix/torrent v1.59.1) —
named `libtorrserver.so` so an APK can carry it in the `jniLibs` slot and Android extracts it into
`applicationInfo.nativeLibraryDir` with the exec bit set. The app runs it as a subprocess on
loopback and talks to its HTTP API; it is never `dlopen`ed.

| | |
| --- | --- |
| Size | 64,069,528 B |
| SHA-256 | `7197030df16e88dc44b7bbbe077ea9d4dcdb7f52c2d457d52bba1a9db8cf4913` |
| ABI | arm64-v8a, ELF64, `INTERP=/system/bin/linker64` |
| Extracted from | `playtorrio.apk` → `lib/arm64-v8a/libtorrserver.so` (the 50,915,362 B APK in `Downloads`) |
| Version | printed by `GET /echo` at runtime; log line `torrent engine: TorrServer <version>` |

Re-extract with `tool/extract-torrserver.sh /path/to/playtorrio.apk`, then update the SHA-256 here.

### Requirements that are not obvious

- `android:extractNativeLibs="true"` **and** `packaging { jniLibs { useLegacyPackaging = true } }`.
  Without them AGP leaves native libs page-aligned inside the APK and there is no file to exec — the
  engine would "not exist" at runtime with no build error.
- arm64 only, matching `flutter build apk --target-platform android-arm64`. An x86_64 copy is only
  needed to run on the emulator.
- Licence: **GPL-3.0** (TorrServer by YouROK, fork `tsynik/torrent`). Running it as a separate
  process is mere aggregation; redistribution still needs the licence and a source pointer — see
  `NOTICE-torrserver.md` in this directory.
