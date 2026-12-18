import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:atelier/bloc/onboarding_cubit.dart';
import 'package:atelier/bloc/onboarding_state.dart';
import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/models/backup_settings.dart';
import 'package:atelier/models/backup_snapshot.dart';
import 'package:atelier/services/backup_engine.dart';
import 'package:atelier/services/backup_failures.dart';
import 'package:atelier/services/backup_scheduler.dart';
import 'package:atelier/services/backup_settings_repository.dart';
import 'package:atelier/services/backup_snapshot_serializer.dart';
import 'package:atelier/services/backup_storage.dart';
import 'package:atelier/services/change_tracker.dart';
import 'package:atelier/services/google_auth_service.dart';
import 'package:atelier/services/onboarding_status_repository.dart';
import 'package:atelier/services/restore_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workmanager/workmanager.dart';

class _FakeAppLogger implements AppLogger {
  @override
  void debug(String message) {}

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {}
}

class _InMemoryOnboardingStatus implements OnboardingStatusRepository {
  bool completed = false;
  bool pendingPhotoRestore = false;

  @override
  Future<bool> isCompleted() async => completed;

  @override
  Future<void> markCompleted() async {
    completed = true;
  }

  @override
  Future<bool> hasPendingPhotoRestore() async => pendingPhotoRestore;

  @override
  Future<void> setPendingPhotoRestore(bool pending) async {
    pendingPhotoRestore = pending;
  }
}

class _InMemorySettingsRepo implements BackupSettingsRepository {
  BackupSettings _settings = const BackupSettings();
  final StreamController<BackupSettings> _controller =
      StreamController<BackupSettings>.broadcast();

  @override
  Future<BackupSettings> load() async => _settings;

  @override
  Future<void> save(BackupSettings settings) async {
    _settings = settings;
    if (!_controller.isClosed) _controller.add(settings);
  }

  @override
  Stream<BackupSettings> watch() => _controller.stream;

  Future<void> dispose() => _controller.close();
}

class _InMemoryChangeTracker implements ChangeTracker {
  bool dirty = false;

  @override
  Future<bool> get isDirty async => dirty;

  @override
  Future<void> markDirty() async => dirty = true;

  @override
  Future<void> clearDirty() async => dirty = false;
}

class _FakeWorkmanager implements WorkmanagerClient {
  int oneOffCalls = 0;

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
  }) async {}

  @override
  Future<void> registerOneOffTask(
    String uniqueName,
    String taskName, {
    Constraints? constraints,
    ExistingWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
  }) async {
    oneOffCalls++;
  }

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {}
}

class _FakeAuthService implements DriveAuthService {
  Object? error;
  GoogleAuthUser user = const GoogleAuthUser(
    id: '1',
    email: 'tailor@example.com',
    photoUrl: 'https://example.com/avatar.png',
  );

  @override
  Future<GoogleAuthUser> signIn() async {
    if (error != null) throw error!;
    return user;
  }

  @override
  Future<void> signOut() async {}
}

class _FakeDatabase implements RestoreDatabaseAccess {
  final List<Map<String, dynamic>> customers = [];
  final List<Map<String, dynamic>> images = [];

  @override
  Future<bool> isDatabaseEmpty() async =>
      customers.isEmpty && images.isEmpty;

  @override
  Future<List<Map<String, dynamic>>> getAllCustomers() async =>
      List<Map<String, dynamic>>.from(customers);

  @override
  Future<List<Map<String, dynamic>>> getCustomerImages(int customerId) async =>
      images.where((i) => i['customer_id'] == customerId).toList();

  @override
  Future<T> transaction<T>(
    Future<T> Function(RestoreTransactionExecutor txn) action,
  ) async {
    return action(_FakeTxn(customers, images));
  }
}

class _FakeTxn implements RestoreTransactionExecutor {
  final List<Map<String, dynamic>> customers;
  final List<Map<String, dynamic>> images;

  _FakeTxn(this.customers, this.images);

  @override
  Future<int> insertCustomer(Map<String, dynamic> row) async {
    customers.add(Map<String, dynamic>.from(row));
    return row['id'] as int;
  }

  @override
  Future<int> insertImage(Map<String, dynamic> row) async {
    images.add(Map<String, dynamic>.from(row));
    return images.length;
  }
}

class _FakeBackupStorage implements BackupStorage {
  final Map<String, Uint8List> files = {};
  Object? Function(String name)? onDownloadError;

  @override
  Future<void> upload(String name, Stream<List<int>> stream, int length) async {}

  @override
  Future<Stream<List<int>>> download(String name) async {
    final err = onDownloadError?.call(name);
    if (err != null) throw err;
    final bytes = files[name];
    if (bytes == null) throw BackupFileNotFoundException(name);
    return Stream<List<int>>.value(bytes);
  }

  @override
  Future<List<String>> list() async => files.keys.toList();

  @override
  Future<void> delete(String name) async => files.remove(name);

  @override
  Future<bool> exists(String name) async => files.containsKey(name);
}

void main() {
  late Directory tempDir;
  late _FakeDatabase database;
  late _InMemoryOnboardingStatus onboardingStatus;
  late _InMemorySettingsRepo settingsRepo;
  late _InMemoryChangeTracker changeTracker;
  late _FakeWorkmanager workmanager;
  late _FakeAuthService authService;
  late _FakeBackupStorage storage;
  late RestoreEngine restoreEngine;
  late OnboardingCubit cubit;

  const serializer = BackupSnapshotSerializer();

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('onboarding_cubit_test_');
    database = _FakeDatabase();
    onboardingStatus = _InMemoryOnboardingStatus();
    settingsRepo = _InMemorySettingsRepo();
    changeTracker = _InMemoryChangeTracker();
    workmanager = _FakeWorkmanager();
    authService = _FakeAuthService();
    storage = _FakeBackupStorage();

    restoreEngine = RestoreEngine(
      storage: storage,
      serializer: serializer,
      database: database,
      changeTracker: changeTracker,
      settingsRepository: settingsRepo,
      documentsDirectoryProvider: () async => tempDir,
      logger: _FakeAppLogger(),
    );

    cubit = OnboardingCubit(
      database: database,
      onboardingStatus: onboardingStatus,
      authService: authService,
      restoreEngine: restoreEngine,
      settingsRepository: settingsRepo,
      scheduler: BackupScheduler(
        workmanager: workmanager,
        settingsRepository: settingsRepo,
        changeTracker: changeTracker,
        isAndroid: true,
        logger: _FakeAppLogger(),
      ),
      logger: _FakeAppLogger(),
    );
  });

  tearDown(() async {
    await cubit.close();
    await restoreEngine.dispose();
    await settingsRepo.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  void seedRemoteSnapshot() {
    final snapshot = BackupSnapshot(
      version: 1,
      exportedAt: DateTime(2026, 12, 14, 15, 0),
      customers: [
        BackupCustomerRecord(
          id: 5,
          name: 'Asha',
          mobileNumber: '9999999999',
          createdAt: '2026-12-01T10:00:00.000',
          images: const [
            BackupImageRecord(
              fileName: 'photo.jpg',
              imageType: 'general',
              createdAt: '2026-12-01T10:05:00.000',
            ),
          ],
        ),
      ],
    );
    storage.files[BackupEngine.snapshotFileName] =
        Uint8List.fromList(gzip.encode(serializer.toJsonBytes(snapshot)));
    storage.files['customer_images/customer_5/photo.jpg'] =
        Uint8List.fromList([1, 2, 3, 4]);
  }

  group('OnboardingCubit', () {
    test('checkStartup prompts sign-in when DB is empty and onboarding incomplete', () async {
      await cubit.checkStartup();
      expect(cubit.state.status, OnboardingStatus.promptSignIn);
    });

    test('checkStartup goes straight to home and triggers overdue check when DB is non-empty', () async {
      database.customers.add({'id': 1, 'name': 'Existing'});
      changeTracker.dirty = true;
      await settingsRepo.save(
        BackupSettings(
          frequency: BackupFrequency.daily,
          googleAccountEmail: 'tailor@example.com',
          lastBackupAt: DateTime(2020, 1, 1),
        ),
      );

      await cubit.checkStartup();

      expect(cubit.state.status, OnboardingStatus.readyForHome);
      expect(workmanager.oneOffCalls, 1);
    });

    test('signInAndCheckBackup detects backup and restores DB records immediately', () async {
      seedRemoteSnapshot();

      await cubit.signInAndCheckBackup();
      expect(cubit.state.status, OnboardingStatus.backupFound);
      expect(cubit.state.backupMetadata?.customerCount, 1);
      final saved = await settingsRepo.load();
      expect(saved.googleAccountEmail, 'tailor@example.com');
      expect(saved.googleAccountPhotoUrl, 'https://example.com/avatar.png');

      // Even if image download would fail later, DB restore completes at once.
      storage.onDownloadError = (name) =>
          name.endsWith('photo.jpg') ? const NetworkFailure('Offline') : null;

      await cubit.restoreBackup();
      expect(cubit.state.status, OnboardingStatus.restoreCompleted);
      expect(onboardingStatus.completed, isTrue);
      expect(onboardingStatus.pendingPhotoRestore, isTrue);
      expect(database.customers.single['id'], 5);
    });

    test('signInAndCheckBackup marks completed and emits noBackupFound when Drive is empty', () async {
      await cubit.signInAndCheckBackup();

      expect(cubit.state.status, OnboardingStatus.noBackupFound);
      expect(onboardingStatus.completed, isTrue);
    });

    test('skip marks onboarding completed and clears pending photo restore', () async {
      onboardingStatus.pendingPhotoRestore = true;
      await cubit.skip();

      expect(onboardingStatus.completed, isTrue);
      expect(onboardingStatus.pendingPhotoRestore, isFalse);
      expect(cubit.state.status, OnboardingStatus.readyForHome);
    });
  });
}
