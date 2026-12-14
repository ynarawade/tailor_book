/// Execution phase emitted by [BackupEngine] during a backup run.
enum BackupStage {
  checkingChanges,
  uploadingImages,
  uploadingSnapshot,
  cleaningOrphans,
  completed,
  failed,
}

/// Progress snapshot emitted over `BackupEngine.progress`.
class BackupProgress {
  /// Current backup execution stage.
  final BackupStage stage;

  /// Number of items completed in the current stage.
  final int completedItems;

  /// Total number of items expected in the current stage.
  final int totalItems;

  /// Optional relative path or detail for the item currently being processed.
  final String? currentItem;

  /// Creates a [BackupProgress] event.
  const BackupProgress({
    required this.stage,
    this.completedItems = 0,
    this.totalItems = 0,
    this.currentItem,
  });

  /// Completion fraction in `[0.0, 1.0]` when [totalItems] > 0.
  double? get fraction => totalItems > 0 ? completedItems / totalItems : null;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupProgress &&
        other.stage == stage &&
        other.completedItems == completedItems &&
        other.totalItems == totalItems &&
        other.currentItem == currentItem;
  }

  @override
  int get hashCode =>
      Object.hash(stage, completedItems, totalItems, currentItem);

  @override
  String toString() {
    return 'BackupProgress('
        'stage: $stage, '
        'completedItems: $completedItems, '
        'totalItems: $totalItems, '
        'currentItem: $currentItem'
        ')';
  }
}

/// Result of a `BackupEngine.run()` invocation.
sealed class BackupOutcome {
  const BackupOutcome();
}

/// Backup completed and persisted the updated remote snapshot and manifest.
final class BackupSuccess extends BackupOutcome {
  /// Number of new/changed images uploaded during this run.
  final int uploadedImageCount;

  /// Number of obsolete remote files deleted during this run.
  final int deletedOrphanCount;

  /// Timestamp recorded as `lastBackupAt`.
  final DateTime completedAt;

  /// Creates a [BackupSuccess] outcome.
  const BackupSuccess({
    required this.uploadedImageCount,
    required this.deletedOrphanCount,
    required this.completedAt,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupSuccess &&
        other.uploadedImageCount == uploadedImageCount &&
        other.deletedOrphanCount == deletedOrphanCount &&
        other.completedAt == completedAt;
  }

  @override
  int get hashCode =>
      Object.hash(uploadedImageCount, deletedOrphanCount, completedAt);
}

/// Local data was not dirty (and `force` was `false`), so no remote work ran.
final class BackupNoChanges extends BackupOutcome {
  /// Creates a [BackupNoChanges] outcome.
  const BackupNoChanges();
}

/// Remote backup could not proceed because Google Drive authorization is missing
/// or revoked.
final class BackupAuthRequired extends BackupOutcome {
  /// Human-readable reason.
  final String message;

  /// Creates a [BackupAuthRequired] outcome.
  const BackupAuthRequired([
    this.message = 'Google Drive authorization is required.',
  ]);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupAuthRequired && other.message == message;
  }

  @override
  int get hashCode => message.hashCode;
}

/// Backup failed due to a network, quota, or I/O error; dirty flag stays set.
final class BackupFailed extends BackupOutcome {
  /// Human-readable failure message.
  final String message;

  /// Underlying error object, if available.
  final Object? error;

  /// Whether failure was caused by remote storage quota exhaustion.
  final bool isStorageFull;

  /// Creates a [BackupFailed] outcome.
  const BackupFailed(
    this.message, {
    this.error,
    this.isStorageFull = false,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupFailed &&
        other.message == message &&
        other.error == error &&
        other.isStorageFull == isStorageFull;
  }

  @override
  int get hashCode => Object.hash(message, error, isStorageFull);
}
