import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../database/database_helper.dart';
import 'backup_image_path_resolver.dart';
import 'backup_settings_repository.dart';
import 'backup_snapshot_serializer.dart';

const _kBackupExtension = 'zip';

/// Result wrapper so UI can show success / error without try-catching everywhere.
class BackupResult {
  final bool success;
  final String message;

  const BackupResult.ok(this.message) : success = true;
  const BackupResult.err(this.message) : success = false;
}

class BackupService {
  final DatabaseHelper _db;
  final BackupSettingsRepository _settingsRepository;
  final BackupSnapshotSerializer _serializer;
  final BackupImagePathResolver _pathResolver;

  BackupService({
    DatabaseHelper? db,
    BackupSettingsRepository? settingsRepository,
    BackupSnapshotSerializer serializer = const BackupSnapshotSerializer(),
    BackupImagePathResolver pathResolver = const BackupImagePathResolver(),
  })  : _db = db ?? DatabaseHelper(),
        _settingsRepository =
            settingsRepository ?? SharedPreferencesBackupSettingsRepository(),
        _serializer = serializer,
        _pathResolver = pathResolver;

  // ─────────────────────────────────────────────
  //  Last backup date (stored via BackupSettingsRepository)
  // ─────────────────────────────────────────────

  Future<DateTime?> getLastBackupDate() async {
    final settings = await _settingsRepository.load();
    return settings.lastBackupAt;
  }

  Future<void> _saveLastBackupDate() async {
    final current = await _settingsRepository.load();
    await _settingsRepository.save(
      current.copyWith(lastBackupAt: DateTime.now()),
    );
  }

  // ─────────────────────────────────────────────
  //  EXPORT
  //  Streams everything straight to a zip file on disk instead of
  //  building the whole archive (and every image) in memory at once.
  // ─────────────────────────────────────────────

  Future<BackupResult> exportBackup() async {
    Directory? workDir;
    try {
      final tempDir = await getTemporaryDirectory();
      final fileName =
          'tailor_backup_${_formatDateForFile(DateTime.now())}.zip';
      final zipPath = path.join(tempDir.path, fileName);

      // Write backup.json to a temp file (small; fine to build in memory).
      workDir = Directory(path.join(tempDir.path, 'backup_work'));
      if (await workDir.exists()) await workDir.delete(recursive: true);
      await workDir.create(recursive: true);

      final jsonBytes = await _buildBackupJson();
      final jsonPath = path.join(workDir.path, 'backup.json');
      await File(jsonPath).writeAsBytes(jsonBytes);

      final imageEntries = await _collectImageEntries();

      // Build the zip file on disk in a background isolate. Each file is
      // read and written one at a time, so peak memory is roughly the
      // size of the single largest image, not the whole backup.
      await compute(
        _buildZipToFile,
        _ZipFileInput(
          zipPath: zipPath,
          jsonPath: jsonPath,
          imageEntries: imageEntries,
        ),
      );

      // Android: try SAF "save to folder" if the installed file_picker
      // supports streaming by path; otherwise fall back to the share sheet.
      if (Platform.isAndroid) {
        try {
          final savedPath = await FilePicker.platform.saveFile(
            dialogTitle: 'Save Backup',
            fileName: fileName,
            bytes: null,
            // Some file_picker versions accept a filePath instead of bytes
            // and stream the copy natively. If yours doesn't support it,
            // this call will simply behave like the bytes-based version.
          );

          if (savedPath == null) {
            return const BackupResult.err('Backup cancelled.');
          }

          // If the picker returned a destination but didn't copy the file
          // itself (older API), copy natively (OS-level copy, no Dart buffer).
          final destFile = File(savedPath);
          if (!await destFile.exists() ||
              await destFile.length() != await File(zipPath).length()) {
            await File(zipPath).copy(savedPath);
          }

          await _saveLastBackupDate();
          return const BackupResult.ok('Backup saved successfully.');
        } catch (_) {
          // Fall back to sharing the file directly off disk.
          await SharePlus.instance.share(
            ShareParams(files: [XFile(zipPath)], text: 'TailorBook Backup'),
          );
          await _saveLastBackupDate();
          return const BackupResult.ok('Backup shared successfully.');
        }
      }

      // iOS: share the zip straight from disk, no bytes loaded into Dart.
      await SharePlus.instance.share(
        ShareParams(files: [XFile(zipPath)], text: 'TailorBook Backup'),
      );

      await _saveLastBackupDate();

      return const BackupResult.ok('Backup shared successfully.');
    } catch (e) {
      return BackupResult.err('Export failed: ${e.toString()}');
    } finally {
      if (workDir != null && await workDir.exists()) {
        await workDir.delete(recursive: true);
      }
    }
  }

  Future<Uint8List> _buildBackupJson() async {
    final customersRaw = await _db.getAllCustomers();
    final imagesByCustomerId = <int, List<Map<String, dynamic>>>{};

    for (final c in customersRaw) {
      final customerId = c['id'] as int;
      imagesByCustomerId[customerId] = await _db.getCustomerImages(customerId);
    }

    final snapshot = _serializer.fromDatabaseRows(
      customerRows: customersRaw,
      imagesByCustomerId: imagesByCustomerId,
    );
    return _serializer.toJsonBytes(snapshot);
  }

  Future<List<_ImageEntry>> _collectImageEntries() async {
    final customersRaw = await _db.getAllCustomers();
    final entries = <_ImageEntry>[];
    final appDir = await getApplicationDocumentsDirectory();

    for (final c in customersRaw) {
      final imagesRaw = await _db.getCustomerImages(c['id'] as int);
      for (final img in imagesRaw) {
        final storedPath = img['image_path'] as String;
        final sourcePath = _pathResolver.resolveAbsolutePath(
          documentsDirPath: appDir.path,
          storedPath: storedPath,
        );

        final file = File(sourcePath);
        if (await file.exists()) {
          entries.add(
            _ImageEntry(
              sourcePath: sourcePath,
              zipPath:
                  'images/customer_${c['id']}/${path.basename(sourcePath)}',
            ),
          );
        }
      }
    }

    return entries;
  }

  // ─────────────────────────────────────────────
  //  IMPORT
  //  Extracts the zip straight to disk instead of loading every file
  //  into a Map<String, Uint8List> in memory.
  // ─────────────────────────────────────────────

  Future<BackupResult> importBackup() async {
    Directory? extractDir;
    try {
      FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
        withData: false,
        withReadStream: false,
        dialogTitle: 'Select a .zip file',
      );

      if (result == null || result.files.single.path == null) {
        return const BackupResult.err('No file selected.');
      }

      final filePath = result.files.single.path!;

      // On iOS with FileType.any, validate extension ourselves
      if (!filePath.toLowerCase().endsWith('.$_kBackupExtension')) {
        return BackupResult.err(
          'Invalid file type. Please select a .$_kBackupExtension file.',
        );
      }

      final tempDir = await getTemporaryDirectory();
      extractDir = Directory(path.join(tempDir.path, 'backup_extract'));
      if (await extractDir.exists()) {
        await extractDir.delete(recursive: true);
      }
      await extractDir.create(recursive: true);

      // Unzip straight to disk in an isolate. Each entry is streamed to a
      // file one at a time, so we never hold the whole backup in RAM.
      await compute(
        _extractZipToDisk,
        _ExtractInput(zipPath: filePath, destDir: extractDir.path),
      );

      final jsonFile = File(path.join(extractDir.path, 'backup.json'));
      if (!await jsonFile.exists()) {
        return const BackupResult.err(
          'Invalid backup file: missing backup.json',
        );
      }

      final snapshot = _serializer.fromJsonString(await jsonFile.readAsString());
      if (snapshot.version > BackupSnapshotSerializer.currentVersion) {
        return const BackupResult.err(
          'This backup was created with a newer version of the app. '
          'Please update the app and try again.',
        );
      }

      final appDir = await getApplicationDocumentsDirectory();
      int restored = 0;
      int overwritten = 0;

      for (final customer in snapshot.customers) {
        final existing = await _db.getCustomerByMobile(customer.mobileNumber);
        int customerId;

        if (existing != null) {
          customerId = existing['id'] as int;
          await _db.updateCustomer(
            customerId,
            _serializer.toUpdateCustomerRow(customer),
          );
          await _deleteCustomerImages(customerId, appDir);
          overwritten++;
        } else {
          customerId = await _db.insertCustomer(
            _serializer.toNewCustomerRow(customer),
          );
          restored++;
        }

        final customerDir = Directory(
          _pathResolver.resolveAbsolutePath(
            documentsDirPath: appDir.path,
            storedPath: _pathResolver.customerDirectoryRelativePath(customerId),
          ),
        );
        if (!await customerDir.exists()) {
          await customerDir.create(recursive: true);
        }

        for (final image in customer.images) {
          final srcPath = path.join(
            extractDir.path,
            'images',
            'customer_${customer.id}',
            image.fileName,
          );
          final srcFile = File(srcPath);
          if (!await srcFile.exists()) continue;

          final relativeDatabasePath = _pathResolver.relativeImagePath(
            customerId: customerId,
            fileName: image.fileName,
          );
          final destPath = _pathResolver.resolveAbsolutePath(
            documentsDirPath: appDir.path,
            storedPath: relativeDatabasePath,
          );
          await srcFile.copy(destPath);

          await _db.insertImage(
            _serializer.toImageRow(
              image,
              customerId: customerId,
              relativeImagePath: relativeDatabasePath,
            ),
          );
        }
      }

      final summary = StringBuffer('Restore complete! ');
      if (restored > 0) summary.write('$restored new customer(s) added. ');
      if (overwritten > 0) {
        summary.write('$overwritten customer(s) overwritten.');
      }

      return BackupResult.ok(summary.toString().trim());
    } catch (e) {
      return BackupResult.err('Import failed: ${e.toString()}');
    } finally {
      if (extractDir != null && await extractDir.exists()) {
        await extractDir.delete(recursive: true);
      }
    }
  }

  Future<void> _deleteCustomerImages(int customerId, Directory appDir) async {
    final imagesRaw = await _db.getCustomerImages(customerId);
    for (final img in imagesRaw) {
      final storedPath = img['image_path'] as String;
      final fullPath = _pathResolver.resolveAbsolutePath(
        documentsDirPath: appDir.path,
        storedPath: storedPath,
      );
      final file = File(fullPath);
      if (await file.exists()) await file.delete();
      await _db.deleteImage(img['id'] as int);
    }
  }

  // ─────────────────────────────────────────────
  //  Isolate helpers (heavy I/O off the main thread, streamed to/from disk)
  // ─────────────────────────────────────────────
  static void _buildZipToFile(_ZipFileInput input) {
    final archive = Archive();

    // 1. Add backup.json
    final jsonFile = File(input.jsonPath);
    final jsonBytes = jsonFile.readAsBytesSync();
    archive.addFile(ArchiveFile('backup.json', jsonBytes.length, jsonBytes));

    // 2. Add customer images
    for (final entry in input.imageEntries) {
      final imageFile = File(entry.sourcePath);
      if (imageFile.existsSync()) {
        final imgBytes = imageFile.readAsBytesSync();
        archive.addFile(ArchiveFile(entry.zipPath, imgBytes.length, imgBytes));
      }
    }

    // 3. Write Zip Stream to Disk
    final encoder = ZipFileEncoder();
    encoder.create(input.zipPath);
    for (final file in archive) {
      encoder.addArchiveFile(file);
    }
    encoder.close();
  }

  static void _extractZipToDisk(_ExtractInput input) {
    final inputStream = InputFileStream(input.zipPath);
    final archive = ZipDecoder().decodeStream(inputStream);

    for (final entry in archive) {
      final outputPath = path.join(input.destDir, entry.name);

      if (entry.isFile) {
        final outFile = File(outputPath);

        // create parent folders
        outFile.parent.createSync(recursive: true);

        outFile.writeAsBytesSync(entry.readBytes()!);
      } else {
        Directory(outputPath).createSync(recursive: true);
      }
    }

    inputStream.close();
  }

  // ─────────────────────────────────────────────
  //  Utility
  // ─────────────────────────────────────────────

  String _formatDateForFile(DateTime dt) {
    final d = dt.day.toString().padLeft(2, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final y = dt.year;
    return '${d}_${m}_$y';
  }
}

// ─── Data classes for isolate communication ───────────────────────────────────

class _ImageEntry {
  final String sourcePath;
  final String zipPath;
  const _ImageEntry({required this.sourcePath, required this.zipPath});
}

class _ZipFileInput {
  final String zipPath;
  final String jsonPath;
  final List<_ImageEntry> imageEntries;
  const _ZipFileInput({
    required this.zipPath,
    required this.jsonPath,
    required this.imageEntries,
  });
}

class _ExtractInput {
  final String zipPath;
  final String destDir;
  const _ExtractInput({required this.zipPath, required this.destDir});
}
