import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/services/app_version_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

class _FakeAppLogger implements AppLogger {
  final List<String> errors = [];

  @override
  void debug(String message) {}

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {
    errors.add(message);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('returns trimmed version from PackageInfo', () async {
    PackageInfo.setMockInitialValues(
      appName: 'Atelier',
      packageName: 'com.udyojak.atelier',
      version: ' 2.5.0 ',
      buildNumber: '2',
      buildSignature: '',
    );

    const service = PackageInfoAppVersionService();
    expect(await service.getVersion(), '2.5.0');
  });

  test('returns empty string when PackageInfo throws MissingPluginException', () async {
    final service = PackageInfoAppVersionService(
      packageInfoProvider: () => Future.error(MissingPluginException()),
    );
    expect(await service.getVersion(), isEmpty);
  });

  test('logs and returns empty string on PlatformException', () async {
    final logger = _FakeAppLogger();
    final service = PackageInfoAppVersionService(
      packageInfoProvider: () => Future.error(
        PlatformException(code: 'UNAVAILABLE', message: 'Failed'),
      ),
      logger: logger,
    );

    expect(await service.getVersion(), isEmpty);
    expect(logger.errors, hasLength(1));
  });
}
