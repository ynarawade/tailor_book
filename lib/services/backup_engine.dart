import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import '../core/utils/app_logger.dart';
import '../database/database_helper.dart';
import '../models/backup_engine_types.dart';
import '../models/backup_manifest.dart';
import 'backup_failures.dart';
import 'backup_image_path_resolver.dart';
import 'backup_notification_service.dart';
import 'backup_settings_repository.dart';
import 'backup_snapshot_serializer.dart';
import 'backup_storage.dart';
import 'change_tracker.dart';

/// Read-only database access required by [BackupEngine] so tests can inject
/// an in-memory fake without SQLite channels.
abstract interface class BackupDatabaseAccess {
  /// Returns all customer rows from `customers`.
  Future<List<Map<String, dynamic>>> getAllCustomers();

  /// Returns all image rows belonging to [customerId] from `images`.
  Future<List<Map<String, dynamic>>> getCustomerImages(int customerId);
}

/// Default [BackupDatabaseAccess] delegating to [DatabaseHelper].
class SqfliteBackupDatabaseAccess implements BackupDatabaseAccess {
  final DatabaseHelper _db;

  /// Creates a [SqfliteBackupDatabaseAccess].
  const SqfliteBackupDatabaseAccess(this._db);

  @override
  Future<List<Map<String, dynamic>>> getAllCustomers() =>
      _db.getAllCustomers();

  @override
  Future<List<Map<String, dynamic>>> getCustomerImages(int customerId) =>
      _db.getCustomerImages(customerId);
}

/// Orchestrates incremental, offline-first Google Drive backups.
class BackupEngine {
  /// Remote filename for the gzipped JSON snapshot.
  static const String snapshotFileName = 'snapshot.json.gz';

  /// Remote filename for the image manifest JSON.
  static const String manifestFileName = 'manifest.json';

  /// Local cache filename for the last committed manifest inside documents dir.
  static const String localManifestFileName = 'backup_manifest.json';

  final BackupStorage _storage;
  final BackupSnapshotSerializer _serializer;
  final BackupDatabaseAccess _database;
  final ChangeTracker _changeTracker;
  final BackupSettingsRepository _settingsRepository;
  final Future<Directory> Function() _documentsDirectoryProvider;
  final BackupImagePathResolver _pathResolver;
  final BackupNotificationService? _notificationService;
  final AppLogger _logger;
  final DateTime Function() _clock;

  final _AsyncMutex _mutex = _AsyncMutex();
  final StreamController<BackupProgress> _progressController =
      StreamController<BackupProgress>.broadcast();

  /// Creates a [BackupEngine] with all core dependencies constructor-injected.
  BackupEngine({
    required BackupStorage storage,
    required BackupSnapshotSerializer serializer,
    required BackupDatabaseAccess database,
    required ChangeTracker changeTracker,
    required BackupSettingsRepository settingsRepository,
    Future<Directory> Function()? documentsDirectoryProvider,
    BackupImagePathResolver pathResolver = const BackupImagePathResolver(),
    BackupNotificationService? notificationService,
    AppLogger logger = const DebugAppLogger(),
    DateTime Function()? clock,
  })  : _storage = storage,
        _serializer = serializer,
        _database = database,
        _changeTracker = changeTracker,
        _settingsRepository = settingsRepository,
        _documentsDirectoryProvider =
            documentsDirectoryProvider ?? getApplicationDocumentsDirectory,
        _pathResolver = pathResolver,
        _notificationService = notificationService,
        _logger = logger,
        _clock = clock ?? DateTime.now;

  /// Broadcast stream of [BackupProgress] events for active runs.
  Stream<BackupProgress> get progress => _progressController.stream;

  /// Executes an incremental backup serialized by an internal mutex.
  ///
  /// When [force] is `false` and [ChangeTracker.isDirty] is `false`, returns
  /// [BackupNoChanges] without touching remote storage.
  Future<BackupOutcome> run({bool force = false}) {
    return _mutex.synchronized(() => _executeRun(force: force));
  }

  /// Releases the internal progress stream controller.
  Future<void> dispose() => _progressController.close();

  Future<BackupOutcome> _executeRun({required bool force}) async {
    _emitProgress(const BackupProgress(stage: BackupStage.checkingChanges));

    try {
      final isDirty = await _changeTracker.isDirty;
      if (!isDirty && !force) {
        _emitProgress(const BackupProgress(stage: BackupStage.completed));
        return const BackupNoChanges();
      }

      await _notificationService?.showBackupProgress(
        completed: 0,
        total: 0,
        subtitle: 'Preparing backup…',
      );

      final documentsDir = await _documentsDirectoryProvider();
      final customerRows = await _database.getAllCustomers();
      final imagesByCustomerId = <int, List<Map<String, dynamic>>>{};
      final activeImagesByRelativePath = <String, _LocalImageFile>{};

      for (final customerRow in customerRows) {
        final customerId = customerRow['id'] as int;
        final imageRows = await _database.getCustomerImages(customerId);
        imagesByCustomerId[customerId] = imageRows;

        for (final imageRow in imageRows) {
          final storedPath = imageRow['image_path'] as String;
          final absolutePath = _pathResolver.resolveAbsolutePath(
            documentsDirPath: documentsDir.path,
            storedPath: storedPath,
          );
          final file = File(absolutePath);
          if (!await file.exists()) {
            _logger.debug('Skipping missing local image: $absolutePath');
            continue;
          }

          final relativePath = _pathResolver.relativeImagePath(
            customerId: customerId,
            fileName: path.basename(storedPath),
          );
          final fileSize = await file.length();
          activeImagesByRelativePath[relativePath] = _LocalImageFile(
            relativePath: relativePath,
            file: file,
            size: fileSize,
          );
        }
      }

      final localManifestFile = File(
        path.join(documentsDir.path, localManifestFileName),
      );
      final baselineManifest = await _loadBaselineManifest(localManifestFile);

      final activeImages = activeImagesByRelativePath.values.toList();
      final imagesToUpload = activeImages
          .where(
            (img) => !baselineManifest.hasMatchingImage(
              img.relativePath,
              img.size,
            ),
          )
          .toList(growable: false);

      for (var i = 0; i < imagesToUpload.length; i++) {
        final image = imagesToUpload[i];
        if (i == 0) {
          _emitProgress(
            BackupProgress(
              stage: BackupStage.uploadingImages,
              completedItems: 0,
              totalItems: imagesToUpload.length,
              currentItem: image.relativePath,
            ),
          );
          await _notificationService?.showBackupProgress(
            completed: 0,
            total: imagesToUpload.length,
          );
        }
        await _storage.upload(
          image.relativePath,
          image.file.openRead(),
          image.size,
        );
        _emitProgress(
          BackupProgress(
            stage: BackupStage.uploadingImages,
            completedItems: i + 1,
            totalItems: imagesToUpload.length,
            currentItem: image.relativePath,
          ),
        );
        await _notificationService?.showBackupProgress(
          completed: i + 1,
          total: imagesToUpload.length,
        );
      }

      _emitProgress(
        const BackupProgress(
          stage: BackupStage.uploadingSnapshot,
          completedItems: 0,
          totalItems: 2,
          currentItem: snapshotFileName,
        ),
      );
      await _notificationService?.showBackupProgress(
        completed: 0,
        total: 0,
        subtitle: 'Uploading backup snapshot…',
      );

      final now = _clock();
      final snapshot = _serializer.fromDatabaseRows(
        customerRows: customerRows,
        imagesByCustomerId: imagesByCustomerId,
        exportedAt: now,
      );
      final jsonBytes = _serializer.toJsonBytes(snapshot);
      final gzippedSnapshot = Uint8List.fromList(gzip.encode(jsonBytes));

      await _storage.upload(
        snapshotFileName,
        Stream<List<int>>.value(gzippedSnapshot),
        gzippedSnapshot.length,
      );

      _emitProgress(
        const BackupProgress(
          stage: BackupStage.uploadingSnapshot,
          completedItems: 1,
          totalItems: 2,
          currentItem: manifestFileName,
        ),
      );

      final nextManifest = BackupManifest(
        images: {
          for (final image in activeImages) image.relativePath: image.size,
        },
      );
      final manifestBytes = nextManifest.toJsonBytes();
      await _storage.upload(
        manifestFileName,
        Stream<List<int>>.value(manifestBytes),
        manifestBytes.length,
      );
      await _saveLocalManifest(localManifestFile, manifestBytes);

      _emitProgress(
        const BackupProgress(
          stage: BackupStage.uploadingSnapshot,
          completedItems: 2,
          totalItems: 2,
          currentItem: manifestFileName,
        ),
      );

      final activeRemoteNames = <String>{
        snapshotFileName,
        manifestFileName,
        ...nextManifest.images.keys,
      };
      final remoteNames = await _storage.list();
      final orphans = remoteNames
          .where((name) => !activeRemoteNames.contains(name))
          .toList(growable: false);

      if (orphans.isNotEmpty) {
        _emitProgress(
          BackupProgress(
            stage: BackupStage.cleaningOrphans,
            completedItems: 0,
            totalItems: orphans.length,
            currentItem: orphans.first,
          ),
        );
        for (var i = 0; i < orphans.length; i++) {
          final orphan = orphans[i];
          await _storage.delete(orphan);
          _emitProgress(
            BackupProgress(
              stage: BackupStage.cleaningOrphans,
              completedItems: i + 1,
              totalItems: orphans.length,
              currentItem: orphan,
            ),
          );
        }
      }

      await _changeTracker.clearDirty();
      final currentSettings = await _settingsRepository.load();
      await _settingsRepository.save(
        currentSettings.copyWith(lastBackupAt: now, lastError: null),
      );

      _emitProgress(const BackupProgress(stage: BackupStage.completed));
      final completeMessage = imagesToUpload.isNotEmpty
          ? 'Backed up ${imagesToUpload.length} photo(s) to Google Drive'
          : 'Google Drive backup is up to date';
      await _notificationService?.showBackupComplete(message: completeMessage);
      return BackupSuccess(
        uploadedImageCount: imagesToUpload.length,
        deletedOrphanCount: orphans.length,
        completedAt: now,
      );
    } on AuthRequired catch (error, stackTrace) {
      _logger.error('Backup halted: auth required', error, stackTrace);
      await _recordFailureError(error.message);
      _emitProgress(const BackupProgress(stage: BackupStage.failed));
      await _notificationService?.showBackupFailed(message: error.message);
      return BackupAuthRequired(error.message);
    } on StorageFull catch (error, stackTrace) {
      _logger.error('Backup failed: Drive storage full', error, stackTrace);
      await _recordFailureError(error.message);
      _emitProgress(const BackupProgress(stage: BackupStage.failed));
      await _notificationService?.showBackupFailed(message: error.message);
      return BackupFailed(error.message, error: error, isStorageFull: true);
    } on BackupFailure catch (error, stackTrace) {
      _logger.error('Backup failed', error, stackTrace);
      await _recordFailureError(error.message);
      _emitProgress(const BackupProgress(stage: BackupStage.failed));
      await _notificationService?.showBackupFailed(message: error.message);
      return BackupFailed(error.message, error: error);
    } catch (error, stackTrace) {
      _logger.error('Unexpected backup failure', error, stackTrace);
      final message = error.toString();
      await _recordFailureError(message);
      _emitProgress(const BackupProgress(stage: BackupStage.failed));
      await _notificationService?.showBackupFailed(message: message);
      return BackupFailed(message, error: error);
    }
  }

  Future<BackupManifest> _loadBaselineManifest(File localManifestFile) async {
    if (await localManifestFile.exists()) {
      try {
        final raw = await localManifestFile.readAsString();
        return BackupManifest.fromJsonString(raw);
      } catch (error, stackTrace) {
        _logger.error(
          'Failed to parse local manifest; checking remote',
          error,
          stackTrace,
        );
      }
    }

    if (await _storage.exists(manifestFileName)) {
      try {
        final stream = await _storage.download(manifestFileName);
        final bytes = await _collectBytes(stream);
        return BackupManifest.fromJsonBytes(bytes);
      } catch (error, stackTrace) {
        if (error is BackupFailure) {
          rethrow;
        }
        _logger.error(
          'Failed to parse remote manifest; starting fresh',
          error,
          stackTrace,
        );
      }
    }

    return const BackupManifest.empty();
  }

  Future<void> _saveLocalManifest(
    File localManifestFile,
    Uint8List manifestBytes,
  ) async {
    if (!await localManifestFile.parent.exists()) {
      await localManifestFile.parent.create(recursive: true);
    }
    await localManifestFile.writeAsBytes(manifestBytes, flush: true);
  }

  Future<void> _recordFailureError(String message) async {
    try {
      final current = await _settingsRepository.load();
      await _settingsRepository.save(current.copyWith(lastError: message));
    } catch (error, stackTrace) {
      _logger.error('Failed to persist backup lastError', error, stackTrace);
    }
  }

  Future<Uint8List> _collectBytes(Stream<List<int>> stream) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in stream) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  void _emitProgress(BackupProgress event) {
    if (!_progressController.isClosed) {
      _progressController.add(event);
    }
  }
}

class _LocalImageFile {
  final String relativePath;
  final File file;
  final int size;

  const _LocalImageFile({
    required this.relativePath,
    required this.file,
    required this.size,
  });
}

class _AsyncMutex {
  Future<void> _tail = Future<void>.value();

  Future<T> synchronized<T>(Future<T> Function() action) {
    final completer = Completer<void>();
    final previous = _tail;
    _tail = completer.future;

    return previous.then((_) async {
      try {
        return await action();
      } finally {
        completer.complete();
      }
    });
  }
}
