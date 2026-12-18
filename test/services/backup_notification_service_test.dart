import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/services/backup_notification_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAppLogger implements AppLogger {
  final List<String> errors = [];

  @override
  void debug(String message) {}

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {
    errors.add(message);
  }
}

class _RecordedNotification {
  final int id;
  final String? title;
  final String? body;
  final NotificationDetails? details;

  const _RecordedNotification({
    required this.id,
    this.title,
    this.body,
    this.details,
  });
}

class _FakeLocalNotificationsClient implements LocalNotificationsClient {
  int initCalls = 0;
  int permissionCalls = 0;
  final List<_RecordedNotification> shown = [];
  final List<int> canceledIds = [];
  Object? showError;

  @override
  Future<bool?> initialize(InitializationSettings settings) async {
    initCalls++;
    return true;
  }

  @override
  Future<bool?> requestAndroidPermission() async {
    permissionCalls++;
    return true;
  }

  @override
  Future<void> show(
    int id,
    String? title,
    String? body,
    NotificationDetails? details,
  ) async {
    if (showError != null) throw showError!;
    shown.add(
      _RecordedNotification(
        id: id,
        title: title,
        body: body,
        details: details,
      ),
    );
  }

  @override
  Future<void> cancel(int id) async {
    canceledIds.add(id);
  }
}

void main() {
  late _FakeLocalNotificationsClient client;
  late _FakeAppLogger logger;
  late LocalBackupNotificationService service;

  setUp(() {
    client = _FakeLocalNotificationsClient();
    logger = _FakeAppLogger();
    service = LocalBackupNotificationService(
      client: client,
      isAndroid: true,
      logger: logger,
    );
  });

  test('initializes once and shows determinate and indeterminate backup progress', () async {
    await service.showBackupProgress(completed: 0, total: 0);
    await service.showBackupProgress(completed: 2, total: 5);

    expect(client.initCalls, 1);
    expect(client.shown, hasLength(2));

    final first = client.shown[0];
    expect(first.id, LocalBackupNotificationService.backupNotificationId);
    expect(first.title, 'Backing up to Google Drive');
    expect(first.details?.android?.indeterminate, isTrue);
    expect(first.details?.android?.ongoing, isTrue);

    final second = client.shown[1];
    expect(second.body, 'Uploading photos (2/5)…');
    expect(second.details?.android?.indeterminate, isFalse);
    expect(second.details?.android?.maxProgress, 5);
    expect(second.details?.android?.progress, 2);
  });

  test('shows non-ongoing completion and failure notices for backup and restore', () async {
    await service.showBackupComplete(message: 'Uploaded 3 photo(s)');
    await service.showRestoreProgress(completed: 1, total: 4);
    await service.showRestoreComplete(message: 'Restored 4 photo(s)');
    await service.showRestoreFailed(message: 'Offline');

    expect(client.shown, hasLength(4));
    expect(client.shown[0].details?.android?.ongoing, isFalse);
    expect(client.shown[0].details?.android?.showProgress, isFalse);

    expect(
      client.shown[1].id,
      LocalBackupNotificationService.restoreNotificationId,
    );
    expect(client.shown[1].title, 'Restoring backup');
    expect(client.shown[1].details?.android?.progress, 1);
    expect(client.shown[1].details?.android?.maxProgress, 4);

    expect(client.shown[2].title, 'Restore complete');
    expect(client.shown[2].details?.android?.ongoing, isFalse);
    expect(client.shown[3].title, 'Restore paused');
    expect(client.shown[3].details?.android?.ongoing, isFalse);
  });

  test('requestPermissionIfNeeded delegates on Android and swallows show errors', () async {
    await service.requestPermissionIfNeeded();
    expect(client.permissionCalls, 1);

    client.showError = StateError('Channel unavailable');
    await service.showBackupFailed(message: 'Network error');
    expect(logger.errors, hasLength(1));
  });

  test('is a no-op off Android', () async {
    final iosService = LocalBackupNotificationService(
      client: client,
      isAndroid: false,
      logger: logger,
    );

    await iosService.requestPermissionIfNeeded();
    await iosService.showBackupProgress(completed: 1, total: 2);
    await iosService.cancelRestore();

    expect(client.initCalls, 0);
    expect(client.shown, isEmpty);
  });
}
