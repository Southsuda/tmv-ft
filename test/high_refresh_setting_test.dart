import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/core/settings_service.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('high refresh rate defaults to off', () async {
    final s = await SettingsService.create();
    expect(s.playback.highRefreshRate, isFalse);
  });

  test('turning it on is persisted under high_refresh_rate and survives a reload',
      () async {
    final s = await SettingsService.create();
    await s.setHighRefreshRate(true);
    expect(s.playback.highRefreshRate, isTrue);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('high_refresh_rate'), isTrue);

    // A fresh service (next app run) reads it back.
    final again = SettingsService(prefs);
    expect(again.playback.highRefreshRate, isTrue);

    await again.setHighRefreshRate(false);
    expect(again.playback.highRefreshRate, isFalse);
  });

  test('a non-bool stored value falls back to off rather than throwing',
      () async {
    SharedPreferences.setMockInitialValues({'high_refresh_rate': 'nonsense'});
    final s = await SettingsService.create();
    expect(s.playback.highRefreshRate, isFalse);
  });

  test('copyWith carries the high refresh flag', () async {
    final s = await SettingsService.create();
    final on = s.playback.copyWith(highRefreshRate: true);
    expect(on.highRefreshRate, isTrue);
    expect(on.autoplay, s.playback.autoplay);
    expect(on.copyWith(autoplay: false).highRefreshRate, isTrue);
  });
}
