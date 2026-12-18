import '../models/restore_types.dart';

/// Current startup / Google Drive onboarding & restore stage.
enum OnboardingStatus {
  /// Checking local database emptiness and onboarding completion flag.
  checking,

  /// Local DB already has data or user previously completed/skipped onboarding.
  readyForHome,

  /// Fresh install with empty DB: show Sign in with Google / Skip options.
  promptSignIn,

  /// Authenticating with Google and checking Drive for an existing backup.
  checkingBackup,

  /// Existing Drive backup found; waiting for user to confirm restore or skip.
  backupFound,

  /// Signed in, no remote backup found on Drive.
  noBackupFound,

  /// Restoring SQLite records and downloading attached photos.
  restoring,

  /// DB records restored, but downloading one or more photos failed (resumable).
  imageDownloadFailed,

  /// Restore completed successfully; ready to enter HomeScreen.
  restoreCompleted,
}

/// Immutable state for [OnboardingCubit].
class OnboardingState {
  /// Active onboarding/restore stage.
  final OnboardingStatus status;

  /// Signed-in Google account email, if authenticated during onboarding.
  final String? googleEmail;

  /// Metadata of discovered Drive backup, when [status] is `backupFound` or
  /// during restore.
  final RemoteBackupMetadata? backupMetadata;

  /// Latest image download progress while restoring photos.
  final RestoreImageProgress? imageProgress;

  /// Human-readable status subtitle shown during restore.
  final String? statusMessage;

  /// Error message when sign-in, lookup, or restore fails.
  final String? errorMessage;

  /// Creates an [OnboardingState].
  const OnboardingState({
    this.status = OnboardingStatus.checking,
    this.googleEmail,
    this.backupMetadata,
    this.imageProgress,
    this.statusMessage,
    this.errorMessage,
  });

  /// Returns a copy with updated fields.
  OnboardingState copyWith({
    OnboardingStatus? status,
    String? googleEmail,
    RemoteBackupMetadata? backupMetadata,
    RestoreImageProgress? imageProgress,
    String? statusMessage,
    String? errorMessage,
    bool clearError = false,
    bool clearImageProgress = false,
  }) {
    return OnboardingState(
      status: status ?? this.status,
      googleEmail: googleEmail ?? this.googleEmail,
      backupMetadata: backupMetadata ?? this.backupMetadata,
      imageProgress:
          clearImageProgress ? null : (imageProgress ?? this.imageProgress),
      statusMessage: statusMessage ?? this.statusMessage,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is OnboardingState &&
        other.status == status &&
        other.googleEmail == googleEmail &&
        other.backupMetadata == backupMetadata &&
        other.imageProgress == imageProgress &&
        other.statusMessage == statusMessage &&
        other.errorMessage == errorMessage;
  }

  @override
  int get hashCode => Object.hash(
        status,
        googleEmail,
        backupMetadata,
        imageProgress,
        statusMessage,
        errorMessage,
      );
}
