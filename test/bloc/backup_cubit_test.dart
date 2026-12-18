import 'dart:async';

import 'package:atelier/bloc/backup_cubit.dart';
import 'package:atelier/bloc/backup_state.dart';
import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/models/backup_engine_types.dart';
import 'package:atelier/models/backup_settings.dart';
import 'package:atelier/services/backup_engine.dart';
import 'package:atelier/services/backup_failures.dart';
import 'package:atelier/services/backup_scheduler.dart';
import 'package:atelier/services/backup_settings_repository.dart';
import 'package:atelier/services/change_tracker.dart';
import 'package:atelier/services/google_auth_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workmanager/workmanager.dart';

class _FakeAppLogger implements AppLogger {
  @override
  void debug(String message) {}

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {}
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
  Stream<BackupSettings> watch() {
    late StreamController<BackupSettings> subController;
    StreamSubscription<BackupSettings>? innerSub;

    subController = StreamController<BackupSettings>(
      onListen: () {
        var sawUpdate = false;
        innerSub = _controller.stream.listen((settings) {
          sawUpdate = true;
          if (!subController.isClosed) subController.add(settings);
        });
        scheduleMicrotask(() {
          if (!sawUpdate && !subController.isClosed) {
            subController.add(_settings);
          }
        });
      },
      onCancel: () async {
        await innerSub?.cancel();
        await subController.close();
      },
    );

    return subController.stream;
  }

  Future<void> dispose() => _controller.close();
}

class _InMemoryChangeTracker implements ChangeTracker {
  bool _dirty = false;

  @override
  Future<bool> get isDirty async => _dirty;

  @override
  Future<void> markDirty() async => _dirty = true;

  @override
  Future<void> clearDirty() async => _dirty = false;
}

class _FakeWorkmanagerClient implements WorkmanagerClient {
  final List<BackupFrequency?> appliedEvents = [];
  final List<String> oneOffTaskNames = [];

  @override
  Future<void> initialize(
    Function callbackDispatcher, {
    bool isInDebugMode = false,
  }) async {}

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
    appliedEvents.add(
      frequency == const Duration(hours: 24)
          ? BackupFrequency.daily
          : BackupFrequency.weekly,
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
    oneOffTaskNames.add(taskName);
  }

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {
    appliedEvents.add(BackupFrequency.off);
  }
}

class _FakeDriveAuthService implements DriveAuthService {
  GoogleAuthUser userToReturn = const GoogleAuthUser(
    id: 'u-1',
    email: 'atelier@example.com',
    photoUrl: 'https://example.com/avatar.png',
  );
  Object? signInError;
  int signOutCalls = 0;

  @override
  Future<GoogleAuthUser> signIn() async {
    if (signInError != null) throw signInError!;
    return userToReturn;
  }

  @override
  Future<void> signOut() async {
    signOutCalls++;
  }
}

class _FakeBackupEngine implements BackupEngine {
  final StreamController<BackupProgress> _progressController =
      StreamController<BackupProgress>.broadcast();
  Future<BackupOutcome> Function(bool force)? onRun;

  @override
  Stream<BackupProgress> get progress => _progressController.stream;

  void emitProgress(BackupProgress p) {
    _progressController.add(p);
  }

  @override
  Future<BackupOutcome> run({bool force = false}) {
    return onRun!(force);
  }

  @override
  Future<void> dispose() => _progressController.close();
}

void main() {
  late _InMemoryBackupSettingsRepository settingsRepo;
  late _InMemoryChangeTracker changeTracker;
  late _FakeWorkmanagerClient workmanager;
  late BackupScheduler scheduler;
  late _FakeDriveAuthService authService;
  late _FakeBackupEngine engine;
  late BackupCubit cubit;

  setUp(() {
    settingsRepo = _InMemoryBackupSettingsRepository();
    changeTracker = _InMemoryChangeTracker();
    workmanager = _FakeWorkmanagerClient();
    scheduler = BackupScheduler(
      workmanager: workmanager,
      settingsRepository: settingsRepo,
      changeTracker: changeTracker,
      isAndroid: true,
      logger: _FakeAppLogger(),
    );
    authService = _FakeDriveAuthService();
    engine = _FakeBackupEngine();

    cubit = BackupCubit(
      settingsRepository: settingsRepo,
      scheduler: scheduler,
      engine: engine,
      authService: authService,
      logger: _FakeAppLogger(),
    );
  });

  tearDown(() async {
    await cubit.close();
    await engine.dispose();
    await settingsRepo.dispose();
  });

  group('BackupCubit', () {
    test('initialize loads settings and reacts to repository updates', () async {
      await settingsRepo.save(
        const BackupSettings(
          frequency: BackupFrequency.daily,
          googleAccountEmail: 'tailor@example.com',
        ),
      );

      await cubit.initialize();

      expect(cubit.state.isLoading, isFalse);
      expect(cubit.state.settings.frequency, BackupFrequency.daily);
      expect(cubit.state.settings.googleAccountEmail, 'tailor@example.com');

      final updated = cubit.state.settings.copyWith(wifiOnly: false);
      final future = expectLater(
        cubit.stream.map((s) => s.settings.wifiOnly),
        emitsThrough(false),
      );
      await settingsRepo.save(updated);
      await future;

      expect(cubit.state.settings.wifiOnly, isFalse);
    });

    test('signIn saves googleAccountEmail and photoUrl and clears authRequired', () async {
      await cubit.initialize();

      await cubit.signIn();

      expect(cubit.state.settings.googleAccountEmail, 'atelier@example.com');
      expect(
        cubit.state.settings.googleAccountPhotoUrl,
        'https://example.com/avatar.png',
      );
      expect(cubit.state.authRequired, isFalse);
      expect(cubit.state.feedback?.type, BackupFeedbackType.success);
    });

    test('signIn sets authRequired on AuthRequired failure', () async {
      await cubit.initialize();
      authService.signInError = const AuthRequired('Cancelled');

      await cubit.signIn();

      expect(cubit.state.authRequired, isTrue);
      expect(cubit.state.feedback?.type, BackupFeedbackType.error);
    });

    test('signOut clears email, photoUrl, disables frequency, and cancels schedule', () async {
      await settingsRepo.save(
        const BackupSettings(
          frequency: BackupFrequency.daily,
          googleAccountEmail: 'atelier@example.com',
          googleAccountPhotoUrl: 'https://example.com/avatar.png',
        ),
      );
      await cubit.initialize();

      await cubit.signOut();

      expect(authService.signOutCalls, 1);
      expect(cubit.state.settings.googleAccountEmail, isNull);
      expect(cubit.state.settings.googleAccountPhotoUrl, isNull);
      expect(cubit.state.settings.frequency, BackupFrequency.off);
      expect(workmanager.appliedEvents, contains(BackupFrequency.off));
    });

    test('setFrequency and setWifiOnly persist settings and update scheduler', () async {
      await cubit.initialize();

      await cubit.setFrequency(BackupFrequency.weekly);
      expect(cubit.state.settings.frequency, BackupFrequency.weekly);
      expect(workmanager.appliedEvents.last, BackupFrequency.weekly);

      await cubit.setWifiOnly(false);
      expect(cubit.state.settings.wifiOnly, isFalse);
      expect(workmanager.appliedEvents.last, BackupFrequency.weekly);
    });

    test('backupNow enqueues WorkManager task on Android', () async {
      await cubit.initialize();

      await cubit.backupNow();

      expect(
        workmanager.oneOffTaskNames,
        [BackupScheduler.manualBackupTaskName],
      );
      expect(cubit.state.isBackingUp, isFalse);
      expect(cubit.state.feedback?.type, BackupFeedbackType.info);
    });

    test('backupNow streams progress and updates state on success off Android', () async {
      final nonAndroidScheduler = BackupScheduler(
        workmanager: workmanager,
        settingsRepository: settingsRepo,
        changeTracker: changeTracker,
        isAndroid: false,
        logger: _FakeAppLogger(),
      );
      final foregroundCubit = BackupCubit(
        settingsRepository: settingsRepo,
        scheduler: nonAndroidScheduler,
        engine: engine,
        authService: authService,
        logger: _FakeAppLogger(),
      );
      addTearDown(foregroundCubit.close);

      await foregroundCubit.initialize();
      final completedAt = DateTime(2026, 12, 14, 18, 15);
      final observedProgress = <BackupProgress?>[];
      final sub = foregroundCubit.stream.listen((s) => observedProgress.add(s.progress));

      engine.onRun = (force) async {
        expect(force, isTrue);
        engine.emitProgress(
          const BackupProgress(
            stage: BackupStage.uploadingImages,
            completedItems: 1,
            totalItems: 2,
          ),
        );
        await Future<void>.delayed(Duration.zero);
        final current = await settingsRepo.load();
        await settingsRepo.save(current.copyWith(lastBackupAt: completedAt));
        return BackupSuccess(
          uploadedImageCount: 2,
          deletedOrphanCount: 0,
          completedAt: completedAt,
        );
      };

      await foregroundCubit.backupNow();
      await sub.cancel();

      expect(foregroundCubit.state.isBackingUp, isFalse);
      expect(foregroundCubit.state.progress, isNull);
      expect(foregroundCubit.state.settings.lastBackupAt, completedAt);
      expect(foregroundCubit.state.feedback?.type, BackupFeedbackType.success);
      expect(
        observedProgress.any(
          (p) => p?.stage == BackupStage.uploadingImages && p?.completedItems == 1,
        ),
        isTrue,
      );
    });

    test('backupNow sets authRequired when engine returns BackupAuthRequired off Android', () async {
      final nonAndroidScheduler = BackupScheduler(
        workmanager: workmanager,
        settingsRepository: settingsRepo,
        changeTracker: changeTracker,
        isAndroid: false,
        logger: _FakeAppLogger(),
      );
      final foregroundCubit = BackupCubit(
        settingsRepository: settingsRepo,
        scheduler: nonAndroidScheduler,
        engine: engine,
        authService: authService,
        logger: _FakeAppLogger(),
      );
      addTearDown(foregroundCubit.close);

      await foregroundCubit.initialize();
      engine.onRun = (_) async => const BackupAuthRequired('Session expired');

      await foregroundCubit.backupNow();

      expect(foregroundCubit.state.isBackingUp, isFalse);
      expect(foregroundCubit.state.authRequired, isTrue);
      expect(foregroundCubit.state.feedback?.message, 'Session expired');
    });
  });
}
