import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/core/settings_service.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('navigation haptics default to on', () async {
    final s = await SettingsService.create();
    expect(s.playback.navHaptics, isTrue);
  });

  test('turning it off is persisted under nav_haptics and survives a reload',
      () async {
    final s = await SettingsService.create();
    await s.setNavHaptics(false);
    expect(s.playback.navHaptics, isFalse);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('nav_haptics'), isFalse);

    // A fresh service (next app run) reads it back.
    final again = SettingsService(prefs);
    expect(again.playback.navHaptics, isFalse);

    await again.setNavHaptics(true);
    expect(again.playback.navHaptics, isTrue);
  });

  test('an unreadable value falls back to on rather than throwing', () async {
    SharedPreferences.setMockInitialValues({'nav_haptics': 'nonsense'});
    final s = await SettingsService.create();
    expect(s.playback.navHaptics, isTrue);
  });

  test('copyWith carries the haptics flag', () async {
    final s = await SettingsService.create();
    final off = s.playback.copyWith(navHaptics: false);
    expect(off.navHaptics, isFalse);
    expect(off.autoplay, s.playback.autoplay);
    expect(off.copyWith(autoplay: false).navHaptics, isFalse);
  });
}
