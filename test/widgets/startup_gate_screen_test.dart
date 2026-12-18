import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:atelier/bloc/background_restore_cubit.dart';
import 'package:atelier/bloc/customer_bloc.dart';
import 'package:atelier/bloc/customer_state.dart';
import 'package:atelier/bloc/onboarding_cubit.dart';
import 'package:atelier/bloc/onboarding_state.dart';
import 'package:atelier/core/theme/atelier_theme.dart';
import 'package:atelier/core/utils/app_logger.dart';
import 'package:atelier/database/database_helper.dart';
import 'package:atelier/models/backup_settings.dart';
import 'package:atelier/models/backup_snapshot.dart';
import 'package:atelier/models/restore_types.dart';
import 'package:atelier/screens/home_screen.dart';
import 'package:atelier/screens/settings_screen.dart';
import 'package:atelier/services/app_version_service.dart';
import 'package:atelier/services/backup_engine.dart';
import 'package:atelier/services/backup_failures.dart';
import 'package:atelier/services/backup_scheduler.dart';
import 'package:atelier/services/backup_settings_repository.dart';
import 'package:atelier/services/backup_snapshot_serializer.dart';
import 'package:atelier/services/backup_storage.dart';
import 'package:atelier/services/change_tracker.dart';
import 'package:atelier/services/google_auth_service.dart';
import 'package:atelier/services/onboarding_status_repository.dart';
import 'package:atelier/services/restore_engine.dart';
import 'package:atelier/screens/startup_gate_screen.dart';
import 'package:atelier/bloc/backup_cubit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:workmanager/workmanager.dart';

class _FakeAppLogger implements AppLogger {
  @override
  void debug(String message) {}

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {}
}

class _InMemoryOnboardingStatus implements OnboardingStatusRepository {
  bool completed = false;
  bool pendingPhotoRestore = false;

  @override
  Future<bool> isCompleted() async => completed;

  @override
  Future<void> markCompleted() async => completed = true;

  @override
  Future<bool> hasPendingPhotoRestore() async => pendingPhotoRestore;

  @override
  Future<void> setPendingPhotoRestore(bool pending) async {
    pendingPhotoRestore = pending;
  }
}

class _InMemorySettingsRepo implements BackupSettingsRepository {
  BackupSettings _settings = const BackupSettings();
  final StreamController<BackupSettings> _controller =
      StreamController<BackupSettings>.broadcast();

  @override
  Future<BackupSettings> load() async => _settings;

  @override
  Future<void> save(BackupSettings settings) async => _settings = settings;

  @override
  Stream<BackupSettings> watch() => _controller.stream;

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

class _FakeAuthService implements DriveAuthService {
  @override
  Future<GoogleAuthUser> signIn() async =>
      const GoogleAuthUser(id: '1', email: 'tailor@example.com');

  @override
  Future<void> signOut() async {}
}

class _FakeDatabase implements RestoreDatabaseAccess {
  final List<Map<String, dynamic>> customers = [];
  final List<Map<String, dynamic>> images = [];

  @override
  Future<bool> isDatabaseEmpty() async =>
      customers.isEmpty && images.isEmpty;

  @override
  Future<List<Map<String, dynamic>>> getAllCustomers() async => customers;

  @override
  Future<List<Map<String, dynamic>>> getCustomerImages(int customerId) async =>
      images.where((i) => i['customer_id'] == customerId).toList();

  @override
  Future<T> transaction<T>(
    Future<T> Function(RestoreTransactionExecutor txn) action,
  ) async =>
      action(_FakeTxn(customers, images));
}

class _FakeTxn implements RestoreTransactionExecutor {
  final List<Map<String, dynamic>> customers;
  final List<Map<String, dynamic>> images;

  _FakeTxn(this.customers, this.images);

  @override
  Future<int> insertCustomer(Map<String, dynamic> row) async {
    customers.add(Map<String, dynamic>.from(row));
    return row['id'] as int;
  }

  @override
  Future<int> insertImage(Map<String, dynamic> row) async {
    images.add(Map<String, dynamic>.from(row));
    return images.length;
  }
}

class _FakeStorage implements BackupStorage {
  final Map<String, Uint8List> files = {};

  @override
  Future<void> upload(String name, Stream<List<int>> stream, int length) async {}

  @override
  Future<Stream<List<int>>> download(String name) async {
    final bytes = files[name];
    if (bytes == null) throw BackupFileNotFoundException(name);
    return Stream<List<int>>.value(bytes);
  }

  @override
  Future<List<String>> list() async => files.keys.toList();

  @override
  Future<void> delete(String name) async {}

  @override
  Future<bool> exists(String name) async => files.containsKey(name);
}

void main() {
  late Directory tempDir;
  late _InMemorySettingsRepo settingsRepo;
  late _FakeStorage storage;
  late _FakeDatabase database;
  late RestoreEngine restoreEngine;
  late OnboardingCubit cubit;

  const serializer = BackupSnapshotSerializer();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('startup_gate_test_');
    settingsRepo = _InMemorySettingsRepo();
    storage = _FakeStorage();
    database = _FakeDatabase();
    restoreEngine = RestoreEngine(
      storage: storage,
      serializer: serializer,
      database: database,
      documentsDirectoryProvider: () async => tempDir,
      logger: _FakeAppLogger(),
    );

    cubit = OnboardingCubit(
      database: database,
      onboardingStatus: _InMemoryOnboardingStatus(),
      authService: _FakeAuthService(),
      restoreEngine: restoreEngine,
      settingsRepository: settingsRepo,
      scheduler: BackupScheduler(
        workmanager: _FakeWorkmanager(),
        settingsRepository: settingsRepo,
        changeTracker: _FakeChangeTracker(),
        isAndroid: false,
        logger: _FakeAppLogger(),
      ),
      logger: _FakeAppLogger(),
    );
  });

  tearDown(() async {
    await cubit.close();
    await restoreEngine.dispose();
    await settingsRepo.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets('shows Sign in with Google on fresh launch and displays found backup summary', (tester) async {
    final snapshot = BackupSnapshot(
      version: 1,
      exportedAt: DateTime(2026, 12, 14, 15, 0),
      customers: [
        BackupCustomerRecord(
          id: 1,
          name: 'Asha',
          mobileNumber: '9999999999',
          createdAt: '2026-12-01T10:00:00.000',
          images: const [],
        ),
      ],
    );
    storage.files[BackupEngine.snapshotFileName] =
        Uint8List.fromList(gzip.encode(serializer.toJsonBytes(snapshot)));

    await cubit.checkStartup();
    await tester.pumpWidget(
      MaterialApp(
        theme: AtelierTheme.darkTheme(),
        home: StartupGateScreen(onboardingCubit: cubit),
      ),
    );
    await tester.pump();

    expect(find.text('Welcome to Atelier'), findsOneWidget);
    expect(find.text('Sign in with Google'), findsOneWidget);
    expect(find.text('Skip & start fresh'), findsOneWidget);

    await tester.tap(find.text('Sign in with Google'));
    await tester.pumpAndSettle();

    expect(find.text('Backup Found'), findsOneWidget);
    expect(find.text('Clients: 1  •  Photos: 0'), findsOneWidget);
    expect(find.text('Restore Backup'), findsOneWidget);
    expect(cubit.state.status, OnboardingStatus.backupFound);
  });

  testWidgets('HomeScreen empty state uses offline asset image and updated description', (tester) async {
    final customerBloc = _StubCustomerBloc();
    addTearDown(customerBloc.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: AtelierTheme.darkTheme(),
        home: BlocProvider<CustomerBloc>.value(
          value: customerBloc,
          child: const HomeScreen(),
        ),
      ),
    );
    await tester.pump();

    final image = tester.widget<Image>(find.byType(Image));
    expect(
      (image.image as AssetImage).assetName,
      'assets/images/empty_atelier.png',
    );
    expect(
      find.text(
        'Add your first client to record measurements and reference photos—stored offline on your device and ready to back up to Google Drive.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('HomeScreen shows Restoring backup banner above search bar and auto-hides on completion', (tester) async {
    final customerBloc = _StubCustomerBloc();
    addTearDown(customerBloc.close);

    final gate = Completer<ImageDownloadResult>();
    final onboardingStatus = _InMemoryOnboardingStatus()..pendingPhotoRestore = true;
    final fakeRestoreEngine = _FakeRestoreEngine(downloadGate: gate);
    addTearDown(fakeRestoreEngine.dispose);

    final bgCubit = BackgroundRestoreCubit(
      restoreEngine: fakeRestoreEngine,
      onboardingStatus: onboardingStatus,
      logger: _FakeAppLogger(),
    );
    addTearDown(bgCubit.close);

    await tester.pumpWidget(
      MaterialApp(
        theme: AtelierTheme.darkTheme(),
        home: MultiBlocProvider(
          providers: [
            BlocProvider<CustomerBloc>.value(value: customerBloc),
            BlocProvider<BackgroundRestoreCubit>.value(value: bgCubit),
          ],
          child: const HomeScreen(),
        ),
      ),
    );

    unawaited(bgCubit.resumeIfPending());
    await tester.pump();
    fakeRestoreEngine.emitProgress(
      const RestoreImageProgress(completedImages: 1, totalImages: 2),
    );
    await tester.pump();

    expect(find.text('Restoring backup'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    final bannerTop = tester.getTopLeft(find.text('Restoring backup')).dy;
    final searchTop = tester.getTopLeft(find.byType(TextField)).dy;
    expect(bannerTop, lessThan(searchTop));

    gate.complete(const ImageDownloadResult(downloadedCount: 2, skippedCount: 0));
    await tester.pump();
    await tester.pump();

    expect(find.text('Restoring backup'), findsNothing);
    expect(onboardingStatus.pendingPhotoRestore, isFalse);
  });

  testWidgets('SettingsScreen hides DATA MANAGEMENT and shows updated About description', (tester) async {
    final backupEngine = BackupEngine(
      storage: storage,
      serializer: serializer,
      database: _FakeBackupDb(),
      changeTracker: _FakeChangeTracker(),
      settingsRepository: settingsRepo,
      documentsDirectoryProvider: () async => tempDir,
      logger: _FakeAppLogger(),
    );
    final backupCubit = BackupCubit(
      settingsRepository: settingsRepo,
      scheduler: BackupScheduler(
        workmanager: _FakeWorkmanager(),
        settingsRepository: settingsRepo,
        changeTracker: _FakeChangeTracker(),
        isAndroid: false,
        logger: _FakeAppLogger(),
      ),
      engine: backupEngine,
      authService: _FakeAuthService(),
      logger: _FakeAppLogger(),
    );
    addTearDown(() async {
      await backupCubit.close();
      await backupEngine.dispose();
    });

    final fakeSqfliteDb = _StubSqfliteDatabase();
    final dbHelper = DatabaseHelper.withDependencies(
      databaseProvider: () async => fakeSqfliteDb,
      changeTracker: _FakeChangeTracker(),
    );

    await backupCubit.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: AtelierTheme.darkTheme(),
        home: SettingsScreen(
          backupCubit: backupCubit,
          databaseHelper: dbHelper,
          appVersionService: _FakeAppVersionService('2.5.0'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('DATA MANAGEMENT'), findsNothing);
    expect(find.text('Export Backup'), findsNothing);
    expect(find.text('GOOGLE DRIVE BACKUP'), findsOneWidget);
    expect(find.text('2.5.0'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('About Atelier'), 200);
    await tester.tap(find.text('About Atelier'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(
      find.textContaining('private Google Drive app folder'),
      findsOneWidget,
    );
    expect(find.text('Version 2.5.0'), findsOneWidget);
  });
}

class _FakeAppVersionService implements AppVersionService {
  final String version;

  _FakeAppVersionService(this.version);

  @override
  Future<String> getVersion() async => version;
}

class _FakeRestoreEngine implements RestoreEngine {
  final Completer<ImageDownloadResult> downloadGate;
  final StreamController<RestoreImageProgress> _controller =
      StreamController<RestoreImageProgress>.broadcast();

  _FakeRestoreEngine({required this.downloadGate});

  void emitProgress(RestoreImageProgress progress) => _controller.add(progress);

  @override
  Stream<RestoreImageProgress> get imageProgress => _controller.stream;

  @override
  Future<RemoteBackupMetadata?> findBackup() async => null;

  @override
  Future<RestoreDbResult> restore() => throw UnimplementedError();

  @override
  Future<ImageDownloadResult> downloadImages({
    int maxConcurrency = RestoreEngine.defaultDownloadConcurrency,
  }) =>
      downloadGate.future;

  @override
  Future<void> dispose() => _controller.close();
}

class _StubCustomerBloc extends Cubit<CustomerState> implements CustomerBloc {
  _StubCustomerBloc()
      : super(CustomerLoaded(customers: const [], totalCount: 0, hasMore: false));

  @override
  void add(dynamic event) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeBackupDb implements BackupDatabaseAccess {
  @override
  Future<List<Map<String, dynamic>>> getAllCustomers() async => const [];

  @override
  Future<List<Map<String, dynamic>>> getCustomerImages(int customerId) async =>
      const [];
}

class _StubSqfliteDatabase implements Database {
  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
