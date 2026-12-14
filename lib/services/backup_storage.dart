/// Abstract remote storage backend for backup files, keyed by remote file name.
abstract interface class BackupStorage {
  /// Streams [stream] of [length] bytes to remote file [name], creating or
  /// replacing it.
  Future<void> upload(String name, Stream<List<int>> stream, int length);

  /// Opens a byte stream for downloading remote file [name].
  Future<Stream<List<int>>> download(String name);

  /// Lists all remote file names stored in the backup location.
  Future<List<String>> list();

  /// Deletes remote file [name] if it exists.
  Future<void> delete(String name);

  /// Returns `true` if remote file [name] exists.
  Future<bool> exists(String name);
}
