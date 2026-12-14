import '../models/backup_engine_types.dart';
import '../models/backup_settings.dart';

/// Feedback banner/snackbar kind emitted by [BackupCubit].
enum BackupFeedbackType { success, info, error }

/// One-shot user feedback attached to [BackupState].
class BackupFeedback {
  /// Unique sequence number so identical consecutive messages still notify UI.
  final int id;

  /// Feedback severity.
  final BackupFeedbackType type;

  /// Display message.
  final String message;

  /// Creates a [BackupFeedback].
  const BackupFeedback({
    required this.id,
    required this.type,
    required this.message,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupFeedback &&
        other.id == id &&
        other.type == type &&
        other.message == message;
  }

  @override
  int get hashCode => Object.hash(id, type, message);
}

/// Immutable presentation state for Google Drive backup settings and runs.
class BackupState {
  static const Object _unset = Object();

  /// Persisted backup configuration and status.
  final BackupSettings settings;

  /// Whether initial settings are still loading.
  final bool isLoading;

  /// Whether a manual or triggered Drive backup run is in progress.
  final bool isBackingUp;

  /// Whether Google sign-in or sign-out is currently in progress.
  final bool isSigningIn;

  /// Whether Drive authorization is missing/expired and requires re-sign-in.
  final bool authRequired;

  /// Latest progress event during an active backup run.
  final BackupProgress? progress;

  /// Optional one-shot feedback for snackbar display.
  final BackupFeedback? feedback;

  /// Creates a [BackupState].
  const BackupState({
    this.settings = const BackupSettings(),
    this.isLoading = true,
    this.isBackingUp = false,
    this.isSigningIn = false,
    this.authRequired = false,
    this.progress,
    this.feedback,
  });

  /// Returns a copy with specified fields updated.
  BackupState copyWith({
    BackupSettings? settings,
    bool? isLoading,
    bool? isBackingUp,
    bool? isSigningIn,
    bool? authRequired,
    Object? progress = _unset,
    Object? feedback = _unset,
  }) {
    return BackupState(
      settings: settings ?? this.settings,
      isLoading: isLoading ?? this.isLoading,
      isBackingUp: isBackingUp ?? this.isBackingUp,
      isSigningIn: isSigningIn ?? this.isSigningIn,
      authRequired: authRequired ?? this.authRequired,
      progress: identical(progress, _unset)
          ? this.progress
          : progress as BackupProgress?,
      feedback: identical(feedback, _unset)
          ? this.feedback
          : feedback as BackupFeedback?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupState &&
        other.settings == settings &&
        other.isLoading == isLoading &&
        other.isBackingUp == isBackingUp &&
        other.isSigningIn == isSigningIn &&
        other.authRequired == authRequired &&
        other.progress == progress &&
        other.feedback == feedback;
  }

  @override
  int get hashCode => Object.hash(
        settings,
        isLoading,
        isBackingUp,
        isSigningIn,
        authRequired,
        progress,
        feedback,
      );
}
