import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/utils/app_logger.dart';
import '../models/backup_engine_types.dart';
import '../models/backup_settings.dart';
import '../services/backup_engine.dart';
import '../services/backup_failures.dart';
import '../services/backup_notification_service.dart';
import '../services/backup_scheduler.dart';
import '../services/backup_settings_repository.dart';
import '../services/google_auth_service.dart';
import 'backup_state.dart';

/// Holds Google Drive backup UI state and coordinates [BackupSettingsRepository],
/// [BackupScheduler], [BackupEngine], and [DriveAuthService].
class BackupCubit extends Cubit<BackupState> {
  final BackupSettingsRepository _settingsRepository;
  final BackupScheduler _scheduler;
  final BackupEngine _engine;
  final DriveAuthService _authService;
  final BackupNotificationService? _notificationService;
  final AppLogger _logger;
  final Future<void> Function()? _onClose;

  StreamSubscription<BackupSettings>? _settingsSubscription;
  StreamSubscription<BackupProgress>? _progressSubscription;
  int _feedbackSequence = 0;

  /// Creates a [BackupCubit].
  BackupCubit({
    required BackupSettingsRepository settingsRepository,
    required BackupScheduler scheduler,
    required BackupEngine engine,
    required DriveAuthService authService,
    BackupNotificationService? notificationService,
    AppLogger logger = const DebugAppLogger(),
    Future<void> Function()? onClose,
  })  : _settingsRepository = settingsRepository,
        _scheduler = scheduler,
        _engine = engine,
        _authService = authService,
        _notificationService = notificationService,
        _logger = logger,
        _onClose = onClose,
        super(const BackupState());

  /// Loads initial settings and begins observing repository and engine streams.
  Future<void> initialize() async {
    _settingsSubscription ??= _settingsRepository.watch().listen(
      (settings) {
        if (!isClosed) {
          emit(
            state.copyWith(
              settings: settings,
              isLoading: false,
            ),
          );
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        _logger.error('Settings stream error', error, stackTrace);
      },
    );

    _progressSubscription ??= _engine.progress.listen((progress) {
      if (!isClosed && state.isBackingUp) {
        emit(state.copyWith(progress: progress));
      }
    });

    final settings = await _settingsRepository.load();
    if (!isClosed) {
      emit(
        state.copyWith(
          settings: settings,
          isLoading: false,
        ),
      );
    }
  }

  /// Signs in interactively and links the Google account email to settings.
  Future<void> signIn() async {
    if (state.isSigningIn) return;
    emit(state.copyWith(isSigningIn: true, feedback: null));

    try {
      final user = await _authService.signIn();
      final current = await _settingsRepository.load();
      final nextFrequency = (current.googleAccountEmail == null &&
              current.frequency == BackupFrequency.off)
          ? BackupFrequency.daily
          : current.frequency;
      final updated = current.copyWith(
        frequency: nextFrequency,
        googleAccountEmail: user.email,
        googleAccountPhotoUrl: user.photoUrl,
        lastError: null,
      );
      await _settingsRepository.save(updated);
      await _scheduler.apply(updated);

      if (!isClosed) {
        emit(
          state.copyWith(
            settings: updated,
            isSigningIn: false,
            authRequired: false,
            feedback: _nextFeedback(
              BackupFeedbackType.success,
              'Connected ${user.email}',
            ),
          ),
        );
      }
    } on AuthRequired catch (error) {
      if (!isClosed) {
        emit(
          state.copyWith(
            isSigningIn: false,
            authRequired: true,
            feedback: _nextFeedback(BackupFeedbackType.error, error.message),
          ),
        );
      }
    } on BackupFailure catch (error) {
      if (!isClosed) {
        emit(
          state.copyWith(
            isSigningIn: false,
            feedback: _nextFeedback(BackupFeedbackType.error, error.message),
          ),
        );
      }
    } catch (error, stackTrace) {
      _logger.error('Unexpected Google sign-in error', error, stackTrace);
      if (!isClosed) {
        emit(
          state.copyWith(
            isSigningIn: false,
            feedback: _nextFeedback(
              BackupFeedbackType.error,
              'Google sign-in failed. Please try again.',
            ),
          ),
        );
      }
    }
  }

  /// Signs out of Google Drive and turns off automatic scheduled backups.
  Future<void> signOut() async {
    if (state.isSigningIn || state.isBackingUp) return;
    emit(state.copyWith(isSigningIn: true, feedback: null));

    try {
      await _authService.signOut();
      final current = await _settingsRepository.load();
      final updated = current.copyWith(
        frequency: BackupFrequency.off,
        googleAccountEmail: null,
        googleAccountPhotoUrl: null,
        lastError: null,
      );
      await _settingsRepository.save(updated);
      await _scheduler.apply(updated);

      if (!isClosed) {
        emit(
          state.copyWith(
            settings: updated,
            isSigningIn: false,
            authRequired: false,
            feedback: _nextFeedback(
              BackupFeedbackType.info,
              'Signed out of Google Drive',
            ),
          ),
        );
      }
    } on BackupFailure catch (error) {
      if (!isClosed) {
        emit(
          state.copyWith(
            isSigningIn: false,
            feedback: _nextFeedback(BackupFeedbackType.error, error.message),
          ),
        );
      }
    } catch (error, stackTrace) {
      _logger.error('Unexpected sign-out error', error, stackTrace);
      if (!isClosed) {
        emit(
          state.copyWith(
            isSigningIn: false,
            feedback: _nextFeedback(
              BackupFeedbackType.error,
              'Failed to sign out. Please try again.',
            ),
          ),
        );
      }
    }
  }

  /// Updates the automatic backup frequency and syncs [BackupScheduler].
  Future<void> setFrequency(BackupFrequency frequency) async {
    final current = await _settingsRepository.load();
    if (current.frequency == frequency) return;

    if (frequency != BackupFrequency.off) {
      await _notificationService?.requestPermissionIfNeeded();
    }

    final updated = current.copyWith(frequency: frequency);
    await _settingsRepository.save(updated);
    await _scheduler.apply(updated);

    if (!isClosed) {
      emit(state.copyWith(settings: updated));
    }
  }

  /// Updates the Wi-Fi only constraint and syncs [BackupScheduler].
  Future<void> setWifiOnly(bool wifiOnly) async {
    final current = await _settingsRepository.load();
    if (current.wifiOnly == wifiOnly) return;

    final updated = current.copyWith(wifiOnly: wifiOnly);
    await _settingsRepository.save(updated);
    await _scheduler.apply(updated);

    if (!isClosed) {
      emit(state.copyWith(settings: updated));
    }
  }

  /// Reloads persisted settings (e.g. after background WorkManager finishes).
  Future<void> refresh() async {
    final settings = await _settingsRepository.load();
    if (!isClosed) {
      emit(
        state.copyWith(
          settings: settings,
          isLoading: false,
        ),
      );
    }
  }

  /// Triggers an immediate Drive backup—via WorkManager on Android so it
  /// survives closing the app, or directly via [BackupEngine] off Android.
  Future<void> backupNow() async {
    if (state.isBackingUp) return;

    await _notificationService?.requestPermissionIfNeeded();

    if (await _scheduler.enqueueManualBackup()) {
      if (!isClosed) {
        emit(
          state.copyWith(
            authRequired: false,
            feedback: _nextFeedback(
              BackupFeedbackType.info,
              'Backup started in background. Check notifications for progress.',
            ),
          ),
        );
      }
      return;
    }

    emit(
      state.copyWith(
        isBackingUp: true,
        authRequired: false,
        progress: const BackupProgress(stage: BackupStage.checkingChanges),
        feedback: null,
      ),
    );

    final outcome = await _engine.run(force: true);
    final latestSettings = await _settingsRepository.load();
    if (isClosed) return;

    switch (outcome) {
      case BackupSuccess(:final uploadedImageCount):
        final message = uploadedImageCount > 0
            ? 'Backed up $uploadedImageCount photo(s) to Drive'
            : 'Google Drive backup is up to date';
        emit(
          state.copyWith(
            settings: latestSettings,
            isBackingUp: false,
            progress: null,
            authRequired: false,
            feedback: _nextFeedback(BackupFeedbackType.success, message),
          ),
        );
      case BackupNoChanges():
        emit(
          state.copyWith(
            settings: latestSettings,
            isBackingUp: false,
            progress: null,
            feedback: _nextFeedback(
              BackupFeedbackType.info,
              'Everything is already backed up',
            ),
          ),
        );
      case BackupAuthRequired(:final message):
        emit(
          state.copyWith(
            settings: latestSettings,
            isBackingUp: false,
            progress: null,
            authRequired: true,
            feedback: _nextFeedback(BackupFeedbackType.error, message),
          ),
        );
      case BackupFailed(:final message):
        emit(
          state.copyWith(
            settings: latestSettings,
            isBackingUp: false,
            progress: null,
            feedback: _nextFeedback(BackupFeedbackType.error, message),
          ),
        );
    }
  }

  BackupFeedback _nextFeedback(BackupFeedbackType type, String message) {
    _feedbackSequence++;
    return BackupFeedback(
      id: _feedbackSequence,
      type: type,
      message: message,
    );
  }

  @override
  Future<void> close() async {
    await _settingsSubscription?.cancel();
    await _progressSubscription?.cancel();
    await _onClose?.call();
    return super.close();
  }
}
