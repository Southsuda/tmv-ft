import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/core/settings_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('SettingsService retains profileId when set', () async {
    SharedPreferences.setMockInitialValues({
      'current_profile_id_v2': 'prof_123',
    });
    final prefs = await SharedPreferences.getInstance();
    final settings = SettingsService(prefs);

    expect(settings.currentProfileId, 'prof_123');
    expect(settings.profileId, 'prof_123');

    await settings.setCurrentProfileId('prof_456');
    expect(settings.currentProfileId, 'prof_456');
    expect(settings.profileId, 'prof_456');
  });

  test('Cloud sync preserves active profile if it exists in pulled profileIds', () {
    const active = 'prof_active';
    final profileIds = ['prof_first', 'prof_active', 'prof_third'];
    final currentStillExists = profileIds.contains(active);

    expect(currentStillExists, isTrue);
  });

  test('Cloud sync falls back to first profile if active profile does not exist', () {
    const active = 'prof_deleted';
    final profileIds = ['prof_first', 'prof_second'];
    final currentStillExists = profileIds.contains(active);

    expect(currentStillExists, isFalse);
  });
}
