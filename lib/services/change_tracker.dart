import 'package:shared_preferences/shared_preferences.dart';

/// Tracks whether local data has changed since the last successful backup.
abstract interface class ChangeTracker {
  /// Marks local data as having unbacked-up changes.
  Future<void> markDirty();

  /// Returns `true` if local data changed since the last cleared backup.
  Future<bool> get isDirty;

  /// Clears the dirty flag after a successful backup.
  Future<void> clearDirty();
}

/// [SharedPreferences]-backed implementation of [ChangeTracker].
class SharedPreferencesChangeTracker implements ChangeTracker {
  static const String dirtyKey = 'backup_is_dirty';

  final Future<SharedPreferences> Function() _prefsProvider;

  /// Creates a [SharedPreferencesChangeTracker].
  SharedPreferencesChangeTracker({
    Future<SharedPreferences> Function()? prefsProvider,
  }) : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance;

  @override
  Future<void> markDirty() async {
    final prefs = await _prefsProvider();
    await prefs.setBool(dirtyKey, true);
  }

  @override
  Future<bool> get isDirty async {
    final prefs = await _prefsProvider();
    return prefs.getBool(dirtyKey) ?? false;
  }

  @override
  Future<void> clearDirty() async {
    final prefs = await _prefsProvider();
    await prefs.setBool(dirtyKey, false);
  }
}
