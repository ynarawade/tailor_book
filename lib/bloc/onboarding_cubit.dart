import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/utils/app_logger.dart';
import '../services/backup_failures.dart';
import '../services/backup_notification_service.dart';
import '../services/backup_scheduler.dart';
import '../services/backup_settings_repository.dart';
import '../services/google_auth_service.dart';
import '../services/onboarding_status_repository.dart';
import '../services/restore_engine.dart';
import 'onboarding_state.dart';

/// Coordinates initial app startup: checks whether the local DB is empty,
/// offers Google Sign-In + Drive backup discovery/restore, and schedules
/// overdue backups when entering the app normally.
class OnboardingCubit extends Cubit<OnboardingState> {
  final RestoreDatabaseAccess _database;
  final OnboardingStatusRepository _onboardingStatus;
  final DriveAuthService _authService;
  final RestoreEngine _restoreEngine;
  final BackupSettingsRepository _settingsRepository;
  final BackupScheduler _scheduler;
  final BackupNotificationService? _notificationService;
  final AppLogger _logger;
  final Future<void> Function()? _onClose;

  /// Creates an [OnboardingCubit].
  OnboardingCubit({
    required RestoreDatabaseAccess database,
    required OnboardingStatusRepository onboardingStatus,
    required DriveAuthService authService,
    required RestoreEngine restoreEngine,
    required BackupSettingsRepository settingsRepository,
    required BackupScheduler scheduler,
    BackupNotificationService? notificationService,
    AppLogger logger = const DebugAppLogger(),
    Future<void> Function()? onClose,
  })  : _database = database,
        _onboardingStatus = onboardingStatus,
        _authService = authService,
        _restoreEngine = restoreEngine,
        _settingsRepository = settingsRepository,
        _scheduler = scheduler,
        _notificationService = notificationService,
        _logger = logger,
        _onClose = onClose,
        super(const OnboardingState());

  /// Evaluates startup routing: goes straight to home if data exists or
  /// onboarding was already completed; otherwise prompts for Google Sign-In.
  Future<void> checkStartup() async {
    try {
      final isEmpty = await _database.isDatabaseEmpty();
      final completed = await _onboardingStatus.isCompleted();

      if (!isEmpty || completed) {
        await _runOverdueSafely();
        if (!isClosed) {
          emit(const OnboardingState(status: OnboardingStatus.readyForHome));
        }
        return;
      }

      if (!isClosed) {
        emit(const OnboardingState(status: OnboardingStatus.promptSignIn));
      }
    } catch (error, stackTrace) {
      _logger.error('Failed startup check; falling back to home', error, stackTrace);
      if (!isClosed) {
        emit(const OnboardingState(status: OnboardingStatus.readyForHome));
      }
    }
  }

  /// Interactively signs in with Google and checks Drive `appDataFolder` for
  /// an existing backup snapshot.
  Future<void> signInAndCheckBackup() async {
    emit(
      state.copyWith(
        status: OnboardingStatus.checkingBackup,
        statusMessage: 'Checking Google Drive for an existing backup…',
        clearError: true,
      ),
    );

    try {
      final user = await _authService.signIn();
      final current = await _settingsRepository.load();
      final updated = current.copyWith(
        googleAccountEmail: user.email,
        googleAccountPhotoUrl: user.photoUrl,
        lastError: null,
      );
      await _settingsRepository.save(updated);
      await _scheduler.apply(updated);

      final metadata = await _restoreEngine.findBackup();
      if (isClosed) return;

      if (metadata != null) {
        emit(
          state.copyWith(
            status: OnboardingStatus.backupFound,
            googleEmail: user.email,
            backupMetadata: metadata,
            clearError: true,
          ),
        );
      } else {
        await _onboardingStatus.markCompleted();
        if (!isClosed) {
          emit(
            state.copyWith(
              status: OnboardingStatus.noBackupFound,
              googleEmail: user.email,
              clearError: true,
            ),
          );
        }
      }
    } on BackupFailure catch (error) {
      if (!isClosed) {
        emit(
          state.copyWith(
            status: OnboardingStatus.promptSignIn,
            errorMessage: error.message,
          ),
        );
      }
    } catch (error, stackTrace) {
      _logger.error('Unexpected error during startup sign-in', error, stackTrace);
      if (!isClosed) {
        emit(
          state.copyWith(
            status: OnboardingStatus.promptSignIn,
            errorMessage: 'Could not sign in with Google. Please try again.',
          ),
        );
      }
    }
  }

  /// Restores database rows immediately so the user enters `HomeScreen`
  /// quickly while missing photos download in the background.
  Future<void> restoreBackup() async {
    emit(
      state.copyWith(
        status: OnboardingStatus.restoring,
        statusMessage: 'Restoring client records…',
        clearError: true,
        clearImageProgress: true,
      ),
    );

    await _notificationService?.requestPermissionIfNeeded();

    try {
      final result = await _restoreEngine.restore();
      await _onboardingStatus.markCompleted();
      await _onboardingStatus.setPendingPhotoRestore(result.imageCount > 0);
      if (!isClosed) {
        emit(
          state.copyWith(
            status: OnboardingStatus.restoreCompleted,
            clearError: true,
            clearImageProgress: true,
          ),
        );
      }
    } on BackupFailure catch (error) {
      if (!isClosed) {
        emit(
          state.copyWith(
            status: OnboardingStatus.backupFound,
            errorMessage: error.message,
          ),
        );
      }
    } catch (error, stackTrace) {
      _logger.error('Failed to restore database snapshot', error, stackTrace);
      if (!isClosed) {
        emit(
          state.copyWith(
            status: OnboardingStatus.backupFound,
            errorMessage: 'Failed to restore backup. Please try again.',
          ),
        );
      }
    }
  }

  /// Skips Google Sign-In / restore and enters the main app offline.
  Future<void> skip() async {
    await _onboardingStatus.markCompleted();
    await _onboardingStatus.setPendingPhotoRestore(false);
    if (!isClosed) {
      emit(
        state.copyWith(
          status: OnboardingStatus.readyForHome,
          clearError: true,
        ),
      );
    }
  }

  Future<void> _runOverdueSafely() async {
    try {
      await _scheduler.runIfOverdue();
    } catch (error, stackTrace) {
      _logger.error('Failed overdue backup check', error, stackTrace);
    }
  }

  @override
  Future<void> close() async {
    await _onClose?.call();
    return super.close();
  }
}
