import 'dart:async';

import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/models/backup_settings.dart';
import 'package:atelier/services/backup_service.dart';
import 'package:atelier/services/backup_settings_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAppLogger implements AppLogger {
  final List<String> messages = [];

  @override
  void debug(String message) => messages.add(message);

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {
    messages.add(message);
  }
}

class _InMemoryBackupSettingsRepository implements BackupSettingsRepository {
  BackupSettings _settings;
  final StreamController<BackupSettings> _controller =
      StreamController<BackupSettings>.broadcast();

  _InMemoryBackupSettingsRepository([
    this._settings = const BackupSettings(),
  ]);

  @override
  Future<BackupSettings> load() async => _settings;

  @override
  Future<void> save(BackupSettings settings) async {
    _settings = settings;
    _controller.add(settings);
  }

  @override
  Stream<BackupSettings> watch() async* {
    yield _settings;
    yield* _controller.stream;
  }

  Future<void> dispose() => _controller.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SharedPreferencesBackupSettingsRepository', () {
    late _FakeAppLogger logger;
    late SharedPreferencesBackupSettingsRepository repository;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      logger = _FakeAppLogger();
      repository = SharedPreferencesBackupSettingsRepository(logger: logger);
    });

    tearDown(() async {
      await repository.dispose();
    });

    test('load returns default settings when preferences are empty', () async {
      final settings = await repository.load();

      expect(settings, const BackupSettings());
      expect(settings.frequency, BackupFrequency.daily);
      expect(settings.wifiOnly, isTrue);
    });

    test('save persists settings and load restores them', () async {
      final timestamp = DateTime(2026, 12, 14, 14, 45);
      final expected = BackupSettings(
        frequency: BackupFrequency.weekly,
        wifiOnly: false,
        lastBackupAt: timestamp,
        lastError: 'Upload failed',
        googleAccountEmail: 'atelier@example.com',
        googleAccountPhotoUrl: 'https://example.com/photo.jpg',
      );

      await repository.save(expected);

      final reloadedRepo = SharedPreferencesBackupSettingsRepository(
        logger: logger,
      );
      addTearDown(reloadedRepo.dispose);

      final loaded = await reloadedRepo.load();
      expect(loaded, expected);
    });

    test('save clears nullable fields when set to null', () async {
      await repository.save(
        BackupSettings(
          frequency: BackupFrequency.daily,
          lastBackupAt: DateTime(2026, 12, 14),
          lastError: 'Old error',
          googleAccountEmail: 'user@example.com',
          googleAccountPhotoUrl: 'https://example.com/photo.jpg',
        ),
      );

      await repository.save(
        const BackupSettings(
          frequency: BackupFrequency.daily,
          lastBackupAt: null,
          lastError: null,
          googleAccountEmail: null,
          googleAccountPhotoUrl: null,
        ),
      );

      final loaded = await repository.load();
      expect(loaded.lastBackupAt, isNull);
      expect(loaded.lastError, isNull);
      expect(loaded.googleAccountEmail, isNull);
      expect(loaded.googleAccountPhotoUrl, isNull);
    });

    test('load falls back to daily when stored frequency is invalid', () async {
      SharedPreferences.setMockInitialValues({
        SharedPreferencesBackupSettingsRepository.frequencyKey: 'hourly',
      });

      final loaded = await repository.load();
      expect(loaded.frequency, BackupFrequency.daily);
      expect(logger.messages, isNotEmpty);
    });

    test('migrates legacy last_backup_date key on load', () async {
      final legacyDate = DateTime(2026, 7, 1, 9, 15);
      SharedPreferences.setMockInitialValues({
        SharedPreferencesBackupSettingsRepository.legacyLastBackupDateKey:
            legacyDate.toIso8601String(),
      });

      final loaded = await repository.load();
      expect(loaded.lastBackupAt, legacyDate);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(
          SharedPreferencesBackupSettingsRepository.lastBackupAtKey,
        ),
        legacyDate.toIso8601String(),
      );
      expect(
        prefs.containsKey(
          SharedPreferencesBackupSettingsRepository.legacyLastBackupDateKey,
        ),
        isFalse,
      );
    });

    test('removes invalid legacy last_backup_date without throwing', () async {
      SharedPreferences.setMockInitialValues({
        SharedPreferencesBackupSettingsRepository.legacyLastBackupDateKey:
            'corrupted-date',
      });

      final loaded = await repository.load();
      expect(loaded.lastBackupAt, isNull);
      expect(logger.messages, isNotEmpty);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.containsKey(
          SharedPreferencesBackupSettingsRepository.legacyLastBackupDateKey,
        ),
        isFalse,
      );
    });

    test('save with null lastBackupAt removes legacy key too', () async {
      SharedPreferences.setMockInitialValues({
        SharedPreferencesBackupSettingsRepository.legacyLastBackupDateKey:
            DateTime(2026, 7, 1).toIso8601String(),
      });

      await repository.save(const BackupSettings(lastBackupAt: null));

      final loaded = await repository.load();
      expect(loaded.lastBackupAt, isNull);
    });

    test('watch emits current settings then subsequent saves', () async {
      final initial = const BackupSettings(frequency: BackupFrequency.daily);
      await repository.save(initial);

      final updated = initial.copyWith(
        wifiOnly: false,
        googleAccountEmail: 'shop@example.com',
      );
      final cleared = updated.copyWith(lastError: 'Timed out');

      final emitted = <BackupSettings>[];
      final sub = repository.watch().listen(emitted.add);

      await Future<void>.delayed(Duration.zero);
      await repository.save(updated);
      await repository.save(cleared);
      await Future<void>.delayed(Duration.zero);

      expect(emitted, [initial, updated, cleared]);
      await sub.cancel();
    });

    test('watch emits initial then immediate save in order', () async {
      final updated = const BackupSettings(
        frequency: BackupFrequency.weekly,
        wifiOnly: false,
      );

      final emitted = <BackupSettings>[];
      final sub = repository.watch().listen(emitted.add);
      await repository.save(updated);
      await Future<void>.delayed(Duration.zero);

      expect(emitted, [const BackupSettings(), updated]);
      await sub.cancel();
    });
  });

  group('BackupService lastBackupAt migration', () {
    test('reads lastBackupAt from injected BackupSettingsRepository', () async {
      final expected = DateTime(2026, 12, 10, 18, 0);
      final fakeRepo = _InMemoryBackupSettingsRepository(
        BackupSettings(lastBackupAt: expected),
      );
      addTearDown(fakeRepo.dispose);

      final service = BackupService(settingsRepository: fakeRepo);
      expect(await service.getLastBackupDate(), expected);
    });

    test('preserves legacy last_backup_date via default repository', () async {
      final legacyDate = DateTime(2026, 6, 15, 12, 30);
      SharedPreferences.setMockInitialValues({
        'last_backup_date': legacyDate.toIso8601String(),
      });

      final service = BackupService();
      expect(await service.getLastBackupDate(), legacyDate);
    });
  });
}
