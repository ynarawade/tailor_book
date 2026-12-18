import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../core/utils/app_logger.dart';
import '../database/database_helper.dart';
import '../models/backup_manifest.dart';
import '../models/backup_snapshot.dart';
import '../models/restore_types.dart';
import 'backup_engine.dart';
import 'backup_failures.dart';
import 'backup_image_path_resolver.dart';
import 'backup_notification_service.dart';
import 'backup_settings_repository.dart';
import 'backup_snapshot_serializer.dart';
import 'backup_storage.dart';
import 'change_tracker.dart';

/// Transaction handle passed to `RestoreDatabaseAccess.transaction`.
abstract interface class RestoreTransactionExecutor {
  /// Inserts a customer row into `customers` preserving its `id`.
  Future<int> insertCustomer(Map<String, dynamic> row);

  /// Inserts an image row into `images` preserving its relative `image_path`.
  Future<int> insertImage(Map<String, dynamic> row);
}

/// Database abstraction required by [RestoreEngine].
abstract interface class RestoreDatabaseAccess {
  /// Returns `true` only when `customers` and `images` are both empty.
  Future<bool> isDatabaseEmpty();

  /// Returns all customer rows (used by `downloadImages`).
  Future<List<Map<String, dynamic>>> getAllCustomers();

  /// Returns all image rows for [customerId] (used by `downloadImages`).
  Future<List<Map<String, dynamic>>> getCustomerImages(int customerId);

  /// Runs [action] inside an atomic database transaction.
  Future<T> transaction<T>(
    Future<T> Function(RestoreTransactionExecutor txn) action,
  );
}

/// Default [RestoreDatabaseAccess] backed by [DatabaseHelper] / SQLite.
class SqfliteRestoreDatabaseAccess implements RestoreDatabaseAccess {
  final DatabaseHelper _db;

  /// Creates a [SqfliteRestoreDatabaseAccess].
  const SqfliteRestoreDatabaseAccess(this._db);

  @override
  Future<bool> isDatabaseEmpty() async {
    final db = await _db.database;
    final customerCount = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM customers'),
        ) ??
        0;
    final imageCount = Sqflite.firstIntValue(
          await db.rawQuery('SELECT COUNT(*) FROM images'),
        ) ??
        0;
    return customerCount == 0 && imageCount == 0;
  }

  @override
  Future<List<Map<String, dynamic>>> getAllCustomers() =>
      _db.getAllCustomers();

  @override
  Future<List<Map<String, dynamic>>> getCustomerImages(int customerId) =>
      _db.getCustomerImages(customerId);

  @override
  Future<T> transaction<T>(
    Future<T> Function(RestoreTransactionExecutor txn) action,
  ) async {
    final db = await _db.database;
    return db.transaction(
      (txn) => action(_SqfliteRestoreTransactionExecutor(txn)),
    );
  }
}

class _SqfliteRestoreTransactionExecutor implements RestoreTransactionExecutor {
  final Transaction _txn;

  const _SqfliteRestoreTransactionExecutor(this._txn);

  @override
  Future<int> insertCustomer(Map<String, dynamic> row) =>
      _txn.insert('customers', row);

  @override
  Future<int> insertImage(Map<String, dynamic> row) =>
      _txn.insert('images', row);
}

/// Restores customer records and image attachments from Google Drive `appDataFolder`.
class RestoreEngine {
  /// Maximum number of concurrent image downloads during [downloadImages].
  static const int defaultDownloadConcurrency = 2;

  final BackupStorage _storage;
  final BackupSnapshotSerializer _serializer;
  final RestoreDatabaseAccess _database;
  final ChangeTracker? _changeTracker;
  final BackupSettingsRepository? _settingsRepository;
  final Future<Directory> Function() _documentsDirectoryProvider;
  final BackupImagePathResolver _pathResolver;
  final BackupNotificationService? _notificationService;
  final AppLogger _logger;

  final StreamController<RestoreImageProgress> _imageProgressController =
      StreamController<RestoreImageProgress>.broadcast();

  /// Creates a [RestoreEngine].
  RestoreEngine({
    required BackupStorage storage,
    required BackupSnapshotSerializer serializer,
    required RestoreDatabaseAccess database,
    ChangeTracker? changeTracker,
    BackupSettingsRepository? settingsRepository,
    Future<Directory> Function()? documentsDirectoryProvider,
    BackupImagePathResolver pathResolver = const BackupImagePathResolver(),
    BackupNotificationService? notificationService,
    AppLogger logger = const DebugAppLogger(),
  })  : _storage = storage,
        _serializer = serializer,
        _database = database,
        _changeTracker = changeTracker,
        _settingsRepository = settingsRepository,
        _documentsDirectoryProvider =
            documentsDirectoryProvider ?? getApplicationDocumentsDirectory,
        _pathResolver = pathResolver,
        _notificationService = notificationService,
        _logger = logger;

  /// Broadcast stream of progress updates emitted by [downloadImages].
  Stream<RestoreImageProgress> get imageProgress =>
      _imageProgressController.stream;

  /// Checks remote storage for a backup snapshot and returns its metadata,
  /// or `null` if no backup exists.
  Future<RemoteBackupMetadata?> findBackup() async {
    final snapshot = await _downloadSnapshotIfPresent();
    if (snapshot == null) {
      return null;
    }
    var imageCount = 0;
    for (final customer in snapshot.customers) {
      imageCount += customer.images.length;
    }
    return RemoteBackupMetadata(
      version: snapshot.version,
      exportedAt: snapshot.exportedAt,
      customerCount: snapshot.customers.length,
      imageCount: imageCount,
    );
  }

  /// Restores customers and image rows into an empty local database inside a
  /// single transaction, preserving original customer IDs and relative paths.
  ///
  /// Throws [NonEmptyDatabaseException] if the local database already has data.
  Future<RestoreDbResult> restore() async {
    if (!await _database.isDatabaseEmpty()) {
      throw const NonEmptyDatabaseException();
    }

    await _notificationService?.showRestoreProgress(
      completed: 0,
      total: 0,
      subtitle: 'Restoring client records…',
    );

    try {
      final snapshot = await _downloadSnapshotIfPresent();
      if (snapshot == null) {
        throw const BackupFileNotFoundException(BackupEngine.snapshotFileName);
      }

      if (snapshot.version > BackupSnapshotSerializer.currentVersion) {
        throw FormatException(
          'Unsupported backup schema version: ${snapshot.version}',
        );
      }

      var insertedImages = 0;
      await _database.transaction((txn) async {
        for (final customer in snapshot.customers) {
          await txn.insertCustomer(<String, dynamic>{
            'id': customer.id,
            'name': customer.name,
            'mobile_number': customer.mobileNumber,
            'created_at': customer.createdAt,
          });

          for (final image in customer.images) {
            final relativePath = _pathResolver.relativeImagePath(
              customerId: customer.id,
              fileName: image.fileName,
            );
            await txn.insertImage(
              _serializer.toImageRow(
                image,
                customerId: customer.id,
                relativeImagePath: relativePath,
              ),
            );
            insertedImages++;
          }
        }
      });

      if (insertedImages == 0) {
        final documentsDir = await _documentsDirectoryProvider();
        await _writeLocalManifest(
          documentsDir,
          const BackupManifest.empty(),
        );
      }

      if (_changeTracker != null) {
        await _changeTracker.clearDirty();
      }
      if (_settingsRepository != null) {
        final current = await _settingsRepository.load();
        await _settingsRepository.save(
          current.copyWith(
            lastBackupAt: snapshot.exportedAt,
            lastError: null,
          ),
        );
      }

      if (insertedImages == 0) {
        await _notificationService?.showRestoreComplete(
          message: 'Restored ${snapshot.customers.length} client(s)',
        );
      }

      return RestoreDbResult(
        customerCount: snapshot.customers.length,
        imageCount: insertedImages,
        exportedAt: snapshot.exportedAt,
      );
    } catch (error) {
      await _notificationService?.showRestoreFailed(
        message: 'Could not restore backup',
      );
      rethrow;
    }
  }

  /// Downloads any missing image files referenced in the local database with
  /// bounded concurrency (default `2`), skipping files that already exist.
  ///
  /// Rebuilds the local `backup_manifest.json` upon completion so the next
  /// backup run remains incremental.
  Future<ImageDownloadResult> downloadImages({
    int maxConcurrency = defaultDownloadConcurrency,
  }) async {
    if (maxConcurrency < 1) {
      throw ArgumentError.value(
        maxConcurrency,
        'maxConcurrency',
        'Must be at least 1.',
      );
    }

    final documentsDir = await _documentsDirectoryProvider();
    final customerRows = await _database.getAllCustomers();

    final allImages = <_RestoreImageTarget>[];
    final missingImages = <_RestoreImageTarget>[];
    var skippedCount = 0;

    for (final customerRow in customerRows) {
      final customerId = customerRow['id'] as int;
      final imageRows = await _database.getCustomerImages(customerId);

      for (final imageRow in imageRows) {
        final storedPath = imageRow['image_path'] as String;
        final relativePath = _pathResolver.relativeImagePath(
          customerId: customerId,
          fileName: path.basename(storedPath),
        );
        final absolutePath = _pathResolver.resolveAbsolutePath(
          documentsDirPath: documentsDir.path,
          storedPath: storedPath,
        );
        final target = _RestoreImageTarget(
          relativePath: relativePath,
          absolutePath: absolutePath,
        );
        allImages.add(target);

        if (await File(absolutePath).exists()) {
          skippedCount++;
        } else {
          missingImages.add(target);
        }
      }
    }

    var completedCount = skippedCount;
    final totalCount = allImages.length;
    _emitProgress(
      RestoreImageProgress(
        completedImages: completedCount,
        totalImages: totalCount,
      ),
    );
    if (totalCount > 0 && missingImages.isNotEmpty) {
      await _notificationService?.showRestoreProgress(
        completed: completedCount,
        total: totalCount,
      );
    }

    if (missingImages.isNotEmpty) {
      var nextIndex = 0;
      var aborted = false;
      Object? firstError;
      StackTrace? firstStackTrace;

      Future<void> runWorker() async {
        while (!aborted) {
          if (nextIndex >= missingImages.length) {
            return;
          }
          final task = missingImages[nextIndex++];
          try {
            await _downloadSingleImage(task);
            completedCount++;
            _emitProgress(
              RestoreImageProgress(
                completedImages: completedCount,
                totalImages: totalCount,
                currentImagePath: task.relativePath,
              ),
            );
            await _notificationService?.showRestoreProgress(
              completed: completedCount,
              total: totalCount,
            );
          } catch (error, stackTrace) {
            _logger.error(
              'Failed downloading restored image ${task.relativePath}',
              error,
              stackTrace,
            );
            if (!aborted) {
              aborted = true;
              firstError = error;
              firstStackTrace = stackTrace;
            }
            return;
          }
        }
      }

      final workerCount = math.min(maxConcurrency, missingImages.length);
      await Future.wait(List.generate(workerCount, (_) => runWorker()));

      if (firstError != null) {
        await _notificationService?.showRestoreFailed(
          message: 'Photo restore paused. Will resume automatically later.',
        );
        Error.throwWithStackTrace(firstError!, firstStackTrace!);
      }
    }

    await _rebuildLocalManifest(documentsDir, allImages);

    if (missingImages.isNotEmpty) {
      await _notificationService?.showRestoreComplete(
        message: 'Restored $totalCount photo(s)',
      );
    }

    return ImageDownloadResult(
      downloadedCount: missingImages.length,
      skippedCount: skippedCount,
    );
  }

  /// Releases internal stream resources.
  Future<void> dispose() => _imageProgressController.close();

  Future<BackupSnapshot?> _downloadSnapshotIfPresent() async {
    if (!await _storage.exists(BackupEngine.snapshotFileName)) {
      return null;
    }
    try {
      final stream = await _storage.download(BackupEngine.snapshotFileName);
      final compressedBytes = await _collectBytes(stream);
      final jsonBytes = Uint8List.fromList(gzip.decode(compressedBytes));
      return _serializer.fromJsonBytes(jsonBytes);
    } on BackupFileNotFoundException {
      return null;
    }
  }

  Future<void> _downloadSingleImage(_RestoreImageTarget target) async {
    final destFile = File(target.absolutePath);
    if (!await destFile.parent.exists()) {
      await destFile.parent.create(recursive: true);
    }

    final partFile = File('${target.absolutePath}.part');
    if (await partFile.exists()) {
      await partFile.delete();
    }

    IOSink? sink;
    try {
      final stream = await _storage.download(target.relativePath);
      sink = partFile.openWrite();
      await sink.addStream(stream);
      await sink.flush();
      await sink.close();
      sink = null;
      await partFile.rename(target.absolutePath);
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await partFile.exists()) {
          await partFile.delete();
        }
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _rebuildLocalManifest(
    Directory documentsDir,
    List<_RestoreImageTarget> allImages,
  ) async {
    final manifestImages = <String, int>{};
    for (final target in allImages) {
      final file = File(target.absolutePath);
      if (await file.exists()) {
        manifestImages[target.relativePath] = await file.length();
      }
    }
    await _writeLocalManifest(
      documentsDir,
      BackupManifest(images: manifestImages),
    );
  }

  Future<void> _writeLocalManifest(
    Directory documentsDir,
    BackupManifest manifest,
  ) async {
    final manifestFile = File(
      path.join(documentsDir.path, BackupEngine.localManifestFileName),
    );
    if (!await manifestFile.parent.exists()) {
      await manifestFile.parent.create(recursive: true);
    }
    await manifestFile.writeAsBytes(manifest.toJsonBytes(), flush: true);
  }

  Future<Uint8List> _collectBytes(Stream<List<int>> stream) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  void _emitProgress(RestoreImageProgress event) {
    if (!_imageProgressController.isClosed) {
      _imageProgressController.add(event);
    }
  }
}

class _RestoreImageTarget {
  final String relativePath;
  final String absolutePath;

  const _RestoreImageTarget({
    required this.relativePath,
    required this.absolutePath,
  });
}
