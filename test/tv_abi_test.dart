import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/tv_abi.dart';

/// The torrent engine is one native binary for one ABI. This rule decides
/// whether the feature is offered, explains itself, or is silently skipped — so
/// it is pinned here rather than inside a widget.
void main() {
  group('torrentEngineSupported', () {
    test('arm64 runs the engine', () {
      expect(torrentEngineSupported('arm64-v8a'), isTrue);
    });

    test('every other ABI is unsupported (the emulator included)', () {
      for (final abi in [
        'x86_64',
        'x86',
        'armeabi-v7a',
        'arm64-v8i',
        'riscv64',
        '',
        'unknown',
      ]) {
        expect(torrentEngineSupported(abi), isFalse, reason: abi);
      }
    });
  });

  group('torrentUnavailableReason', () {
    test('names the ABI so the user can tell us what they have', () {
      expect(torrentUnavailableReason('x86_64'), contains('x86_64'));
      expect(torrentUnavailableReason('x86_64'), contains('arm64'));
    });

    test('says so plainly when the ABI is unknown', () {
      expect(torrentUnavailableReason(''), contains('did not report an ABI'));
    });

    test('always points at the alternative', () {
      expect(torrentUnavailableReason('x86'), contains('still works'));
    });
  });

  test('log line distinguishes supported from unsupported', () {
    // This is the line the P0/P4 evidence runs grep for.
    expect(torrentAbiLogLine('arm64-v8a'),
        'torrent engine: supported abi arm64-v8a');
    expect(torrentAbiLogLine('x86_64'),
        'torrent engine: unsupported abi x86_64');
    expect(torrentAbiLogLine(''),
        'torrent engine: unsupported abi unknown');
  });
}
