// The About/update screens read the version from the package manager now, so
// this pins the two halves together: the channel answer becomes
// `AppUpdateService.currentVersion`, and the update prompt compares against it.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/app_update_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.tmovies.flutter/native');

  setUp(() {
    AppUpdateService.currentVersion = '1.2.0';
  });

  test('reads the installed versionName from the native channel', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'appVersion') return '1.2.0';
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    AppUpdateService.currentVersion = '0.0.0';
    await AppUpdateService.loadInstalledVersion();

    expect(AppUpdateService.currentVersion, '1.2.0');
  });

  test('a 1.2.0 install is not offered its own release', () {
    expect(AppUpdateService.isNewer('1.2.0', AppUpdateService.currentVersion), isFalse);
    expect(AppUpdateService.isNewer('1.2.1', AppUpdateService.currentVersion), isTrue);
    expect(AppUpdateService.isNewer('1.10', '1.9'), isTrue);
  });

  test('a failed channel call leaves the fallback in place', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'unavailable');
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    await AppUpdateService.loadInstalledVersion();
    expect(AppUpdateService.currentVersion, '1.2.0');
  });
}
