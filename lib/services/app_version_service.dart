import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../core/utils/app_logger.dart';

/// Provides the running app version string configured in `pubspec.yaml`.
abstract interface class AppVersionService {
  /// Returns the app version name (e.g. `2.5.0`), or an empty string if
  /// unavailable.
  Future<String> getVersion();
}

/// Reads the app version configured in `pubspec.yaml` via `package_info_plus`.
class PackageInfoAppVersionService implements AppVersionService {
  final Future<PackageInfo> Function() _packageInfoProvider;
  final AppLogger _logger;

  /// Creates a [PackageInfoAppVersionService].
  const PackageInfoAppVersionService({
    Future<PackageInfo> Function()? packageInfoProvider,
    AppLogger logger = const DebugAppLogger(),
  })  : _packageInfoProvider = packageInfoProvider ?? PackageInfo.fromPlatform,
        _logger = logger;

  @override
  Future<String> getVersion() async {
    try {
      final info = await _packageInfoProvider();
      return info.version.trim();
    } on MissingPluginException {
      return '';
    } on PlatformException catch (error, stackTrace) {
      _logger.error('Failed to read package info', error, stackTrace);
      return '';
    }
  }
}
