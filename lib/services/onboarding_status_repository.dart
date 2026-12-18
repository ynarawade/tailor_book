import 'package:shared_preferences/shared_preferences.dart';

/// Persists whether the initial Google Drive sign-in / restore prompt has
/// been completed and whether a background photo restore is still pending.
abstract interface class OnboardingStatusRepository {
  /// Returns `true` when initial onboarding has been completed or skipped.
  Future<bool> isCompleted();

  /// Marks initial onboarding as completed.
  Future<void> markCompleted();

  /// Returns `true` when restored DB records still have photos to download.
  Future<bool> hasPendingPhotoRestore();

  /// Updates whether restored photos still need background downloading.
  Future<void> setPendingPhotoRestore(bool pending);
}

/// [SharedPreferences]-backed implementation of [OnboardingStatusRepository].
class SharedPreferencesOnboardingStatusRepository
    implements OnboardingStatusRepository {
  static const String completedKey = 'backup_onboarding_completed';
  static const String pendingPhotoRestoreKey =
      'backup_pending_photo_restore';

  final Future<SharedPreferences> Function() _prefsProvider;

  /// Creates a [SharedPreferencesOnboardingStatusRepository].
  SharedPreferencesOnboardingStatusRepository({
    Future<SharedPreferences> Function()? prefsProvider,
  }) : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance;

  @override
  Future<bool> isCompleted() async {
    final prefs = await _prefsProvider();
    return prefs.getBool(completedKey) ?? false;
  }

  @override
  Future<void> markCompleted() async {
    final prefs = await _prefsProvider();
    await prefs.setBool(completedKey, true);
  }

  @override
  Future<bool> hasPendingPhotoRestore() async {
    final prefs = await _prefsProvider();
    return prefs.getBool(pendingPhotoRestoreKey) ?? false;
  }

  @override
  Future<void> setPendingPhotoRestore(bool pending) async {
    final prefs = await _prefsProvider();
    await prefs.setBool(pendingPhotoRestoreKey, pending);
  }
}
