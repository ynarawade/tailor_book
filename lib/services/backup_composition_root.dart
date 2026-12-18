import '../core/utils/app_logger.dart';
import '../database/database_helper.dart';
import 'backup_engine.dart';
import 'backup_notification_service.dart';
import 'backup_settings_repository.dart';
import 'backup_snapshot_serializer.dart';
import 'change_tracker.dart';
import 'drive_backup_storage.dart';
import 'google_auth_service.dart';
import 'restore_engine.dart';

/// Wired backup service graph shared between the foreground app and background
/// WorkManager tasks.
class BackupComposition {
  /// Shared logger instance.
  final AppLogger logger;

  /// Persisted backup settings repository.
  final SharedPreferencesBackupSettingsRepository settingsRepository;

  /// Persisted dirty-state change tracker.
  final SharedPreferencesChangeTracker changeTracker;

  /// Google Drive `appDataFolder` OAuth service.
  final GoogleAuthService authService;

  /// Google Drive remote storage backend.
  final DriveBackupStorage storage;

  /// Incremental backup engine.
  final BackupEngine engine;

  /// Google Drive restore engine.
  final RestoreEngine restoreEngine;

  /// Local backup/restore notification service.
  final BackupNotificationService notificationService;

  /// Creates a [BackupComposition].
  const BackupComposition({
    required this.logger,
    required this.settingsRepository,
    required this.changeTracker,
    required this.authService,
    required this.storage,
    required this.engine,
    required this.restoreEngine,
    required this.notificationService,
  });

  /// Releases streams and HTTP client resources held by this composition.
  Future<void> dispose() async {
    await engine.dispose();
    await restoreEngine.dispose();
    storage.dispose();
    await settingsRepository.dispose();
  }
}

/// Composition-root factory used by both the app and `callbackDispatcher`
/// to construct a fresh, wired [BackupComposition] without singletons.
BackupComposition createBackupComposition({
  AppLogger logger = const DebugAppLogger(),
}) {
  final settingsRepository = SharedPreferencesBackupSettingsRepository(
    logger: logger,
  );
  final changeTracker = SharedPreferencesChangeTracker();
  final authService = GoogleAuthService(logger: logger);
  final storage = DriveBackupStorage(
    tokenProvider: authService,
    logger: logger,
  );
  final db = DatabaseHelper();
  const serializer = BackupSnapshotSerializer();
  final notificationService = LocalBackupNotificationService(logger: logger);

  final engine = BackupEngine(
    storage: storage,
    serializer: serializer,
    database: SqfliteBackupDatabaseAccess(db),
    changeTracker: changeTracker,
    settingsRepository: settingsRepository,
    notificationService: notificationService,
    logger: logger,
  );
  final restoreEngine = RestoreEngine(
    storage: storage,
    serializer: serializer,
    database: SqfliteRestoreDatabaseAccess(db),
    changeTracker: changeTracker,
    settingsRepository: settingsRepository,
    notificationService: notificationService,
    logger: logger,
  );

  return BackupComposition(
    logger: logger,
    settingsRepository: settingsRepository,
    changeTracker: changeTracker,
    authService: authService,
    storage: storage,
    engine: engine,
    restoreEngine: restoreEngine,
    notificationService: notificationService,
  );
}
