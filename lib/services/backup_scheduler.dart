import 'dart:io';

import 'package:workmanager/workmanager.dart';

import '../core/utils/app_logger.dart';
import '../models/backup_engine_types.dart';
import '../models/backup_settings.dart';
import 'backup_composition_root.dart';
import 'backup_engine.dart';
import 'backup_failures.dart';
import 'backup_settings_repository.dart';
import 'change_tracker.dart';

/// Top-level WorkManager entry point invoked in a background isolate.
@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((taskName, inputData) async {
    final composition = createBackupComposition();
    try {
      return await executeBackupBackgroundTask(
        taskName: taskName,
        engine: composition.engine,
        settingsRepository: composition.settingsRepository,
        logger: composition.logger,
      );
    } finally {
      await composition.dispose();
    }
  });
}

/// Executes a single background backup invocation and returns whether
/// WorkManager should consider the run finished (`true`) or retry with backoff
/// (`false`).
Future<bool> executeBackupBackgroundTask({
  required String taskName,
  required BackupEngine engine,
  required BackupSettingsRepository settingsRepository,
  AppLogger logger = const DebugAppLogger(),
}) async {
  if (taskName != BackupScheduler.backupTaskName &&
      taskName != BackupScheduler.manualBackupTaskName) {
    logger.debug('Ignoring unknown WorkManager task: $taskName');
    return true;
  }

  final force = taskName == BackupScheduler.manualBackupTaskName;
  try {
    final outcome = await engine.run(force: force);
    switch (outcome) {
      case BackupSuccess():
      case BackupNoChanges():
        return true;
      case BackupAuthRequired(:final message):
        await _persistLastError(settingsRepository, message, logger);
        return true;
      case BackupFailed(:final message, :final isStorageFull):
        await _persistLastError(settingsRepository, message, logger);
        // StorageFull requires user action; network/transient failures return
        // false so WorkManager retries with backoff.
        return isStorageFull;
    }
  } on AuthRequired catch (error, stackTrace) {
    logger.error('Background backup requires auth', error, stackTrace);
    await _persistLastError(settingsRepository, error.message, logger);
    return true;
  } catch (error, stackTrace) {
    logger.error(
      'Background backup failed; requesting WorkManager retry',
      error,
      stackTrace,
    );
    await _persistLastError(settingsRepository, error.toString(), logger);
    return false;
  }
}

Future<void> _persistLastError(
  BackupSettingsRepository settingsRepository,
  String message,
  AppLogger logger,
) async {
  try {
    final current = await settingsRepository.load();
    if (current.lastError != message) {
      await settingsRepository.save(current.copyWith(lastError: message));
    }
  } catch (error, stackTrace) {
    logger.error('Failed to persist background backup error', error, stackTrace);
  }
}

/// Thin abstraction over `workmanager` for dependency injection and testing.
abstract interface class WorkmanagerClient {
  /// Registers the top-level [callbackDispatcher].
  Future<void> initialize(
    Function callbackDispatcher, {
    bool isInDebugMode = false,
  });

  /// Registers or updates a periodic task under [uniqueName].
  Future<void> registerPeriodicTask(
    String uniqueName,
    String taskName, {
    Duration? frequency,
    Constraints? constraints,
    ExistingPeriodicWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
  });

  /// Registers a one-off task under [uniqueName].
  Future<void> registerOneOffTask(
    String uniqueName,
    String taskName, {
    Constraints? constraints,
    ExistingWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
  });

  /// Cancels any scheduled work with [uniqueName].
  Future<void> cancelByUniqueName(String uniqueName);
}

/// Default [WorkmanagerClient] backed by the `workmanager` plugin.
class PluginWorkmanagerClient implements WorkmanagerClient {
  final Workmanager _workmanager;

  /// Creates a [PluginWorkmanagerClient].
  PluginWorkmanagerClient({Workmanager? workmanager})
      : _workmanager = workmanager ?? Workmanager();

  @override
  Future<void> initialize(
    Function callbackDispatcher, {
    bool isInDebugMode = false,
  }) {
    // ignore: deprecated_member_use
    return _workmanager.initialize(callbackDispatcher, isInDebugMode: isInDebugMode);
  }

  @override
  Future<void> registerPeriodicTask(
    String uniqueName,
    String taskName, {
    Duration? frequency,
    Constraints? constraints,
    ExistingPeriodicWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
  }) {
    return _workmanager.registerPeriodicTask(
      uniqueName,
      taskName,
      frequency: frequency,
      constraints: constraints,
      existingWorkPolicy: existingWorkPolicy,
      backoffPolicy: backoffPolicy,
      backoffPolicyDelay: backoffPolicyDelay,
    );
  }

  @override
  Future<void> registerOneOffTask(
    String uniqueName,
    String taskName, {
    Constraints? constraints,
    ExistingWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
  }) {
    return _workmanager.registerOneOffTask(
      uniqueName,
      taskName,
      constraints: constraints,
      existingWorkPolicy: existingWorkPolicy,
      backoffPolicy: backoffPolicy,
      backoffPolicyDelay: backoffPolicyDelay,
    );
  }

  @override
  Future<void> cancelByUniqueName(String uniqueName) {
    return _workmanager.cancelByUniqueName(uniqueName);
  }
}

/// Schedules periodic and overdue one-off Android Drive backups via WorkManager.
class BackupScheduler {
  /// Unique WorkManager identifier for the periodic backup job.
  static const String periodicUniqueName = 'atelier_periodic_backup';

  /// Unique WorkManager identifier for the overdue catch-up one-off job.
  static const String overdueUniqueName = 'atelier_overdue_backup';

  /// Unique WorkManager identifier for a user-initiated "Back up now" job.
  static const String manualUniqueName = 'atelier_manual_backup';

  /// Task name routed through [callbackDispatcher] for scheduled runs.
  static const String backupTaskName = 'atelier_drive_backup';

  /// Task name routed through [callbackDispatcher] for manual forced runs.
  static const String manualBackupTaskName = 'atelier_manual_drive_backup';

  /// Interval for [BackupFrequency.daily].
  static const Duration dailyInterval = Duration(hours: 24);

  /// Interval for [BackupFrequency.weekly].
  static const Duration weeklyInterval = Duration(days: 7);

  /// Initial delay for WorkManager exponential backoff retries.
  static const Duration defaultBackoffDelay = Duration(minutes: 5);

  final WorkmanagerClient _workmanager;
  final BackupSettingsRepository _settingsRepository;
  final ChangeTracker _changeTracker;
  final DateTime Function() _clock;
  final bool _isAndroid;
  final AppLogger _logger;

  bool _initialized = false;

  /// Creates a [BackupScheduler].
  BackupScheduler({
    required WorkmanagerClient workmanager,
    required BackupSettingsRepository settingsRepository,
    required ChangeTracker changeTracker,
    DateTime Function()? clock,
    bool? isAndroid,
    AppLogger logger = const DebugAppLogger(),
  })  : _workmanager = workmanager,
        _settingsRepository = settingsRepository,
        _changeTracker = changeTracker,
        _clock = clock ?? DateTime.now,
        _isAndroid = isAndroid ?? Platform.isAndroid,
        _logger = logger;

  /// Initializes WorkManager with [callbackDispatcher] on Android.
  Future<void> initialize() async {
    if (!_isAndroid || _initialized) {
      return;
    }
    await _workmanager.initialize(callbackDispatcher);
    _initialized = true;
  }

  /// Applies [settings] to Android WorkManager scheduling.
  ///
  /// Cancels scheduled tasks when [BackupSettings.frequency] is
  /// [BackupFrequency.off]; otherwise registers/updates a periodic task with
  /// network and battery-not-low constraints.
  Future<void> apply(BackupSettings settings) async {
    if (!_isAndroid) {
      return;
    }

    await initialize();

    if (settings.frequency == BackupFrequency.off) {
      await _workmanager.cancelByUniqueName(periodicUniqueName);
      await _workmanager.cancelByUniqueName(overdueUniqueName);
      _logger.debug('Cancelled scheduled Drive backup tasks.');
      return;
    }

    final interval = _intervalFor(settings.frequency)!;
    await _workmanager.registerPeriodicTask(
      periodicUniqueName,
      backupTaskName,
      frequency: interval,
      constraints: _constraintsFor(settings),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: defaultBackoffDelay,
    );
    _logger.debug(
      'Scheduled ${settings.frequency.name} Drive backup (wifiOnly=${settings.wifiOnly}).',
    );
  }

  /// Enqueues an immediate catch-up one-off backup if scheduling is enabled,
  /// local data is dirty, and `lastBackupAt` is older than the configured
  /// interval (or `null`).
  ///
  /// Returns `true` when an overdue one-off task was enqueued.
  Future<bool> runIfOverdue() async {
    if (!_isAndroid) {
      return false;
    }

    final settings = await _settingsRepository.load();
    final email = settings.googleAccountEmail;
    if (email == null || email.isEmpty) {
      return false;
    }

    final interval = _intervalFor(settings.frequency);
    if (interval == null) {
      return false;
    }

    if (!await _changeTracker.isDirty) {
      return false;
    }

    final lastBackupAt = settings.lastBackupAt;
    final isOverdue =
        lastBackupAt == null || _clock().difference(lastBackupAt) >= interval;
    if (!isOverdue) {
      return false;
    }

    await initialize();
    await _workmanager.registerOneOffTask(
      overdueUniqueName,
      backupTaskName,
      constraints: _constraintsFor(settings),
      existingWorkPolicy: ExistingWorkPolicy.keep,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: defaultBackoffDelay,
    );
    _logger.debug('Enqueued overdue Drive backup one-off task.');
    return true;
  }

  /// Enqueues an immediate forced backup one-off task on Android so manual
  /// "Back up now" continues running even if the app is closed from Recents.
  ///
  /// Returns `true` if queued with WorkManager, or `false` off Android.
  Future<bool> enqueueManualBackup() async {
    if (!_isAndroid) {
      return false;
    }

    await initialize();
    await _workmanager.registerOneOffTask(
      manualUniqueName,
      manualBackupTaskName,
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingWorkPolicy.keep,
      backoffPolicy: BackoffPolicy.exponential,
      backoffPolicyDelay: defaultBackoffDelay,
    );
    _logger.debug('Enqueued manual Drive backup one-off task.');
    return true;
  }

  Duration? _intervalFor(BackupFrequency frequency) {
    return switch (frequency) {
      BackupFrequency.off => null,
      BackupFrequency.daily => dailyInterval,
      BackupFrequency.weekly => weeklyInterval,
    };
  }

  Constraints _constraintsFor(BackupSettings settings) {
    return Constraints(
      networkType:
          settings.wifiOnly ? NetworkType.unmetered : NetworkType.connected,
      requiresBatteryNotLow: true,
    );
  }
}
