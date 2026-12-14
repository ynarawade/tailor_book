import '../core/utils/app_logger.dart';
import '../database/database_helper.dart';
import 'backup_engine.dart';
import 'backup_settings_repository.dart';
import 'backup_snapshot_serializer.dart';
import 'change_tracker.dart';
import 'drive_backup_storage.dart';
import 'google_auth_service.dart';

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

  /// Creates a [BackupComposition].
  const BackupComposition({
    required this.logger,
    required this.settingsRepository,
    required this.changeTracker,
    required this.authService,
    required this.storage,
    required this.engine,
  });

  /// Releases streams and HTTP client resources held by this composition.
  Future<void> dispose() async {
    await engine.dispose();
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
  final engine = BackupEngine(
    storage: storage,
    serializer: const BackupSnapshotSerializer(),
    database: SqfliteBackupDatabaseAccess(DatabaseHelper()),
    changeTracker: changeTracker,
    settingsRepository: settingsRepository,
    logger: logger,
  );

  return BackupComposition(
    logger: logger,
    settingsRepository: settingsRepository,
    changeTracker: changeTracker,
    authService: authService,
    storage: storage,
    engine: engine,
  );
}
