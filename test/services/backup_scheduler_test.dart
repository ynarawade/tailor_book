import 'dart:async';

import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/models/backup_engine_types.dart';
import 'package:atelier/models/backup_settings.dart';
import 'package:atelier/services/backup_engine.dart';
import 'package:atelier/services/backup_scheduler.dart';
import 'package:atelier/services/backup_settings_repository.dart';
import 'package:atelier/services/change_tracker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workmanager/workmanager.dart';

class _FakeAppLogger implements AppLogger {
  @override
  void debug(String message) {}

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {}
}

class _InMemoryChangeTracker implements ChangeTracker {
  bool _dirty;

  _InMemoryChangeTracker({bool initialDirty = false}) : _dirty = initialDirty;

  @override
  Future<bool> get isDirty async => _dirty;

  @override
  Future<void> markDirty() async {
    _dirty = true;
  }

  @override
  Future<void> clearDirty() async {
    _dirty = false;
  }
}

class _InMemoryBackupSettingsRepository implements BackupSettingsRepository {
  BackupSettings _settings = const BackupSettings();
  final StreamController<BackupSettings> _controller =
      StreamController<BackupSettings>.broadcast();

  @override
  Future<BackupSettings> load() async => _settings;

  @override
  Future<void> save(BackupSettings settings) async {
    _settings = settings;
    if (!_controller.isClosed) {
      _controller.add(settings);
    }
  }

  @override
  Stream<BackupSettings> watch() async* {
    yield _settings;
    yield* _controller.stream;
  }

  Future<void> dispose() => _controller.close();
}

class _RegisteredPeriodicCall {
  final String uniqueName;
  final String taskName;
  final Duration? frequency;
  final Constraints? constraints;
  final ExistingPeriodicWorkPolicy? existingWorkPolicy;
  final BackoffPolicy? backoffPolicy;
  final Duration? backoffPolicyDelay;

  const _RegisteredPeriodicCall({
    required this.uniqueName,
    required this.taskName,
    this.frequency,
    this.constraints,
    this.existingWorkPolicy,
    this.backoffPolicy,
    this.backoffPolicyDelay,
  });
}

class _RegisteredOneOffCall {
  final String uniqueName;
  final String taskName;
  final Constraints? constraints;
  final ExistingWorkPolicy? existingWorkPolicy;
  final BackoffPolicy? backoffPolicy;
  final Duration? backoffPolicyDelay;

  const _RegisteredOneOffCall({
    required this.uniqueName,
    required this.taskName,
    this.constraints,
    this.existingWorkPolicy,
    this.backoffPolicy,
    this.backoffPolicyDelay,
  });
}

class _FakeWorkmanagerClient implements WorkmanagerClient {
  final List<Function> initializedDispatchers = [];
  final List<_RegisteredPeriodicCall> periodicCalls = [];
  final List<_RegisteredOneOffCall> oneOffCalls = [];
  final List<String> cancelledUniqueNames = [];

  @override
  Future<void> initialize(
    Function callbackDispatcher, {
    bool isInDebugMode = false,
  }) async {
    initializedDispatchers.add(callbackDispatcher);
  }

  @override
  Future<void> registerPeriodicTask(
    String uniqueName,
    String taskName, {
    Duration? frequency,
    Constraints? constraints,
    ExistingPeriodicWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
  }) async {
    periodicCalls.add(
      _RegisteredPeriodicCall(
        uniqueName: uniqueName,
        taskName: taskName,
        frequency: frequency,
        constraints: constraints,
        existingWorkPolicy: existingWorkPolicy,
        backoffPolicy: backoffPolicy,
        backoffPolicyDelay: backoffPolicyDelay,
      ),
    );
  }

  @override
  Future<void> registerOneOffTask(
    String uniqueName,
    String taskName, {
    Constraints? constraints,
    ExistingWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
  }) async {
    oneOffCalls.add(
      _RegisteredOneOffCall(
        uniqueName: uniqueName,
        taskName: taskName,
        constraints: constraints,
        existingWorkPolicy: existingWorkPolicy,
        backoffPolicy: backoffPolicy,
        backoffPolicyDelay: backoffPolicyDelay,
      ),
    );
  }

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {
    cancelledUniqueNames.add(uniqueName);
  }
}

class _FakeBackupEngine implements BackupEngine {
  BackupOutcome? outcomeToReturn;
  Object? errorToThrow;
  int runCalls = 0;
  bool? lastForce;

  @override
  Future<BackupOutcome> run({bool force = false}) async {
    runCalls++;
    lastForce = force;
    if (errorToThrow != null) {
      throw errorToThrow!;
    }
    return outcomeToReturn ?? const BackupNoChanges();
  }

  @override
  Stream<BackupProgress> get progress => const Stream<BackupProgress>.empty();

  @override
  Future<void> dispose() async {}
}

void main() {
  late _FakeWorkmanagerClient workmanager;
  late _InMemoryBackupSettingsRepository settingsRepo;
  late _InMemoryChangeTracker changeTracker;
  late DateTime now;
  late BackupScheduler scheduler;

  setUp(() {
    workmanager = _FakeWorkmanagerClient();
    settingsRepo = _InMemoryBackupSettingsRepository();
    changeTracker = _InMemoryChangeTracker();
    now = DateTime(2026, 12, 14, 18, 0);
    scheduler = BackupScheduler(
      workmanager: workmanager,
      settingsRepository: settingsRepo,
      changeTracker: changeTracker,
      clock: () => now,
      isAndroid: true,
      logger: _FakeAppLogger(),
    );
  });

  tearDown(() async {
    await settingsRepo.dispose();
  });

  group('BackupScheduler.apply', () {
    test('cancels scheduled tasks when frequency is off', () async {
      await scheduler.apply(const BackupSettings(frequency: BackupFrequency.off));

      expect(workmanager.initializedDispatchers, [callbackDispatcher]);
      expect(
        workmanager.cancelledUniqueNames,
        [BackupScheduler.periodicUniqueName, BackupScheduler.overdueUniqueName],
      );
      expect(workmanager.periodicCalls, isEmpty);
    });

    test('schedules daily 24h task with unmetered network when wifiOnly is true', () async {
      await scheduler.apply(
        const BackupSettings(frequency: BackupFrequency.daily, wifiOnly: true),
      );

      final call = workmanager.periodicCalls.single;
      expect(call.uniqueName, BackupScheduler.periodicUniqueName);
      expect(call.taskName, BackupScheduler.backupTaskName);
      expect(call.frequency, const Duration(hours: 24));
      expect(call.constraints?.networkType, NetworkType.unmetered);
      expect(call.constraints?.requiresBatteryNotLow, isTrue);
      expect(call.existingWorkPolicy, ExistingPeriodicWorkPolicy.update);
      expect(call.backoffPolicy, BackoffPolicy.exponential);
      expect(call.backoffPolicyDelay, BackupScheduler.defaultBackoffDelay);
    });

    test('schedules weekly 7d task with connected network when wifiOnly is false', () async {
      await scheduler.apply(
        const BackupSettings(
          frequency: BackupFrequency.weekly,
          wifiOnly: false,
        ),
      );

      final call = workmanager.periodicCalls.single;
      expect(call.uniqueName, BackupScheduler.periodicUniqueName);
      expect(call.taskName, BackupScheduler.backupTaskName);
      expect(call.frequency, const Duration(days: 7));
      expect(call.constraints?.networkType, NetworkType.connected);
      expect(call.constraints?.requiresBatteryNotLow, isTrue);
    });

    test('no-ops on non-Android platforms', () async {
      final nonAndroidScheduler = BackupScheduler(
        workmanager: workmanager,
        settingsRepository: settingsRepo,
        changeTracker: changeTracker,
        isAndroid: false,
        logger: _FakeAppLogger(),
      );

      await nonAndroidScheduler.apply(
        const BackupSettings(frequency: BackupFrequency.daily),
      );

      expect(workmanager.initializedDispatchers, isEmpty);
      expect(workmanager.periodicCalls, isEmpty);
      expect(workmanager.cancelledUniqueNames, isEmpty);
    });
  });

  group('BackupScheduler.runIfOverdue', () {
    test('does not enqueue when frequency is off, email is null, or data is clean', () async {
      await changeTracker.markDirty();
      await settingsRepo.save(
        const BackupSettings(
          frequency: BackupFrequency.off,
          googleAccountEmail: 'tailor@example.com',
        ),
      );
      expect(await scheduler.runIfOverdue(), isFalse);

      await settingsRepo.save(
        const BackupSettings(
          frequency: BackupFrequency.daily,
          googleAccountEmail: null,
        ),
      );
      expect(await scheduler.runIfOverdue(), isFalse);

      await changeTracker.clearDirty();
      await settingsRepo.save(
        BackupSettings(
          frequency: BackupFrequency.daily,
          googleAccountEmail: 'tailor@example.com',
          lastBackupAt: now.subtract(const Duration(days: 3)),
        ),
      );
      expect(await scheduler.runIfOverdue(), isFalse);
      expect(workmanager.oneOffCalls, isEmpty);
    });

    test('does not enqueue when lastBackupAt is within interval', () async {
      await changeTracker.markDirty();
      await settingsRepo.save(
        BackupSettings(
          frequency: BackupFrequency.daily,
          googleAccountEmail: 'tailor@example.com',
          lastBackupAt: now.subtract(const Duration(hours: 23)),
        ),
      );

      expect(await scheduler.runIfOverdue(), isFalse);
      expect(workmanager.oneOffCalls, isEmpty);
    });

    test('enqueues one-off catch-up task when overdue and dirty', () async {
      await changeTracker.markDirty();
      await settingsRepo.save(
        BackupSettings(
          frequency: BackupFrequency.daily,
          wifiOnly: true,
          googleAccountEmail: 'tailor@example.com',
          lastBackupAt: now.subtract(const Duration(hours: 25)),
        ),
      );

      expect(await scheduler.runIfOverdue(), isTrue);
      final call = workmanager.oneOffCalls.single;
      expect(call.uniqueName, BackupScheduler.overdueUniqueName);
      expect(call.taskName, BackupScheduler.backupTaskName);
      expect(call.existingWorkPolicy, ExistingWorkPolicy.keep);
      expect(call.constraints?.networkType, NetworkType.unmetered);
      expect(call.constraints?.requiresBatteryNotLow, isTrue);
      expect(call.backoffPolicy, BackoffPolicy.exponential);
    });

    test('enqueues one-off task when dirty, enabled, and never backed up yet', () async {
      await changeTracker.markDirty();
      await settingsRepo.save(
        const BackupSettings(
          frequency: BackupFrequency.weekly,
          wifiOnly: false,
          googleAccountEmail: 'tailor@example.com',
          lastBackupAt: null,
        ),
      );

      expect(await scheduler.runIfOverdue(), isTrue);
      expect(workmanager.oneOffCalls.single.constraints?.networkType, NetworkType.connected);
    });
  });

  group('BackupScheduler.enqueueManualBackup', () {
    test('enqueues connected one-off task on Android', () async {
      expect(await scheduler.enqueueManualBackup(), isTrue);

      final call = workmanager.oneOffCalls.single;
      expect(call.uniqueName, BackupScheduler.manualUniqueName);
      expect(call.taskName, BackupScheduler.manualBackupTaskName);
      expect(call.existingWorkPolicy, ExistingWorkPolicy.keep);
      expect(call.constraints?.networkType, NetworkType.connected);
      expect(call.backoffPolicy, BackoffPolicy.exponential);
    });

    test('returns false off Android', () async {
      final nonAndroidScheduler = BackupScheduler(
        workmanager: workmanager,
        settingsRepository: settingsRepo,
        changeTracker: changeTracker,
        isAndroid: false,
        logger: _FakeAppLogger(),
      );

      expect(await nonAndroidScheduler.enqueueManualBackup(), isFalse);
      expect(workmanager.oneOffCalls, isEmpty);
    });
  });

  group('executeBackupBackgroundTask', () {
    late _FakeBackupEngine fakeEngine;

    setUp(() {
      fakeEngine = _FakeBackupEngine();
    });

    test('returns true for BackupSuccess and BackupNoChanges', () async {
      fakeEngine.outcomeToReturn = BackupSuccess(
        uploadedImageCount: 2,
        deletedOrphanCount: 0,
        completedAt: now,
      );
      expect(
        await executeBackupBackgroundTask(
          taskName: BackupScheduler.backupTaskName,
          engine: fakeEngine,
          settingsRepository: settingsRepo,
          logger: _FakeAppLogger(),
        ),
        isTrue,
      );
      expect(fakeEngine.lastForce, isFalse);

      expect(
        await executeBackupBackgroundTask(
          taskName: BackupScheduler.manualBackupTaskName,
          engine: fakeEngine,
          settingsRepository: settingsRepo,
          logger: _FakeAppLogger(),
        ),
        isTrue,
      );
      expect(fakeEngine.lastForce, isTrue);

      fakeEngine.outcomeToReturn = const BackupNoChanges();
      expect(
        await executeBackupBackgroundTask(
          taskName: BackupScheduler.backupTaskName,
          engine: fakeEngine,
          settingsRepository: settingsRepo,
          logger: _FakeAppLogger(),
        ),
        isTrue,
      );
      expect(fakeEngine.lastForce, isFalse);

      expect(
        await executeBackupBackgroundTask(
          taskName: BackupScheduler.manualBackupTaskName,
          engine: fakeEngine,
          settingsRepository: settingsRepo,
          logger: _FakeAppLogger(),
        ),
        isTrue,
      );
      expect(fakeEngine.lastForce, isTrue);
    });

    test('saves lastError and returns true on AuthRequired (no retry loop)', () async {
      fakeEngine.outcomeToReturn = const BackupAuthRequired('Token revoked');

      final result = await executeBackupBackgroundTask(
        taskName: BackupScheduler.backupTaskName,
        engine: fakeEngine,
        settingsRepository: settingsRepo,
        logger: _FakeAppLogger(),
      );

      expect(result, isTrue);
      expect((await settingsRepo.load()).lastError, 'Token revoked');
    });

    test('saves lastError and returns false on network failure (triggers retry)', () async {
      fakeEngine.outcomeToReturn = const BackupFailed('No internet connection');

      final result = await executeBackupBackgroundTask(
        taskName: BackupScheduler.backupTaskName,
        engine: fakeEngine,
        settingsRepository: settingsRepo,
        logger: _FakeAppLogger(),
      );

      expect(result, isFalse);
      expect((await settingsRepo.load()).lastError, 'No internet connection');
    });

    test('saves lastError and returns true on StorageFull (no retry loop)', () async {
      fakeEngine.outcomeToReturn = const BackupFailed(
        'Drive quota exceeded',
        isStorageFull: true,
      );

      final result = await executeBackupBackgroundTask(
        taskName: BackupScheduler.backupTaskName,
        engine: fakeEngine,
        settingsRepository: settingsRepo,
        logger: _FakeAppLogger(),
      );

      expect(result, isTrue);
      expect((await settingsRepo.load()).lastError, 'Drive quota exceeded');
    });

    test('ignores unknown task names without running engine', () async {
      final result = await executeBackupBackgroundTask(
        taskName: 'unrelated_task',
        engine: fakeEngine,
        settingsRepository: settingsRepo,
        logger: _FakeAppLogger(),
      );

      expect(result, isTrue);
      expect(fakeEngine.runCalls, 0);
    });
  });
}
