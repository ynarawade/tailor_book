import 'dart:async';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/utils/app_logger.dart';
import '../models/backup_settings.dart';

/// Persistence contract for [BackupSettings].
abstract interface class BackupSettingsRepository {
  /// Loads the persisted [BackupSettings], returning defaults if unset.
  Future<BackupSettings> load();

  /// Persists [settings] and notifies active [watch] subscribers.
  Future<void> save(BackupSettings settings);

  /// Emits the current [BackupSettings] on subscribe and each subsequent save.
  Stream<BackupSettings> watch();
}

/// [SharedPreferences]-backed implementation of [BackupSettingsRepository].
///
/// Automatically migrates the legacy `'last_backup_date'` key to
/// [lastBackupAtKey] on first load.
class SharedPreferencesBackupSettingsRepository
    implements BackupSettingsRepository {
  /// Legacy key previously managed directly by `BackupService`.
  static const String legacyLastBackupDateKey = 'last_backup_date';

  static const String frequencyKey = 'backup_frequency';
  static const String wifiOnlyKey = 'backup_wifi_only';
  static const String lastBackupAtKey = 'backup_last_backup_at';
  static const String lastErrorKey = 'backup_last_error';
  static const String googleAccountEmailKey = 'backup_google_account_email';
  static const String googleAccountPhotoUrlKey =
      'backup_google_account_photo_url';

  final Future<SharedPreferences> Function() _prefsProvider;
  final AppLogger _logger;
  final StreamController<BackupSettings> _changesController =
      StreamController<BackupSettings>.broadcast();

  Future<void> _pendingOperation = Future<void>.value();
  int _revision = 0;

  /// Creates a [SharedPreferencesBackupSettingsRepository].
  SharedPreferencesBackupSettingsRepository({
    Future<SharedPreferences> Function()? prefsProvider,
    AppLogger logger = const DebugAppLogger(),
  })  : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance,
        _logger = logger;

  @override
  Future<BackupSettings> load() {
    return _synchronized(() async {
      final prefs = await _prefsProvider();
      await prefs.reload();
      return _readSettings(prefs);
    });
  }

  @override
  Future<void> save(BackupSettings settings) {
    return _synchronized(() async {
      final prefs = await _prefsProvider();
      await prefs.setString(frequencyKey, settings.frequency.name);
      await prefs.setBool(wifiOnlyKey, settings.wifiOnly);

      if (settings.lastBackupAt != null) {
        await prefs.setString(
          lastBackupAtKey,
          settings.lastBackupAt!.toIso8601String(),
        );
      } else {
        await prefs.remove(lastBackupAtKey);
      }

      if (prefs.containsKey(legacyLastBackupDateKey)) {
        await prefs.remove(legacyLastBackupDateKey);
      }

      await _setOrRemoveString(prefs, lastErrorKey, settings.lastError);
      await _setOrRemoveString(
        prefs,
        googleAccountEmailKey,
        settings.googleAccountEmail,
      );
      await _setOrRemoveString(
        prefs,
        googleAccountPhotoUrlKey,
        settings.googleAccountPhotoUrl,
      );

      _revision++;
      if (!_changesController.isClosed) {
        _changesController.add(settings);
      }
    });
  }

  @override
  Stream<BackupSettings> watch() {
    late StreamController<BackupSettings> controller;
    StreamSubscription<BackupSettings>? subscription;

    controller = StreamController<BackupSettings>(
      onListen: () async {
        final revisionAtListen = _revision;
        var receivedLiveUpdate = false;

        subscription = _changesController.stream.listen(
          (settings) {
            receivedLiveUpdate = true;
            if (!controller.isClosed) {
              controller.add(settings);
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!controller.isClosed) {
              controller.addError(error, stackTrace);
            }
          },
        );

        try {
          final current = await load();
          if (!controller.isClosed &&
              !receivedLiveUpdate &&
              revisionAtListen == _revision) {
            controller.add(current);
          }
        } catch (error, stackTrace) {
          if (!controller.isClosed) {
            controller.addError(error, stackTrace);
          }
        }
      },
      onCancel: () async {
        await subscription?.cancel();
        await controller.close();
      },
    );

    return controller.stream;
  }

  /// Releases the internal stream controller when the repository is no longer needed.
  Future<void> dispose() => _changesController.close();

  Future<T> _synchronized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _pendingOperation = _pendingOperation.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<BackupSettings> _readSettings(SharedPreferences prefs) async {
    final rawFrequency = prefs.getString(frequencyKey);
    var frequency = BackupFrequency.daily;
    if (rawFrequency != null) {
      final parsed = BackupFrequency.tryParse(rawFrequency);
      if (parsed != null) {
        frequency = parsed;
      } else {
        _logger.debug(
          'Unknown backup frequency "$rawFrequency"; defaulting to daily.',
        );
      }
    }

    final wifiOnly = prefs.getBool(wifiOnlyKey) ?? true;
    final lastBackupAt = await _readAndMigrateLastBackupAt(prefs);
    final lastError = prefs.getString(lastErrorKey);
    final googleAccountEmail = prefs.getString(googleAccountEmailKey);
    final googleAccountPhotoUrl = prefs.getString(googleAccountPhotoUrlKey);

    return BackupSettings(
      frequency: frequency,
      wifiOnly: wifiOnly,
      lastBackupAt: lastBackupAt,
      lastError: lastError,
      googleAccountEmail: googleAccountEmail,
      googleAccountPhotoUrl: googleAccountPhotoUrl,
    );
  }

  Future<DateTime?> _readAndMigrateLastBackupAt(
    SharedPreferences prefs,
  ) async {
    final rawNew = prefs.getString(lastBackupAtKey);
    final rawLegacy = prefs.getString(legacyLastBackupDateKey);

    if (rawNew != null) {
      if (rawLegacy != null) {
        await prefs.remove(legacyLastBackupDateKey);
      }
      final parsed = DateTime.tryParse(rawNew);
      if (parsed == null) {
        _logger.debug('Invalid $lastBackupAtKey value "$rawNew"; ignoring.');
      }
      return parsed;
    }

    if (rawLegacy != null) {
      final parsed = DateTime.tryParse(rawLegacy);
      if (parsed != null) {
        await prefs.setString(lastBackupAtKey, parsed.toIso8601String());
        await prefs.remove(legacyLastBackupDateKey);
        _logger.debug(
          'Migrated $legacyLastBackupDateKey to $lastBackupAtKey.',
        );
        return parsed;
      }
      _logger.debug(
        'Invalid legacy $legacyLastBackupDateKey value "$rawLegacy"; removing.',
      );
      await prefs.remove(legacyLastBackupDateKey);
    }

    return null;
  }

  Future<void> _setOrRemoveString(
    SharedPreferences prefs,
    String key,
    String? value,
  ) async {
    if (value != null) {
      await prefs.setString(key, value);
    } else {
      await prefs.remove(key);
    }
  }
}
