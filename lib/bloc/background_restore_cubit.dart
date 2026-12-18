import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../core/utils/app_logger.dart';
import '../models/restore_types.dart';
import '../services/onboarding_status_repository.dart';
import '../services/restore_engine.dart';
import 'background_restore_state.dart';

/// Manages background photo downloads after client records are restored so the
/// user can enter `HomeScreen` immediately while photos download silently.
class BackgroundRestoreCubit extends Cubit<BackgroundRestoreState> {
  final RestoreEngine _restoreEngine;
  final OnboardingStatusRepository _onboardingStatus;
  final AppLogger _logger;
  final Future<void> Function()? _onClose;

  StreamSubscription<RestoreImageProgress>? _progressSub;

  /// Creates a [BackgroundRestoreCubit].
  BackgroundRestoreCubit({
    required RestoreEngine restoreEngine,
    required OnboardingStatusRepository onboardingStatus,
    AppLogger logger = const DebugAppLogger(),
    Future<void> Function()? onClose,
  })  : _restoreEngine = restoreEngine,
        _onboardingStatus = onboardingStatus,
        _logger = logger,
        _onClose = onClose,
        super(const BackgroundRestoreState());

  /// Checks if an earlier restore still has pending photos and resumes
  /// downloading them silently in the background.
  Future<void> resumeIfPending() async {
    if (state.isRestoring) return;
    try {
      final hasPending = await _onboardingStatus.hasPendingPhotoRestore();
      if (!hasPending || isClosed) return;
      await startRestore();
    } catch (error, stackTrace) {
      _logger.error('Failed checking pending photo restore', error, stackTrace);
    }
  }

  /// Starts downloading missing restored photos and auto-hides on completion
  /// or interruption (keeping the pending flag so it retries on next launch).
  Future<void> startRestore() async {
    if (state.isRestoring || isClosed) return;

    emit(const BackgroundRestoreState(isRestoring: true));

    _progressSub?.cancel();
    _progressSub = _restoreEngine.imageProgress.listen((progress) {
      if (!isClosed && state.isRestoring) {
        emit(
          state.copyWith(
            completedImages: progress.completedImages,
            totalImages: progress.totalImages,
          ),
        );
      }
    });

    try {
      final result = await _restoreEngine.downloadImages();
      await _onboardingStatus.setPendingPhotoRestore(false);
      if (!isClosed) {
        final total = result.downloadedCount + result.skippedCount;
        emit(
          BackgroundRestoreState(
            isRestoring: false,
            completedImages: total,
            totalImages: total,
          ),
        );
      }
    } catch (error, stackTrace) {
      _logger.error(
        'Background photo restore interrupted; will retry next launch',
        error,
        stackTrace,
      );
      if (!isClosed) {
        emit(const BackgroundRestoreState(isRestoring: false));
      }
    } finally {
      await _progressSub?.cancel();
      _progressSub = null;
    }
  }

  @override
  Future<void> close() async {
    await _progressSub?.cancel();
    _progressSub = null;
    await _onClose?.call();
    return super.close();
  }
}
