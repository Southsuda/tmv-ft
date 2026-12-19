import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/screen_orientation.dart';

/// Records every platform write so the counting rules can be asserted without
/// touching `SystemChrome` (no binding, no device).
class _Recorder {
  final List<({bool fullscreen, bool tv})> calls = [];

  Future<void> apply({required bool fullscreen, required bool tv}) async {
    calls.add((fullscreen: fullscreen, tv: tv));
  }
}

void main() {
  late _Recorder rec;

  setUp(() {
    rec = _Recorder();
    ScreenOrientation.instance.debugReset(applier: rec.apply);
  });

  tearDown(() => ScreenOrientation.instance.debugReset());

  test('single player: one landscape write on open, portrait on close', () async {
    final o = ScreenOrientation.instance;

    await o.acquire(tv: false);
    expect(rec.calls, [(fullscreen: true, tv: false)]);
    expect(o.holders, 1);

    await o.release();
    expect(rec.calls, [
      (fullscreen: true, tv: false),
      (fullscreen: false, tv: false),
    ]);
    expect(o.holders, 0);
  });

  test('handoff keeps landscape: outgoing dispose does not write', () async {
    final o = ScreenOrientation.instance;

    // gate holds it; native's initState runs first...
    await o.acquire(tv: false);
    await o.acquire(tv: false);
    // ...then the outgoing gate's dispose runs second — must be a no-op.
    await o.release();
    expect(rec.calls, [(fullscreen: true, tv: false)]);
    expect(o.holders, 1);

    // Only when the last player leaves does portrait land.
    await o.release();
    expect(rec.calls.length, 2);
    expect(rec.calls.last, (fullscreen: false, tv: false));
  });

  test('three-way swap (gate → native → embed) writes landscape once', () async {
    final o = ScreenOrientation.instance;

    await o.acquire(tv: false); // gate
    await o.acquire(tv: false); // native (gate dispose pending)
    await o.release(); // gate gone
    await o.acquire(tv: false); // embed fallback
    await o.release(); // native gone
    expect(rec.calls, [(fullscreen: true, tv: false)]);

    await o.release(); // embed gone — the only portrait write
    expect(rec.calls.last, (fullscreen: false, tv: false));
    expect(rec.calls.length, 2);
  });

  test('tv restores landscape, never portrait', () async {
    final o = ScreenOrientation.instance;

    await o.acquire(tv: true);
    await o.release();
    expect(rec.calls.last, (fullscreen: false, tv: true));
  });

  test('unbalanced release never goes negative nor steals state', () async {
    final o = ScreenOrientation.instance;

    await o.release();
    expect(o.holders, 0);
    expect(rec.calls, isEmpty);

    await o.acquire(tv: false);
    await o.release();
    await o.release(); // stray dispose
    expect(o.holders, 0);
    expect(rec.calls.length, 2);
  });
}