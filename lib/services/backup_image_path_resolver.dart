import 'package:path/path.dart' as path;

/// Resolves and constructs customer image paths for backup and restore.
class BackupImagePathResolver {
  /// Root directory name under the app documents directory for customer images.
  static const String imagesRootFolder = 'customer_images';

  /// Creates a [BackupImagePathResolver].
  const BackupImagePathResolver();

  /// Resolves a stored relative or legacy absolute [storedPath] against
  /// [documentsDirPath].
  String resolveAbsolutePath({
    required String documentsDirPath,
    required String storedPath,
  }) {
    if (storedPath.startsWith('/')) {
      return storedPath;
    }
    return path.join(documentsDirPath, storedPath);
  }

  /// Returns the relative directory path for [customerId],
  /// e.g. `customer_images/customer_42`.
  String customerDirectoryRelativePath(int customerId) {
    return path.join(imagesRootFolder, 'customer_$customerId');
  }

  /// Returns the relative file path persisted in `images.image_path`.
  String relativeImagePath({
    required int customerId,
    required String fileName,
  }) {
    return path.join(customerDirectoryRelativePath(customerId), fileName);
  }
}
