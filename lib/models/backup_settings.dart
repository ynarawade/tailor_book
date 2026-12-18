/// Automatic Google Drive backup cadence.
enum BackupFrequency {
  off,
  daily,
  weekly;

  /// Parses a stored string into [BackupFrequency], returning `null` if unknown.
  static BackupFrequency? tryParse(String? value) {
    if (value == null) return null;
    for (final frequency in BackupFrequency.values) {
      if (frequency.name == value) {
        return frequency;
      }
    }
    return null;
  }
}

/// Immutable backup configuration and status persisted across app launches.
class BackupSettings {
  static const Object _unset = Object();

  /// Automatic backup schedule frequency.
  final BackupFrequency frequency;

  /// Whether automatic backups require an unmetered Wi-Fi connection.
  final bool wifiOnly;

  /// Timestamp of the last successful backup (manual or automatic), if any.
  final DateTime? lastBackupAt;

  /// Error message from the most recent failed automatic backup attempt, if any.
  final String? lastError;

  /// Signed-in Google account email linked for Drive backup, if any.
  final String? googleAccountEmail;

  /// Signed-in Google account avatar URL, if any.
  final String? googleAccountPhotoUrl;

  /// Creates a [BackupSettings] instance with safe offline-first defaults.
  const BackupSettings({
    this.frequency = BackupFrequency.daily,
    this.wifiOnly = true,
    this.lastBackupAt,
    this.lastError,
    this.googleAccountEmail,
    this.googleAccountPhotoUrl,
  });

  /// Returns a copy with the specified fields updated.
  ///
  /// Passing `null` for nullable fields ([lastBackupAt], [lastError],
  /// [googleAccountEmail], [googleAccountPhotoUrl]) explicitly clears them.
  BackupSettings copyWith({
    BackupFrequency? frequency,
    bool? wifiOnly,
    Object? lastBackupAt = _unset,
    Object? lastError = _unset,
    Object? googleAccountEmail = _unset,
    Object? googleAccountPhotoUrl = _unset,
  }) {
    return BackupSettings(
      frequency: frequency ?? this.frequency,
      wifiOnly: wifiOnly ?? this.wifiOnly,
      lastBackupAt: identical(lastBackupAt, _unset)
          ? this.lastBackupAt
          : lastBackupAt as DateTime?,
      lastError: identical(lastError, _unset)
          ? this.lastError
          : lastError as String?,
      googleAccountEmail: identical(googleAccountEmail, _unset)
          ? this.googleAccountEmail
          : googleAccountEmail as String?,
      googleAccountPhotoUrl: identical(googleAccountPhotoUrl, _unset)
          ? this.googleAccountPhotoUrl
          : googleAccountPhotoUrl as String?,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupSettings &&
        other.frequency == frequency &&
        other.wifiOnly == wifiOnly &&
        other.lastBackupAt == lastBackupAt &&
        other.lastError == lastError &&
        other.googleAccountEmail == googleAccountEmail &&
        other.googleAccountPhotoUrl == googleAccountPhotoUrl;
  }

  @override
  int get hashCode => Object.hash(
        frequency,
        wifiOnly,
        lastBackupAt,
        lastError,
        googleAccountEmail,
        googleAccountPhotoUrl,
      );

  @override
  String toString() {
    return 'BackupSettings('
        'frequency: $frequency, '
        'wifiOnly: $wifiOnly, '
        'lastBackupAt: $lastBackupAt, '
        'lastError: $lastError, '
        'googleAccountEmail: $googleAccountEmail, '
        'googleAccountPhotoUrl: $googleAccountPhotoUrl'
        ')';
  }
}
