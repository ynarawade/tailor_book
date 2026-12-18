import 'dart:async';

import 'package:atelier/bloc/backup_cubit.dart';
import 'package:atelier/core/theme/atelier_theme.dart';
import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/models/backup_engine_types.dart';
import 'package:atelier/models/backup_settings.dart';
import 'package:atelier/services/backup_engine.dart';
import 'package:atelier/services/backup_scheduler.dart';
import 'package:atelier/services/backup_settings_repository.dart';
import 'package:atelier/services/change_tracker.dart';
import 'package:atelier/services/google_auth_service.dart';
import 'package:atelier/widgets/drive_backup_section.dart';
import 'package:atelier/widgets/tb_avatar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:workmanager/workmanager.dart';

class _FakeAppLogger implements AppLogger {
  @override
  void debug(String message) {}

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {}
}

class _InMemorySettingsRepo implements BackupSettingsRepository {
  BackupSettings _settings = const BackupSettings();
  final StreamController<BackupSettings> _controller =
      StreamController<BackupSettings>.broadcast();

  @override
  Future<BackupSettings> load() async => _settings;

  @override
  Future<void> save(BackupSettings settings) async {
    _settings = settings;
    if (!_controller.isClosed) _controller.add(settings);
  }

  @override
  Stream<BackupSettings> watch() {
    late StreamController<BackupSettings> subController;
    StreamSubscription<BackupSettings>? innerSub;

    subController = StreamController<BackupSettings>(
      onListen: () {
        var sawUpdate = false;
        innerSub = _controller.stream.listen((settings) {
          sawUpdate = true;
          if (!subController.isClosed) subController.add(settings);
        });
        scheduleMicrotask(() {
          if (!sawUpdate && !subController.isClosed) {
            subController.add(_settings);
          }
        });
      },
      onCancel: () async {
        await innerSub?.cancel();
        await subController.close();
      },
    );

    return subController.stream;
  }

  Future<void> dispose() => _controller.close();
}

class _FakeChangeTracker implements ChangeTracker {
  @override
  Future<bool> get isDirty async => false;

  @override
  Future<void> markDirty() async {}

  @override
  Future<void> clearDirty() async {}
}

class _FakeWorkmanager implements WorkmanagerClient {
  @override
  Future<void> initialize(
    Function callbackDispatcher, {
    bool isInDebugMode = false,
  }) async {}

  @override
  Future<void> registerPeriodicTask(
    String uniqueName,
    String taskName, {
    Duration? frequency,
    Constraints? constraints,
    ExistingPeriodicWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
  }) async {}

  @override
  Future<void> registerOneOffTask(
    String uniqueName,
    String taskName, {
    Constraints? constraints,
    ExistingWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
  }) async {}

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {}
}

class _FakeDriveAuthService implements DriveAuthService {
  GoogleAuthUser userToReturn = const GoogleAuthUser(
    id: '1',
    email: 'tailor@example.com',
  );
  Future<void> Function()? onSignOut;

  @override
  Future<GoogleAuthUser> signIn() async => userToReturn;

  @override
  Future<void> signOut() => onSignOut?.call() ?? Future<void>.value();
}

class _FakeBackupEngine implements BackupEngine {
  final StreamController<BackupProgress> _progress =
      StreamController<BackupProgress>.broadcast();
  Future<BackupOutcome> Function()? onRun;

  @override
  Stream<BackupProgress> get progress => _progress.stream;

  void emit(BackupProgress p) => _progress.add(p);

  @override
  Future<BackupOutcome> run({bool force = false}) => onRun!();

  @override
  Future<void> dispose() => _progress.close();
}

void main() {
  late _InMemorySettingsRepo settingsRepo;
  late _FakeBackupEngine engine;
  late _FakeDriveAuthService authService;
  late BackupCubit cubit;

  setUp(() {
    settingsRepo = _InMemorySettingsRepo();
    engine = _FakeBackupEngine();
    authService = _FakeDriveAuthService();
    cubit = BackupCubit(
      settingsRepository: settingsRepo,
      scheduler: BackupScheduler(
        workmanager: _FakeWorkmanager(),
        settingsRepository: settingsRepo,
        changeTracker: _FakeChangeTracker(),
        isAndroid: false,
        logger: _FakeAppLogger(),
      ),
      engine: engine,
      authService: authService,
      logger: _FakeAppLogger(),
    );
  });

  tearDown(() async {
    await cubit.close();
    await engine.dispose();
    await settingsRepo.dispose();
  });

  Widget buildSubject() {
    return MaterialApp(
      theme: AtelierTheme.darkTheme(),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: BlocProvider<BackupCubit>.value(
            value: cubit,
            child: const DriveBackupSection(),
          ),
        ),
      ),
    );
  }

  testWidgets('renders signed-out controls and allows signing in and toggling schedule', (tester) async {
    await cubit.initialize();
    await tester.pumpWidget(buildSubject());
    await tester.pump();

    expect(find.text('GOOGLE DRIVE BACKUP'), findsOneWidget);
    expect(find.text('Not signed in'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    expect(find.text('Off'), findsOneWidget);
    expect(find.text('Daily'), findsOneWidget);
    expect(find.text('Weekly'), findsOneWidget);
    expect(find.text('Wi-Fi only'), findsOneWidget);
    expect(find.text('Last backup: Never'), findsOneWidget);
    expect(find.text('Back up now'), findsOneWidget);

    await tester.tap(find.text('Sign in'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.text('tailor@example.com'), findsOneWidget);
    expect(find.text('Sign out'), findsOneWidget);

    await tester.tap(find.text('Daily'));
    await tester.pump();
    expect(cubit.state.settings.frequency, BackupFrequency.daily);

    await tester.tap(find.byType(Switch));
    await tester.pump();
    expect(cubit.state.settings.wifiOnly, isFalse);
  });

  testWidgets('shows progress while backing up and Sign in again banner on AuthRequired', (tester) async {
    await cubit.initialize();
    final completer = Completer<BackupOutcome>();
    engine.onRun = () => completer.future;

    await tester.pumpWidget(buildSubject());
    await tester.pump();

    await tester.tap(find.text('Back up now'));
    await tester.pump();

    engine.emit(
      const BackupProgress(
        stage: BackupStage.uploadingImages,
        completedItems: 1,
        totalItems: 3,
      ),
    );
    await tester.pump();

    expect(find.text('Backing up…'), findsOneWidget);
    expect(find.text('Uploading photos (1/3)…'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    completer.complete(const BackupAuthRequired('Token expired'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(find.text('Sign in again'), findsOneWidget);
    expect(find.text('Drive authorization needed'), findsOneWidget);

    await tester.tap(find.text('Sign in again'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(find.text('Sign in again'), findsNothing);
    expect(find.text('tailor@example.com'), findsOneWidget);
  });

  testWidgets('renders real Google avatar when photoUrl is set and white button text', (tester) async {
    await settingsRepo.save(
      const BackupSettings(
        frequency: BackupFrequency.daily,
        googleAccountEmail: 'tailor@example.com',
        googleAccountPhotoUrl: 'https://example.com/avatar.png',
      ),
    );
    await cubit.initialize();
    await tester.pumpWidget(buildSubject());
    await tester.pump();

    final avatarFinder = find.byType(Image);
    expect(avatarFinder, findsOneWidget);
    final imageWidget = tester.widget<Image>(avatarFinder);
    expect(
      (imageWidget.image as NetworkImage).url,
      'https://example.com/avatar.png',
    );

    final backupNowText = tester.widget<Text>(find.text('Back up now'));
    expect(backupNowText.style?.color, Colors.white);

    final segmented = tester.widget<SegmentedButton<BackupFrequency>>(
      find.byType(SegmentedButton<BackupFrequency>),
    );
    final selectedForeground = segmented.style?.foregroundColor?.resolve(
      {WidgetState.selected},
    );
    expect(selectedForeground, Colors.white);
  });

  testWidgets('falls back to TbAvatar when signed in without photoUrl', (tester) async {
    await settingsRepo.save(
      const BackupSettings(
        googleAccountEmail: 'tailor@example.com',
      ),
    );
    await cubit.initialize();
    await tester.pumpWidget(buildSubject());
    await tester.pump();

    expect(find.byType(TbAvatar), findsOneWidget);
    final signInCheck = await settingsRepo.load();
    expect(signInCheck.googleAccountPhotoUrl, isNull);
  });

  testWidgets('shows loading dialog while signing out and closes it when done', (tester) async {
    await settingsRepo.save(
      const BackupSettings(googleAccountEmail: 'tailor@example.com'),
    );
    final signOutCompleter = Completer<void>();
    authService.onSignOut = () => signOutCompleter.future;

    await cubit.initialize();
    await tester.pumpWidget(buildSubject());
    await tester.pump();

    await tester.tap(find.text('Sign out'));
    await tester.pump();

    expect(find.text('Signing out…'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);

    signOutCompleter.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();

    expect(find.text('Signing out…'), findsNothing);
    expect(find.text('Not signed in'), findsOneWidget);
  });
}
