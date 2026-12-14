/// Typed failures for remote backup authentication and storage operations.
sealed class BackupFailure implements Exception {
  /// Human-readable description of the failure.
  final String message;

  /// Optional underlying exception for diagnostics.
  final Object? cause;

  const BackupFailure(this.message, {this.cause});

  @override
  String toString() => '$runtimeType: $message';
}

/// Sign-in or silent scope authorization is required before accessing Drive.
final class AuthRequired extends BackupFailure {
  /// Creates an [AuthRequired] failure.
  const AuthRequired([
    super.message = 'Google Drive authorization is required.',
    Object? cause,
  ]) : super(cause: cause);
}

/// Connectivity, timeout, or transient HTTP failure while talking to Drive.
final class NetworkFailure extends BackupFailure {
  /// Optional HTTP status code returned by the remote server.
  final int? statusCode;

  /// Creates a [NetworkFailure].
  const NetworkFailure(
    super.message, {
    this.statusCode,
    super.cause,
  });
}

/// Remote Google Drive storage quota has been exceeded.
final class StorageFull extends BackupFailure {
  /// Creates a [StorageFull] failure.
  const StorageFull([
    super.message = 'Google Drive storage quota is full.',
    Object? cause,
  ]) : super(cause: cause);
}

/// Thrown when a requested remote backup file does not exist.
class BackupFileNotFoundException implements Exception {
  /// Name of the missing remote file.
  final String fileName;

  /// Creates a [BackupFileNotFoundException].
  const BackupFileNotFoundException(this.fileName);

  @override
  String toString() =>
      'BackupFileNotFoundException: Remote file "$fileName" was not found.';
}
