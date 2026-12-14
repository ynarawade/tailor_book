import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/models/backup_engine_types.dart';
import 'package:atelier/models/backup_manifest.dart';
import 'package:atelier/models/backup_settings.dart';
import 'package:atelier/models/backup_snapshot.dart';
import 'package:atelier/models/restore_types.dart';
import 'package:atelier/services/backup_engine.dart';
import 'package:atelier/services/backup_failures.dart';
import 'package:atelier/services/backup_settings_repository.dart';
import 'package:atelier/services/backup_snapshot_serializer.dart';
import 'package:atelier/services/backup_storage.dart';
import 'package:atelier/services/change_tracker.dart';
import 'package:atelier/services/restore_engine.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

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

class _FakeRestoreDatabase implements RestoreDatabaseAccess, BackupDatabaseAccess {
  final List<Map<String, dynamic>> customers = [];
  final List<Map<String, dynamic>> images = [];
  int transactionCount = 0;
  int _nextImageId = 1;
  Object? failOnInsertImageNumber;

  @override
  Future<bool> isDatabaseEmpty() async =>
      customers.isEmpty && images.isEmpty;

  @override
  Future<List<Map<String, dynamic>>> getAllCustomers() async =>
      List<Map<String, dynamic>>.from(customers);

  @override
  Future<List<Map<String, dynamic>>> getCustomerImages(int customerId) async =>
      images.where((row) => row['customer_id'] == customerId).toList();

  @override
  Future<T> transaction<T>(
    Future<T> Function(RestoreTransactionExecutor txn) action,
  ) async {
    transactionCount++;
    final stagedCustomers = List<Map<String, dynamic>>.from(customers);
    final stagedImages = List<Map<String, dynamic>>.from(images);
    final stagedNextImageId = _nextImageId;

    final executor = _FakeTransactionExecutor(
      customers: stagedCustomers,
      images: stagedImages,
      nextImageId: () => _nextImageId++,
      failOnInsertImageNumber: failOnInsertImageNumber,
    );

    try {
      final result = await action(executor);
      customers
        ..clear()
        ..addAll(stagedCustomers);
      images
        ..clear()
        ..addAll(stagedImages);
      return result;
    } catch (_) {
      _nextImageId = stagedNextImageId;
      rethrow;
    }
  }
}

class _FakeTransactionExecutor implements RestoreTransactionExecutor {
  final List<Map<String, dynamic>> customers;
  final List<Map<String, dynamic>> images;
  final int Function() nextImageId;
  final Object? failOnInsertImageNumber;
  int _imageInserts = 0;

  _FakeTransactionExecutor({
    required this.customers,
    required this.images,
    required this.nextImageId,
    required this.failOnInsertImageNumber,
  });

  @override
  Future<int> insertCustomer(Map<String, dynamic> row) async {
    final copy = Map<String, dynamic>.from(row);
    customers.add(copy);
    return copy['id'] as int;
  }

  @override
  Future<int> insertImage(Map<String, dynamic> row) async {
    _imageInserts++;
    if (failOnInsertImageNumber != null && _imageInserts == 2) {
      throw failOnInsertImageNumber!;
    }
    final copy = Map<String, dynamic>.from(row);
    final id = nextImageId();
    copy['id'] = id;
    images.add(copy);
    return id;
  }
}

class _FakeBackupStorage implements BackupStorage {
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final List<String> downloadedNames = <String>[];
  final List<String> uploadedNames = <String>[];

  int _activeDownloads = 0;
  int maxConcurrentDownloads = 0;
  Duration? downloadDelay;
  Object? Function(String name)? onDownloadError;

  @override
  Future<void> upload(String name, Stream<List<int>> stream, int length) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
    }
    files[name] = builder.takeBytes();
    uploadedNames.add(name);
  }

  @override
  Future<Stream<List<int>>> download(String name) async {
    downloadedNames.add(name);
    final bytes = files[name];
    if (bytes == null) {
      throw BackupFileNotFoundException(name);
    }
    if (name == BackupEngine.snapshotFileName) {
      return Stream<List<int>>.value(bytes);
    }

    _activeDownloads++;
    if (_activeDownloads > maxConcurrentDownloads) {
      maxConcurrentDownloads = _activeDownloads;
    }

    final controller = StreamController<List<int>>();
    () async {
      try {
        if (downloadDelay != null) {
          await Future<void>.delayed(downloadDelay!);
        }
        final err = onDownloadError?.call(name);
        if (err != null) {
          // Emit partial chunk before failing to verify atomic .part handling.
          controller.add(bytes.sublist(0, 1));
          controller.addError(err);
        } else {
          controller.add(bytes);
        }
      } finally {
        _activeDownloads--;
        await controller.close();
      }
    }();

    return controller.stream;
  }

  @override
  Future<List<String>> list() async => files.keys.toList();

  @override
  Future<void> delete(String name) async {
    files.remove(name);
  }

  @override
  Future<bool> exists(String name) async => files.containsKey(name);
}

void main() {
  late Directory tempDocsDir;
  late _FakeBackupStorage storage;
  late _FakeRestoreDatabase database;
  late _InMemoryChangeTracker changeTracker;
  late _InMemoryBackupSettingsRepository settingsRepo;
  late RestoreEngine restoreEngine;

  const serializer = BackupSnapshotSerializer();

  void seedRemoteBackup(BackupSnapshot snapshot, Map<String, List<int>> images) {
    final jsonBytes = serializer.toJsonBytes(snapshot);
    storage.files[BackupEngine.snapshotFileName] =
        Uint8List.fromList(gzip.encode(jsonBytes));
    for (final entry in images.entries) {
      storage.files[entry.key] = Uint8List.fromList(entry.value);
    }
  }

  setUp(() async {
    tempDocsDir = await Directory.systemTemp.createTemp('restore_engine_test_');
    storage = _FakeBackupStorage();
    database = _FakeRestoreDatabase();
    changeTracker = _InMemoryChangeTracker(initialDirty: true);
    settingsRepo = _InMemoryBackupSettingsRepository();

    restoreEngine = RestoreEngine(
      storage: storage,
      serializer: serializer,
      database: database,
      changeTracker: changeTracker,
      settingsRepository: settingsRepo,
      documentsDirectoryProvider: () async => tempDocsDir,
      logger: _FakeAppLogger(),
    );
  });

  tearDown(() async {
    await restoreEngine.dispose();
    await settingsRepo.dispose();
    if (await tempDocsDir.exists()) {
      await tempDocsDir.delete(recursive: true);
    }
  });

  group('RestoreEngine.findBackup', () {
    test('returns null when no remote backup exists', () async {
      expect(await restoreEngine.findBackup(), isNull);
    });

    test('returns metadata with date and customer/image counts', () async {
      final exportedAt = DateTime(2026, 12, 14, 15, 30);
      seedRemoteBackup(
        BackupSnapshot(
          version: 1,
          exportedAt: exportedAt,
          customers: [
            BackupCustomerRecord(
              id: 42,
              name: 'Asha',
              mobileNumber: '9999999999',
              createdAt: '2026-11-01T10:00:00.000',
              images: const [
                BackupImageRecord(
                  fileName: 'a.jpg',
                  imageType: 'front',
                  createdAt: '2026-11-01T10:05:00.000',
                ),
                BackupImageRecord(
                  fileName: 'b.jpg',
                  imageType: 'back',
                  createdAt: '2026-11-01T10:06:00.000',
                ),
              ],
            ),
            BackupCustomerRecord(
              id: 105,
              name: 'Rohan',
              mobileNumber: '8888888888',
              createdAt: '2026-11-02T11:00:00.000',
              images: const [],
            ),
          ],
        ),
        const {},
      );

      final meta = await restoreEngine.findBackup();
      expect(
        meta,
        RemoteBackupMetadata(
          version: 1,
          exportedAt: exportedAt,
          customerCount: 2,
          imageCount: 2,
        ),
      );
    });
  });

  group('RestoreEngine.restore and downloadImages', () {
    test('fresh restore preserves IDs & relative paths, bounds concurrency to 2, and rebuilds manifest', () async {
      final exportedAt = DateTime(2026, 12, 14, 16, 0);
      final snapshot = BackupSnapshot(
        version: 1,
        exportedAt: exportedAt,
        customers: [
          BackupCustomerRecord(
            id: 42,
            name: 'Asha',
            mobileNumber: '9999999999',
            createdAt: '2026-11-01T10:00:00.000',
            images: const [
              BackupImageRecord(
                fileName: 'img_1.jpg',
                imageType: 'front',
                createdAt: '2026-11-01T10:01:00.000',
              ),
              BackupImageRecord(
                fileName: 'img_2.jpg',
                imageType: 'back',
                createdAt: '2026-11-01T10:02:00.000',
              ),
            ],
          ),
          BackupCustomerRecord(
            id: 105,
            name: 'Rohan',
            mobileNumber: '8888888888',
            createdAt: '2026-11-02T11:00:00.000',
            images: const [
              BackupImageRecord(
                fileName: 'img_3.jpg',
                imageType: 'general',
                createdAt: '2026-11-02T11:01:00.000',
              ),
              BackupImageRecord(
                fileName: 'img_4.jpg',
                imageType: 'general',
                createdAt: '2026-11-02T11:02:00.000',
              ),
            ],
          ),
        ],
      );

      final remoteImages = {
        'customer_images/customer_42/img_1.jpg': [1, 2, 3],
        'customer_images/customer_42/img_2.jpg': [4, 5, 6, 7],
        'customer_images/customer_105/img_3.jpg': [8, 9],
        'customer_images/customer_105/img_4.jpg': [10, 11, 12, 13, 14],
      };
      seedRemoteBackup(snapshot, remoteImages);
      storage.downloadDelay = const Duration(milliseconds: 25);

      final dbResult = await restoreEngine.restore();
      expect(
        dbResult,
        RestoreDbResult(
          customerCount: 2,
          imageCount: 4,
          exportedAt: exportedAt,
        ),
      );
      expect(database.transactionCount, 1);

      // Original customer IDs preserved
      expect(database.customers.map((c) => c['id']), [42, 105]);
      // Relative paths preserved
      expect(
        database.images.map((i) => i['image_path']),
        remoteImages.keys.toList(),
      );
      expect(await changeTracker.isDirty, isFalse);
      expect((await settingsRepo.load()).lastBackupAt, exportedAt);

      // Step 2: download images with concurrency capped at 2
      final downloadResult = await restoreEngine.downloadImages();
      expect(
        downloadResult,
        const ImageDownloadResult(downloadedCount: 4, skippedCount: 0),
      );
      expect(storage.maxConcurrentDownloads, 2);

      // Verify files written on disk
      for (final entry in remoteImages.entries) {
        final file = File(path.join(tempDocsDir.path, entry.key));
        expect(await file.exists(), isTrue);
        expect(await file.readAsBytes(), entry.value);
      }

      // Verify local manifest rebuilt accurately
      final manifestFile = File(
        path.join(tempDocsDir.path, BackupEngine.localManifestFileName),
      );
      expect(await manifestFile.exists(), isTrue);
      final manifest = BackupManifest.fromJsonString(
        await manifestFile.readAsString(),
      );
      expect(manifest.images, {
        'customer_images/customer_42/img_1.jpg': 3,
        'customer_images/customer_42/img_2.jpg': 4,
        'customer_images/customer_105/img_3.jpg': 2,
        'customer_images/customer_105/img_4.jpg': 5,
      });

      // Verify next BackupEngine run is incremental (0 restored images re-uploaded)
      final backupEngine = BackupEngine(
        storage: storage,
        serializer: serializer,
        database: database,
        changeTracker: changeTracker,
        settingsRepository: settingsRepo,
        documentsDirectoryProvider: () async => tempDocsDir,
        logger: _FakeAppLogger(),
      );
      addTearDown(backupEngine.dispose);

      final nextOutcome = await backupEngine.run(force: true);
      expect(
        nextOutcome,
        isA<BackupSuccess>().having(
          (o) => o.uploadedImageCount,
          'uploadedImageCount',
          0,
        ),
      );
      expect(
        storage.uploadedNames,
        [BackupEngine.snapshotFileName, BackupEngine.manifestFileName],
      );
    });

    test('interrupted image download leaves no corrupt partial files and resumes by skipping completed images', () async {
      final snapshot = BackupSnapshot(
        version: 1,
        exportedAt: DateTime(2026, 12, 14, 16, 0),
        customers: [
          BackupCustomerRecord(
            id: 7,
            name: 'Meera',
            mobileNumber: '9876543210',
            createdAt: '2026-11-01T10:00:00.000',
            images: const [
              BackupImageRecord(
                fileName: 'one.jpg',
                imageType: 'general',
                createdAt: '2026-11-01T10:01:00.000',
              ),
              BackupImageRecord(
                fileName: 'two.jpg',
                imageType: 'general',
                createdAt: '2026-11-01T10:02:00.000',
              ),
              BackupImageRecord(
                fileName: 'three.jpg',
                imageType: 'general',
                createdAt: '2026-11-01T10:03:00.000',
              ),
            ],
          ),
        ],
      );

      final path1 = 'customer_images/customer_7/one.jpg';
      final path2 = 'customer_images/customer_7/two.jpg';
      final path3 = 'customer_images/customer_7/three.jpg';
      seedRemoteBackup(snapshot, {
        path1: [1, 2, 3],
        path2: [4, 5, 6],
        path3: [7, 8, 9],
      });

      await restoreEngine.restore();

      // Fail deterministically on two.jpg; use concurrency=1 to make order deterministic
      storage.onDownloadError = (name) {
        if (name == path2) {
          return const NetworkFailure('Dropped mid-download');
        }
        return null;
      };

      await expectLater(
        restoreEngine.downloadImages(maxConcurrency: 1),
        throwsA(isA<NetworkFailure>()),
      );

      // one.jpg succeeded; two.jpg was NOT left behind as a partial file
      expect(
        await File(path.join(tempDocsDir.path, path1)).exists(),
        isTrue,
      );
      expect(
        await File(path.join(tempDocsDir.path, path2)).exists(),
        isFalse,
      );
      expect(
        await File(path.join(tempDocsDir.path, '$path2.part')).exists(),
        isFalse,
      );

      // Clear error & resume
      storage.onDownloadError = null;
      storage.downloadedNames.clear();

      final resumed = await restoreEngine.downloadImages(maxConcurrency: 1);
      expect(
        resumed,
        const ImageDownloadResult(downloadedCount: 2, skippedCount: 1),
      );
      // one.jpg was NOT re-downloaded
      expect(storage.downloadedNames, [path2, path3]);
      expect(
        await File(path.join(tempDocsDir.path, path2)).readAsBytes(),
        [4, 5, 6],
      );
      expect(
        await File(path.join(tempDocsDir.path, path3)).readAsBytes(),
        [7, 8, 9],
      );
    });

    test('refuses restore when local database is not empty', () async {
      database.customers.add({
        'id': 1,
        'name': 'Existing',
        'mobile_number': '9999999999',
        'created_at': '2026-12-01T10:00:00.000',
      });
      seedRemoteBackup(
        BackupSnapshot(
          version: 1,
          exportedAt: DateTime(2026, 12, 14),
          customers: const [],
        ),
        const {},
      );

      await expectLater(
        restoreEngine.restore(),
        throwsA(isA<NonEmptyDatabaseException>()),
      );
      expect(database.transactionCount, 0);
      expect(storage.downloadedNames, isEmpty);
    });

    test('rolls back transaction if inserting an image fails', () async {
      seedRemoteBackup(
        BackupSnapshot(
          version: 1,
          exportedAt: DateTime(2026, 12, 14),
          customers: [
            BackupCustomerRecord(
              id: 1,
              name: 'Asha',
              mobileNumber: '9999999999',
              createdAt: '2026-12-01T10:00:00.000',
              images: const [
                BackupImageRecord(
                  fileName: 'a.jpg',
                  imageType: 'general',
                  createdAt: '2026-12-01T10:01:00.000',
                ),
                BackupImageRecord(
                  fileName: 'b.jpg',
                  imageType: 'general',
                  createdAt: '2026-12-01T10:02:00.000',
                ),
              ],
            ),
          ],
        ),
        const {},
      );
      database.failOnInsertImageNumber = StateError('Constraint error');

      await expectLater(restoreEngine.restore(), throwsStateError);
      expect(database.customers, isEmpty);
      expect(database.images, isEmpty);
    });
  });
}
