import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/app_update_service.dart';

void main() {
  group('AppUpdateService.isNewer', () {
    test('detects newer minor version', () {
      expect(AppUpdateService.isNewer('1.1', '1.0'), isTrue);
      expect(AppUpdateService.isNewer('2.0', '1.0'), isTrue);
      expect(AppUpdateService.isNewer('1.0.1', '1.0'), isTrue);
    });

    test('detects same or older version', () {
      expect(AppUpdateService.isNewer('1.0', '1.0'), isFalse);
      expect(AppUpdateService.isNewer('0.9', '1.0'), isFalse);
      expect(AppUpdateService.isNewer('1.0.0', '1.0.0'), isFalse);
    });
  });

  test('checkUpdate fetches from Firebase RTDB', () async {
    final service = AppUpdateService();
    final info = await service.checkUpdate();
    print('UPDATE INFO: current=${info?.currentVersion}, remote=${info?.latestVersion}, url=${info?.downloadUrl}, hasUpdate=${info?.hasUpdate}');
    expect(info, isNotNull);
    expect(info!.latestVersion, '1.0');
    expect(info.downloadUrl, contains('dropbox.com'));
    expect(info.downloadUrl, contains('dl=1'));
    // Since current is 1.0 and remote is 1.0, hasUpdate is false
    expect(info.hasUpdate, isFalse);
  });
}
