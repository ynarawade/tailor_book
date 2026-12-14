import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/models/backup_engine_types.dart';
import 'package:atelier/models/backup_manifest.dart';
import 'package:atelier/models/backup_settings.dart';
import 'package:atelier/services/backup_engine.dart';
import 'package:atelier/services/backup_failures.dart';
import 'package:atelier/services/backup_settings_repository.dart';
import 'package:atelier/services/backup_snapshot_serializer.dart';
import 'package:atelier/services/backup_storage.dart';
import 'package:atelier/services/change_tracker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

class _FakeAppLogger implements AppLogger {
  @override
  void debug(String message) {}

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {}
}

class _FakeBackupDatabaseAccess implements BackupDatabaseAccess {
  final List<Map<String, dynamic>> customers = [];
  final Map<int, List<Map<String, dynamic>>> imagesByCustomer = {};

  @override
  Future<List<Map<String, dynamic>>> getAllCustomers() async =>
      List<Map<String, dynamic>>.from(customers);

  @override
  Future<List<Map<String, dynamic>>> getCustomerImages(int customerId) async =>
      List<Map<String, dynamic>>.from(
        imagesByCustomer[customerId] ?? const [],
      );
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

class _FakeBackupStorage implements BackupStorage {
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final List<String> uploadedNames = <String>[];
  final List<String> deletedNames = <String>[];

  int _activeOperations = 0;
  int maxConcurrentOperations = 0;
  Duration? operationDelay;
  Object? Function(String name, int uploadCallCount)? onUploadError;
  int _uploadCalls = 0;

  void _enterOp() {
    _activeOperations++;
    if (_activeOperations > maxConcurrentOperations) {
      maxConcurrentOperations = _activeOperations;
    }
  }

  void _exitOp() {
    _activeOperations--;
  }

  @override
  Future<void> upload(String name, Stream<List<int>> stream, int length) async {
    _enterOp();
    try {
      _uploadCalls++;
      if (operationDelay != null) {
        await Future<void>.delayed(operationDelay!);
      }
      final err = onUploadError?.call(name, _uploadCalls);
      if (err != null) {
        throw err;
      }

      final builder = BytesBuilder(copy: false);
      await for (final chunk in stream) {
        builder.add(chunk);
      }
      final bytes = builder.takeBytes();
      expect(bytes.length, length);
      files[name] = bytes;
      uploadedNames.add(name);
    } finally {
      _exitOp();
    }
  }

  @override
  Future<Stream<List<int>>> download(String name) async {
    _enterOp();
    try {
      final bytes = files[name];
      if (bytes == null) {
        throw BackupFileNotFoundException(name);
      }
      return Stream<List<int>>.value(bytes);
    } finally {
      _exitOp();
    }
  }

  @override
  Future<List<String>> list() async {
    _enterOp();
    try {
      return files.keys.toList();
    } finally {
      _exitOp();
    }
  }

  @override
  Future<void> delete(String name) async {
    _enterOp();
    try {
      files.remove(name);
      deletedNames.add(name);
    } finally {
      _exitOp();
    }
  }

  @override
  Future<bool> exists(String name) async {
    _enterOp();
    try {
      return files.containsKey(name);
    } finally {
      _exitOp();
    }
  }
}

void main() {
  late Directory tempDocsDir;
  late _FakeBackupStorage storage;
  late _FakeBackupDatabaseAccess database;
  late _InMemoryChangeTracker changeTracker;
  late _InMemoryBackupSettingsRepository settingsRepo;
  late DateTime currentNow;
  late BackupEngine engine;

  Future<String> writeLocalImage({
    required int customerId,
    required String fileName,
    required List<int> bytes,
  }) async {
    final relativePath = path.join(
      'customer_images',
      'customer_$customerId',
      fileName,
    );
    final file = File(path.join(tempDocsDir.path, relativePath));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    return relativePath;
  }

  setUp(() async {
    tempDocsDir = await Directory.systemTemp.createTemp('backup_engine_test_');
    storage = _FakeBackupStorage();
    database = _FakeBackupDatabaseAccess();
    changeTracker = _InMemoryChangeTracker(initialDirty: true);
    settingsRepo = _InMemoryBackupSettingsRepository();
    currentNow = DateTime(2026, 12, 14, 18, 0, 0);

    engine = BackupEngine(
      storage: storage,
      serializer: const BackupSnapshotSerializer(),
      database: database,
      changeTracker: changeTracker,
      settingsRepository: settingsRepo,
      documentsDirectoryProvider: () async => tempDocsDir,
      logger: _FakeAppLogger(),
      clock: () => currentNow,
    );
  });

  tearDown(() async {
    await engine.dispose();
    await settingsRepo.dispose();
    if (await tempDocsDir.exists()) {
      await tempDocsDir.delete(recursive: true);
    }
  });

  group('BackupEngine.run', () {
    test('returns BackupNoChanges when not dirty and not forced', () async {
      await changeTracker.clearDirty();

      final outcome = await engine.run();

      expect(outcome, const BackupNoChanges());
      expect(storage.uploadedNames, isEmpty);
      expect(await changeTracker.isDirty, isFalse);
    });

    test('first run uploads all images, gzipped snapshot, manifest, and clears dirty', () async {
      final img1 = await writeLocalImage(
        customerId: 1,
        fileName: 'front.jpg',
        bytes: [1, 2, 3, 4],
      );
      final img2 = await writeLocalImage(
        customerId: 1,
        fileName: 'back.jpg',
        bytes: [5, 6, 7, 8, 9],
      );
      database.customers.add({
        'id': 1,
        'name': 'Asha',
        'mobile_number': '9999999999',
        'created_at': '2026-12-01T10:00:00.000',
      });
      database.imagesByCustomer[1] = [
        {
          'id': 10,
          'customer_id': 1,
          'image_path': img1,
          'image_type': 'front',
          'created_at': '2026-12-01T10:05:00.000',
        },
        {
          'id': 11,
          'customer_id': 1,
          'image_path': img2,
          'image_type': 'back',
          'created_at': '2026-12-01T10:06:00.000',
        },
      ];

      final progressEvents = <BackupProgress>[];
      final sub = engine.progress.listen(progressEvents.add);

      final outcome = await engine.run();
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();

      expect(
        outcome,
        BackupSuccess(
          uploadedImageCount: 2,
          deletedOrphanCount: 0,
          completedAt: currentNow,
        ),
      );
      expect(
        storage.uploadedNames,
        [
          img1,
          img2,
          BackupEngine.snapshotFileName,
          BackupEngine.manifestFileName,
        ],
      );

      // Verify gzipped snapshot decodes cleanly
      final snapshotBytes = gzip.decode(
        storage.files[BackupEngine.snapshotFileName]!,
      );
      final decodedSnapshot = const BackupSnapshotSerializer()
          .fromJsonBytes(Uint8List.fromList(snapshotBytes));
      expect(decodedSnapshot.customers.single.name, 'Asha');
      expect(decodedSnapshot.customers.single.images, hasLength(2));

      // Verify remote & local manifests match
      final remoteManifest = BackupManifest.fromJsonBytes(
        storage.files[BackupEngine.manifestFileName]!,
      );
      expect(remoteManifest.images, {img1: 4, img2: 5});

      final localManifestFile = File(
        path.join(tempDocsDir.path, BackupEngine.localManifestFileName),
      );
      expect(await localManifestFile.exists(), isTrue);
      expect(
        BackupManifest.fromJsonString(await localManifestFile.readAsString()),
        remoteManifest,
      );

      // Dirty cleared & settings updated
      expect(await changeTracker.isDirty, isFalse);
      final savedSettings = await settingsRepo.load();
      expect(savedSettings.lastBackupAt, currentNow);
      expect(savedSettings.lastError, isNull);

      // Progress events emitted in stage order
      expect(progressEvents.first.stage, BackupStage.checkingChanges);
      expect(progressEvents.last.stage, BackupStage.completed);
      expect(
        progressEvents.any((e) => e.stage == BackupStage.uploadingImages),
        isTrue,
      );
      expect(
        progressEvents.any((e) => e.stage == BackupStage.uploadingSnapshot),
        isTrue,
      );
    });

    test('incremental run uploads only new images missing from manifest', () async {
      final img1 = await writeLocalImage(
        customerId: 1,
        fileName: 'c1.jpg',
        bytes: [1, 2, 3],
      );
      database.customers.add({
        'id': 1,
        'name': 'Asha',
        'mobile_number': '9999999999',
        'created_at': '2026-12-01T10:00:00.000',
      });
      database.imagesByCustomer[1] = [
        {
          'image_path': img1,
          'image_type': 'general',
          'created_at': '2026-12-01T10:05:00.000',
        },
      ];

      await engine.run();
      storage.uploadedNames.clear();

      // Add a second customer with a new image
      final img2 = await writeLocalImage(
        customerId: 2,
        fileName: 'c2.jpg',
        bytes: [10, 20, 30, 40],
      );
      database.customers.add({
        'id': 2,
        'name': 'Rohan',
        'mobile_number': '8888888888',
        'created_at': '2026-12-02T10:00:00.000',
      });
      database.imagesByCustomer[2] = [
        {
          'image_path': img2,
          'image_type': 'general',
          'created_at': '2026-12-02T10:05:00.000',
        },
      ];
      await changeTracker.markDirty();
      currentNow = currentNow.add(const Duration(hours: 2));

      final secondOutcome = await engine.run();

      expect(
        secondOutcome,
        BackupSuccess(
          uploadedImageCount: 1,
          deletedOrphanCount: 0,
          completedAt: currentNow,
        ),
      );
      expect(
        storage.uploadedNames,
        [
          img2,
          BackupEngine.snapshotFileName,
          BackupEngine.manifestFileName,
        ],
      );
      expect(storage.uploadedNames, isNot(contains(img1)));
    });

    test('deleted customer removes orphan images from remote storage and manifest', () async {
      final img1 = await writeLocalImage(
        customerId: 1,
        fileName: 'keep.jpg',
        bytes: [1, 2, 3],
      );
      final img2 = await writeLocalImage(
        customerId: 2,
        fileName: 'delete_me.jpg',
        bytes: [4, 5, 6, 7],
      );
      database.customers.addAll([
        {
          'id': 1,
          'name': 'Asha',
          'mobile_number': '9999999999',
          'created_at': '2026-12-01T10:00:00.000',
        },
        {
          'id': 2,
          'name': 'Old Client',
          'mobile_number': '7777777777',
          'created_at': '2026-12-01T11:00:00.000',
        },
      ]);
      database.imagesByCustomer[1] = [
        {
          'image_path': img1,
          'image_type': 'general',
          'created_at': '2026-12-01T10:05:00.000',
        },
      ];
      database.imagesByCustomer[2] = [
        {
          'image_path': img2,
          'image_type': 'general',
          'created_at': '2026-12-01T11:05:00.000',
        },
      ];

      await engine.run();
      storage.uploadedNames.clear();

      // Delete customer 2
      database.customers.removeWhere((c) => c['id'] == 2);
      database.imagesByCustomer.remove(2);
      await changeTracker.markDirty();

      final outcome = await engine.run();

      expect(
        outcome,
        BackupSuccess(
          uploadedImageCount: 0,
          deletedOrphanCount: 1,
          completedAt: currentNow,
        ),
      );
      expect(storage.deletedNames, [img2]);
      expect(storage.files.containsKey(img2), isFalse);
      expect(storage.files.containsKey(img1), isTrue);

      final updatedManifest = BackupManifest.fromJsonBytes(
        storage.files[BackupEngine.manifestFileName]!,
      );
      expect(updatedManifest.images, {img1: 3});
    });

    test('mid-run failure leaves dirty set, preserves lastBackupAt, and records error', () async {
      final previousBackup = DateTime(2026, 12, 1, 9, 0);
      await settingsRepo.save(BackupSettings(lastBackupAt: previousBackup));

      final img1 = await writeLocalImage(
        customerId: 1,
        fileName: 'one.jpg',
        bytes: [1, 2],
      );
      final img2 = await writeLocalImage(
        customerId: 1,
        fileName: 'two.jpg',
        bytes: [3, 4],
      );
      database.customers.add({
        'id': 1,
        'name': 'Asha',
        'mobile_number': '9999999999',
        'created_at': '2026-12-01T10:00:00.000',
      });
      database.imagesByCustomer[1] = [
        {
          'image_path': img1,
          'image_type': 'general',
          'created_at': '2026-12-01T10:05:00.000',
        },
        {
          'image_path': img2,
          'image_type': 'general',
          'created_at': '2026-12-01T10:06:00.000',
        },
      ];

      storage.onUploadError = (name, callCount) {
        if (name == img2) {
          return const NetworkFailure('Connection dropped');
        }
        return null;
      };

      final outcome = await engine.run();

      expect(outcome, isA<BackupFailed>());
      final failed = outcome as BackupFailed;
      expect(failed.message, 'Connection dropped');
      expect(failed.isStorageFull, isFalse);

      // Dirty remains true, lastBackupAt unchanged, lastError stored
      expect(await changeTracker.isDirty, isTrue);
      final settings = await settingsRepo.load();
      expect(settings.lastBackupAt, previousBackup);
      expect(settings.lastError, 'Connection dropped');

      // Snapshot and manifest were NOT uploaded on partial failure
      expect(storage.files.containsKey(BackupEngine.snapshotFileName), isFalse);
      expect(storage.files.containsKey(BackupEngine.manifestFileName), isFalse);

      // Subsequent retry completes cleanly and clears lastError + dirty
      storage.onUploadError = null;
      final retryOutcome = await engine.run();
      expect(retryOutcome, isA<BackupSuccess>());
      expect(await changeTracker.isDirty, isFalse);
      final recoveredSettings = await settingsRepo.load();
      expect(recoveredSettings.lastBackupAt, currentNow);
      expect(recoveredSettings.lastError, isNull);
    });

    test('maps AuthRequired and StorageFull to corresponding BackupOutcome', () async {
      final img1 = await writeLocalImage(
        customerId: 1,
        fileName: 'one.jpg',
        bytes: [1, 2],
      );
      database.customers.add({
        'id': 1,
        'name': 'Asha',
        'mobile_number': '9999999999',
        'created_at': '2026-12-01T10:00:00.000',
      });
      database.imagesByCustomer[1] = [
        {
          'image_path': img1,
          'image_type': 'general',
          'created_at': '2026-12-01T10:05:00.000',
        },
      ];

      storage.onUploadError = (_, __) => const AuthRequired('Sign in expired');
      final authOutcome = await engine.run();
      expect(authOutcome, const BackupAuthRequired('Sign in expired'));
      expect(await changeTracker.isDirty, isTrue);

      storage.onUploadError = (_, __) => const StorageFull('Quota exceeded');
      final quotaOutcome = await engine.run();
      expect(
        quotaOutcome,
        isA<BackupFailed>()
            .having((o) => o.isStorageFull, 'isStorageFull', isTrue)
            .having((o) => o.message, 'message', 'Quota exceeded'),
      );
      expect(await changeTracker.isDirty, isTrue);
    });

    test('concurrent calls serialize via mutex and never overlap', () async {
      final img1 = await writeLocalImage(
        customerId: 1,
        fileName: 'one.jpg',
        bytes: [1, 2, 3],
      );
      database.customers.add({
        'id': 1,
        'name': 'Asha',
        'mobile_number': '9999999999',
        'created_at': '2026-12-01T10:00:00.000',
      });
      database.imagesByCustomer[1] = [
        {
          'image_path': img1,
          'image_type': 'general',
          'created_at': '2026-12-01T10:05:00.000',
        },
      ];

      storage.operationDelay = const Duration(milliseconds: 20);

      final results = await Future.wait([
        engine.run(),
        engine.run(),
      ]);

      expect(storage.maxConcurrentOperations, 1);
      expect(results[0], isA<BackupSuccess>());
      expect(results[1], const BackupNoChanges());
    });

    test('force: true runs backup even when changeTracker is clean', () async {
      await changeTracker.clearDirty();

      final outcome = await engine.run(force: true);

      expect(outcome, isA<BackupSuccess>());
      expect(
        storage.uploadedNames,
        [BackupEngine.snapshotFileName, BackupEngine.manifestFileName],
      );
    });

    test('falls back to remote manifest when local manifest is missing', () async {
      final img1 = await writeLocalImage(
        customerId: 1,
        fileName: 'c1.jpg',
        bytes: [1, 2, 3, 4],
      );
      database.customers.add({
        'id': 1,
        'name': 'Asha',
        'mobile_number': '9999999999',
        'created_at': '2026-12-01T10:00:00.000',
      });
      database.imagesByCustomer[1] = [
        {
          'image_path': img1,
          'image_type': 'general',
          'created_at': '2026-12-01T10:05:00.000',
        },
      ];

      storage.files[img1] = Uint8List.fromList([1, 2, 3, 4]);
      storage.files[BackupEngine.manifestFileName] =
          BackupManifest(images: {img1: 4}).toJsonBytes();

      final outcome = await engine.run();

      expect(
        outcome,
        BackupSuccess(
          uploadedImageCount: 0,
          deletedOrphanCount: 0,
          completedAt: currentNow,
        ),
      );
      expect(storage.uploadedNames, isNot(contains(img1)));
    });
  });
}
