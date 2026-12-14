/// Metadata about an available remote Drive backup snapshot.
class RemoteBackupMetadata {
  /// Backup schema version.
  final int version;

  /// Timestamp when the remote backup was exported.
  final DateTime exportedAt;

  /// Number of customers contained in the remote snapshot.
  final int customerCount;

  /// Total number of images referenced across all customers.
  final int imageCount;

  /// Creates a [RemoteBackupMetadata].
  const RemoteBackupMetadata({
    required this.version,
    required this.exportedAt,
    required this.customerCount,
    required this.imageCount,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RemoteBackupMetadata &&
        other.version == version &&
        other.exportedAt == exportedAt &&
        other.customerCount == customerCount &&
        other.imageCount == imageCount;
  }

  @override
  int get hashCode =>
      Object.hash(version, exportedAt, customerCount, imageCount);

  @override
  String toString() {
    return 'RemoteBackupMetadata('
        'version: $version, '
        'exportedAt: $exportedAt, '
        'customerCount: $customerCount, '
        'imageCount: $imageCount'
        ')';
  }
}

/// Summary returned after `RestoreEngine.restore()` commits DB records.
class RestoreDbResult {
  /// Number of customer rows inserted.
  final int customerCount;

  /// Number of image rows inserted.
  final int imageCount;

  /// Export timestamp of the restored snapshot.
  final DateTime exportedAt;

  /// Creates a [RestoreDbResult].
  const RestoreDbResult({
    required this.customerCount,
    required this.imageCount,
    required this.exportedAt,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RestoreDbResult &&
        other.customerCount == customerCount &&
        other.imageCount == imageCount &&
        other.exportedAt == exportedAt;
  }

  @override
  int get hashCode => Object.hash(customerCount, imageCount, exportedAt);
}

/// Summary returned after `RestoreEngine.downloadImages()` finishes.
class ImageDownloadResult {
  /// Number of images newly downloaded from remote storage.
  final int downloadedCount;

  /// Number of images skipped because they already existed locally.
  final int skippedCount;

  /// Creates an [ImageDownloadResult].
  const ImageDownloadResult({
    required this.downloadedCount,
    required this.skippedCount,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ImageDownloadResult &&
        other.downloadedCount == downloadedCount &&
        other.skippedCount == skippedCount;
  }

  @override
  int get hashCode => Object.hash(downloadedCount, skippedCount);
}

/// Progress emitted during `RestoreEngine.downloadImages()`.
class RestoreImageProgress {
  /// Number of image files processed (downloaded or skipped) so far.
  final int completedImages;

  /// Total number of image files tracked in the restored database.
  final int totalImages;

  /// Relative path of the latest processed image, if any.
  final String? currentImagePath;

  /// Creates a [RestoreImageProgress].
  const RestoreImageProgress({
    required this.completedImages,
    required this.totalImages,
    this.currentImagePath,
  });
}

/// Thrown when `RestoreEngine.restore()` is invoked against a non-empty local
/// database.
class NonEmptyDatabaseException implements Exception {
  /// Human-readable explanation.
  final String message;

  /// Creates a [NonEmptyDatabaseException].
  const NonEmptyDatabaseException([
    this.message =
        'Restore is only allowed when the local database is empty.',
  ]);

  @override
  String toString() => 'NonEmptyDatabaseException: $message';
}
