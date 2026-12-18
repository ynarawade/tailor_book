import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:atelier/bloc/background_restore_cubit.dart';
import 'package:atelier/bloc/background_restore_state.dart';
import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/services/backup_failures.dart';
import 'package:atelier/services/backup_snapshot_serializer.dart';
import 'package:atelier/services/backup_storage.dart';
import 'package:atelier/services/onboarding_status_repository.dart';
import 'package:atelier/services/restore_engine.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAppLogger implements AppLogger {
  final List<String> errors = [];

  @override
  void debug(String message) {}

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {
    errors.add(message);
  }
}

class _InMemoryOnboardingStatus implements OnboardingStatusRepository {
  bool completed = true;
  bool pendingPhotoRestore = false;

  @override
  Future<bool> isCompleted() async => completed;

  @override
  Future<void> markCompleted() async => completed = true;

  @override
  Future<bool> hasPendingPhotoRestore() async => pendingPhotoRestore;

  @override
  Future<void> setPendingPhotoRestore(bool pending) async {
    pendingPhotoRestore = pending;
  }
}

class _FakeDatabase implements RestoreDatabaseAccess {
  final List<Map<String, dynamic>> customers = [];
  final List<Map<String, dynamic>> images = [];

  @override
  Future<bool> isDatabaseEmpty() async =>
      customers.isEmpty && images.isEmpty;

  @override
  Future<List<Map<String, dynamic>>> getAllCustomers() async => customers;

  @override
  Future<List<Map<String, dynamic>>> getCustomerImages(int customerId) async =>
      images.where((i) => i['customer_id'] == customerId).toList();

  @override
  Future<T> transaction<T>(
    Future<T> Function(RestoreTransactionExecutor txn) action,
  ) {
    throw UnimplementedError();
  }
}

class _FakeStorage implements BackupStorage {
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
  Future<void> delete(String name) async {}

  @override
  Future<bool> exists(String name) async => files.containsKey(name);
}

void main() {
  late Directory tempDir;
  late _InMemoryOnboardingStatus onboardingStatus;
  late _FakeDatabase database;
  late _FakeStorage storage;
  late _FakeAppLogger logger;
  late RestoreEngine restoreEngine;
  late BackgroundRestoreCubit cubit;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('bg_restore_test_');
    onboardingStatus = _InMemoryOnboardingStatus();
    database = _FakeDatabase();
    storage = _FakeStorage();
    logger = _FakeAppLogger();
    restoreEngine = RestoreEngine(
      storage: storage,
      serializer: const BackupSnapshotSerializer(),
      database: database,
      documentsDirectoryProvider: () async => tempDir,
      logger: logger,
    );
    cubit = BackgroundRestoreCubit(
      restoreEngine: restoreEngine,
      onboardingStatus: onboardingStatus,
      logger: logger,
    );
  });

  tearDown(() async {
    await cubit.close();
    await restoreEngine.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('resumeIfPending does nothing when no photo restore is pending', () async {
    onboardingStatus.pendingPhotoRestore = false;

    await cubit.resumeIfPending();

    expect(cubit.state, const BackgroundRestoreState());
  });

  test('resumeIfPending downloads pending photos and clears pending flag', () async {
    onboardingStatus.pendingPhotoRestore = true;
    database.customers.add({'id': 1, 'name': 'Asha'});
    database.images.add({
      'id': 10,
      'customer_id': 1,
      'image_path': 'customer_images/customer_1/photo.jpg',
    });
    storage.files['customer_images/customer_1/photo.jpg'] =
        Uint8List.fromList([1, 2, 3]);

    final emitted = <BackgroundRestoreState>[];
    final sub = cubit.stream.listen(emitted.add);
    addTearDown(sub.cancel);

    await cubit.resumeIfPending();

    expect(emitted.first.isRestoring, isTrue);
    expect(cubit.state.isRestoring, isFalse);
    expect(onboardingStatus.pendingPhotoRestore, isFalse);
    final restoredFile = File(
      '${tempDir.path}/customer_images/customer_1/photo.jpg',
    );
    expect(await restoredFile.exists(), isTrue);
  });

  test('hides banner quietly on failure and preserves pending flag for next launch', () async {
    onboardingStatus.pendingPhotoRestore = true;
    database.customers.add({'id': 1, 'name': 'Asha'});
    database.images.add({
      'id': 10,
      'customer_id': 1,
      'image_path': 'customer_images/customer_1/photo.jpg',
    });
    storage.onDownloadError = (_) => const NetworkFailure('Offline');

    await cubit.resumeIfPending();

    expect(cubit.state.isRestoring, isFalse);
    expect(onboardingStatus.pendingPhotoRestore, isTrue);
    expect(logger.errors, hasLength(2));

    // Recovers on next launch once network is back.
    storage.onDownloadError = null;
    storage.files['customer_images/customer_1/photo.jpg'] =
        Uint8List.fromList([7, 8]);

    await cubit.resumeIfPending();

    expect(onboardingStatus.pendingPhotoRestore, isFalse);
    expect(cubit.state.isRestoring, isFalse);
  });
}
