import 'dart:async';
import 'dart:io';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../core/utils/app_logger.dart';

/// Displays local status-bar progress and completion notifications for
/// Google Drive backup and restore operations.
abstract interface class BackupNotificationService {
  /// Requests OS notification permission when supported and in an active UI.
  Future<void> requestPermissionIfNeeded();

  /// Shows or updates an ongoing backup progress notification.
  Future<void> showBackupProgress({
    required int completed,
    required int total,
    String? subtitle,
  });

  /// Replaces the backup notification with a completion notice.
  Future<void> showBackupComplete({required String message});

  /// Replaces the backup notification with a non-ongoing failure notice.
  Future<void> showBackupFailed({required String message});

  /// Shows or updates an ongoing restore progress notification.
  Future<void> showRestoreProgress({
    required int completed,
    required int total,
    String? subtitle,
  });

  /// Replaces the restore notification with a completion notice.
  Future<void> showRestoreComplete({required String message});

  /// Replaces the restore notification with a non-ongoing paused/failure notice.
  Future<void> showRestoreFailed({required String message});

  /// Dismisses any active restore notification.
  Future<void> cancelRestore();
}

/// Thin wrapper over [FlutterLocalNotificationsPlugin] for dependency injection
/// and fake-based unit testing.
abstract interface class LocalNotificationsClient {
  /// Initializes the underlying plugin with [settings].
  Future<bool?> initialize(InitializationSettings settings);

  /// Requests Android 13+ notification runtime permission.
  Future<bool?> requestAndroidPermission();

  /// Displays or updates notification [id].
  Future<void> show(
    int id,
    String? title,
    String? body,
    NotificationDetails? details,
  );

  /// Cancels notification [id].
  Future<void> cancel(int id);
}

/// Default [LocalNotificationsClient] backed by `flutter_local_notifications`.
class PluginLocalNotificationsClient implements LocalNotificationsClient {
  final FlutterLocalNotificationsPlugin _plugin;

  /// Creates a [PluginLocalNotificationsClient].
  PluginLocalNotificationsClient({FlutterLocalNotificationsPlugin? plugin})
      : _plugin = plugin ?? FlutterLocalNotificationsPlugin();

  @override
  Future<bool?> initialize(InitializationSettings settings) {
    return _plugin.initialize(settings);
  }

  @override
  Future<bool?> requestAndroidPermission() {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    return android?.requestNotificationsPermission() ??
        Future<bool?>.value(true);
  }

  @override
  Future<void> show(
    int id,
    String? title,
    String? body,
    NotificationDetails? details,
  ) {
    return _plugin.show(id, title, body, details);
  }

  @override
  Future<void> cancel(int id) => _plugin.cancel(id);
}

/// Default [BackupNotificationService] displaying silent progress notifications
/// while syncing and dismissible completion/failure notifications afterward.
class LocalBackupNotificationService implements BackupNotificationService {
  /// Stable notification ID for Google Drive upload/backup runs.
  static const int backupNotificationId = 1001;

  /// Stable notification ID for Google Drive restore runs.
  static const int restoreNotificationId = 1002;

  /// Channel ID for silent ongoing progress notifications.
  static const String progressChannelId = 'atelier_backup_progress';

  /// Channel name for silent ongoing progress notifications.
  static const String progressChannelName = 'Backup & Restore Progress';

  /// Channel ID for completion and error notifications.
  static const String statusChannelId = 'atelier_backup_status';

  /// Channel name for completion and error notifications.
  static const String statusChannelName = 'Backup & Restore Status';

  final LocalNotificationsClient _client;
  final bool _isAndroid;
  final AppLogger _logger;

  Future<void>? _initFuture;

  /// Creates a [LocalBackupNotificationService].
  LocalBackupNotificationService({
    LocalNotificationsClient? client,
    bool? isAndroid,
    AppLogger logger = const DebugAppLogger(),
  })  : _client = client ?? PluginLocalNotificationsClient(),
        _isAndroid = isAndroid ?? Platform.isAndroid,
        _logger = logger;

  @override
  Future<void> requestPermissionIfNeeded() async {
    if (!_isAndroid) return;
    try {
      await _ensureInitialized();
      await _client.requestAndroidPermission();
    } catch (error, stackTrace) {
      _logger.error('Failed to request notification permission', error, stackTrace);
    }
  }

  @override
  Future<void> showBackupProgress({
    required int completed,
    required int total,
    String? subtitle,
  }) {
    final body = subtitle ??
        (total > 0
            ? 'Uploading photos ($completed/$total)…'
            : 'Preparing backup…');
    return _showProgress(
      id: backupNotificationId,
      title: 'Backing up to Google Drive',
      body: body,
      completed: completed,
      total: total,
    );
  }

  @override
  Future<void> showBackupComplete({required String message}) {
    return _showStatus(
      id: backupNotificationId,
      title: 'Backup complete',
      body: message,
    );
  }

  @override
  Future<void> showBackupFailed({required String message}) {
    return _showStatus(
      id: backupNotificationId,
      title: 'Backup paused',
      body: message,
    );
  }

  @override
  Future<void> showRestoreProgress({
    required int completed,
    required int total,
    String? subtitle,
  }) {
    final body = subtitle ??
        (total > 0
            ? 'Downloading photos ($completed/$total)…'
            : 'Preparing photos…');
    return _showProgress(
      id: restoreNotificationId,
      title: 'Restoring backup',
      body: body,
      completed: completed,
      total: total,
    );
  }

  @override
  Future<void> showRestoreComplete({required String message}) {
    return _showStatus(
      id: restoreNotificationId,
      title: 'Restore complete',
      body: message,
    );
  }

  @override
  Future<void> showRestoreFailed({required String message}) {
    return _showStatus(
      id: restoreNotificationId,
      title: 'Restore paused',
      body: message,
    );
  }

  @override
  Future<void> cancelRestore() async {
    if (!_isAndroid) return;
    try {
      await _ensureInitialized();
      await _client.cancel(restoreNotificationId);
    } catch (error, stackTrace) {
      _logger.error('Failed to cancel restore notification', error, stackTrace);
    }
  }

  Future<void> _showProgress({
    required int id,
    required String title,
    required String body,
    required int completed,
    required int total,
  }) async {
    if (!_isAndroid) return;
    try {
      await _ensureInitialized();
      final indeterminate = total <= 0;
      final clampedProgress = indeterminate ? 0 : completed.clamp(0, total);
      final details = NotificationDetails(
        android: AndroidNotificationDetails(
          progressChannelId,
          progressChannelName,
          channelDescription:
              'Shows live progress while backing up or restoring data.',
          importance: Importance.low,
          priority: Priority.low,
          onlyAlertOnce: true,
          ongoing: true,
          autoCancel: false,
          silent: true,
          showProgress: true,
          maxProgress: indeterminate ? 0 : total,
          progress: clampedProgress,
          indeterminate: indeterminate,
        ),
      );
      await _client.show(id, title, body, details);
    } catch (error, stackTrace) {
      _logger.error('Failed to show progress notification', error, stackTrace);
    }
  }

  Future<void> _showStatus({
    required int id,
    required String title,
    required String body,
  }) async {
    if (!_isAndroid) return;
    try {
      await _ensureInitialized();
      const details = NotificationDetails(
        android: AndroidNotificationDetails(
          statusChannelId,
          statusChannelName,
          channelDescription:
              'Notifies when a Google Drive backup or restore finishes.',
          importance: Importance.defaultImportance,
          priority: Priority.defaultPriority,
          onlyAlertOnce: true,
          ongoing: false,
          autoCancel: true,
          showProgress: false,
        ),
      );
      await _client.show(id, title, body, details);
    } catch (error, stackTrace) {
      _logger.error('Failed to show status notification', error, stackTrace);
    }
  }

  Future<void> _ensureInitialized() async {
    final existing = _initFuture;
    if (existing != null) {
      return existing;
    }
    const initSettings = InitializationSettings(
      android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      iOS: DarwinInitializationSettings(
        requestAlertPermission: false,
        requestBadgePermission: false,
        requestSoundPermission: false,
      ),
    );
    final future = _client.initialize(initSettings);
    _initFuture = future;
    try {
      await future;
    } catch (_) {
      _initFuture = null;
      rethrow;
    }
  }
}
