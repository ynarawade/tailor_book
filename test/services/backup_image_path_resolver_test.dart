import 'package:atelier/services/backup_image_path_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const resolver = BackupImagePathResolver();

  group('BackupImagePathResolver', () {
    test('resolves relative image path against documents directory', () {
      final resolved = resolver.resolveAbsolutePath(
        documentsDirPath: '/app/docs',
        storedPath: 'customer_images/customer_4/photo.jpg',
      );

      expect(resolved, '/app/docs/customer_images/customer_4/photo.jpg');
    });

    test('keeps legacy absolute image path unchanged', () {
      const legacyPath = '/old/container/customer_images/customer_4/photo.jpg';
      final resolved = resolver.resolveAbsolutePath(
        documentsDirPath: '/app/docs',
        storedPath: legacyPath,
      );

      expect(resolved, legacyPath);
    });

    test('builds customer relative directory and image paths', () {
      expect(
        resolver.customerDirectoryRelativePath(15),
        'customer_images/customer_15',
      );
      expect(
        resolver.relativeImagePath(customerId: 15, fileName: 'img_1.jpg'),
        'customer_images/customer_15/img_1.jpg',
      );
    });
  });
}
