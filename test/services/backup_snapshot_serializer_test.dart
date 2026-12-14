import 'dart:convert';

import 'package:atelier/models/backup_snapshot.dart';
import 'package:atelier/services/backup_snapshot_serializer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const serializer = BackupSnapshotSerializer();

  group('BackupSnapshot', () {
    test('enforces unmodifiable customer and image lists', () {
      final snapshot = BackupSnapshot(
        version: 1,
        exportedAt: DateTime.utc(2026, 12, 14, 12, 0),
        customers: [
          BackupCustomerRecord(
            id: 1,
            name: 'Asha',
            mobileNumber: '9999999999',
            createdAt: '2026-06-01T10:00:00.000',
            images: const [
              BackupImageRecord(
                fileName: 'a.jpg',
                imageType: 'general',
                createdAt: '2026-06-01T10:05:00.000',
              ),
            ],
          ),
        ],
      );

      expect(() => snapshot.customers.clear(), throwsUnsupportedError);
      expect(
        () => snapshot.customers.first.images.clear(),
        throwsUnsupportedError,
      );
    });
  });

  group('BackupSnapshotSerializer', () {
    test('round-trips DB rows through JSON bytes and back to DB rows', () {
      final exportedAt = DateTime(2026, 12, 14, 17, 30, 0);
      final customerRows = [
        {
          'id': 7,
          'name': 'Meera Sharma',
          'mobile_number': '9876543210',
          'created_at': '2026-05-10T09:00:00.000',
        },
        {
          'id': 12,
          'name': 'Rohan Verma',
          'mobile_number': '9123456789',
          'created_at': '2026-06-15T14:20:00.000',
        },
      ];
      final imagesByCustomerId = {
        7: [
          {
            'id': 101,
            'customer_id': 7,
            'image_path': 'customer_images/customer_7/img_1.jpg',
            'image_type': 'measurement',
            'created_at': '2026-05-10T09:05:00.000',
          },
          {
            'id': 102,
            'customer_id': 7,
            'image_path': '/legacy/docs/customer_images/customer_7/img_2.jpg',
            'image_type': 'garment',
            'created_at': '2026-05-11T11:00:00.000',
          },
        ],
      };

      final original = serializer.fromDatabaseRows(
        customerRows: customerRows,
        imagesByCustomerId: imagesByCustomerId,
        exportedAt: exportedAt,
      );

      final bytes = serializer.toJsonBytes(original);
      final decoded = serializer.fromJsonBytes(bytes);

      expect(decoded, equals(original));
      expect(decoded.version, BackupSnapshotSerializer.currentVersion);
      expect(decoded.exportedAt, exportedAt);
      expect(decoded.customers, hasLength(2));

      final first = decoded.customers[0];
      expect(first.id, 7);
      expect(first.images.map((i) => i.fileName), ['img_1.jpg', 'img_2.jpg']);

      final second = decoded.customers[1];
      expect(second.id, 12);
      expect(second.images, isEmpty);

      expect(
        serializer.toNewCustomerRow(first),
        {
          'name': 'Meera Sharma',
          'mobile_number': '9876543210',
          'created_at': '2026-05-10T09:00:00.000',
        },
      );
      expect(
        serializer.toUpdateCustomerRow(first),
        {
          'name': 'Meera Sharma',
          'mobile_number': '9876543210',
        },
      );
      expect(
        serializer.toImageRow(
          first.images.first,
          customerId: 99,
          relativeImagePath: 'customer_images/customer_99/img_1.jpg',
        ),
        {
          'customer_id': 99,
          'image_path': 'customer_images/customer_99/img_1.jpg',
          'image_type': 'measurement',
          'created_at': '2026-05-10T09:05:00.000',
        },
      );
    });

    test('preserves exact v1 JSON schema keys', () {
      final exportedAt = DateTime(2026, 12, 14, 8, 0);
      final snapshot = serializer.fromDatabaseRows(
        customerRows: [
          {
            'id': 3,
            'name': 'Kavita',
            'mobile_number': '9000000001',
            'created_at': '2026-01-01T00:00:00.000',
          },
        ],
        imagesByCustomerId: {
          3: [
            {
              'image_path': 'customer_images/customer_3/photo.jpg',
              'image_type': 'general',
              'created_at': '2026-01-01T00:01:00.000',
            },
          ],
        },
        exportedAt: exportedAt,
      );

      final rawMap =
          jsonDecode(serializer.toJsonString(snapshot)) as Map<String, dynamic>;

      expect(rawMap['version'], 1);
      expect(rawMap['exported_at'], exportedAt.toIso8601String());
      expect(rawMap['customers'], [
        {
          'id': 3,
          'name': 'Kavita',
          'mobile_number': '9000000001',
          'created_at': '2026-01-01T00:00:00.000',
          'images': [
            {
              'image_type': 'general',
              'created_at': '2026-01-01T00:01:00.000',
              'file_name': 'photo.jpg',
            },
          ],
        },
      ]);
    });

    test('defaults missing image_type to general on JSON decode', () {
      final rawJson = jsonEncode({
        'version': 1,
        'exported_at': '2026-12-14T10:00:00.000',
        'customers': [
          {
            'id': 1,
            'name': 'Test',
            'mobile_number': '1234567890',
            'created_at': '2026-12-14T09:00:00.000',
            'images': [
              {
                'file_name': 'p.jpg',
                'image_type': null,
                'created_at': '2026-12-14T09:01:00.000',
              },
            ],
          },
        ],
      });

      final snapshot = serializer.fromJsonString(rawJson);
      expect(snapshot.customers.single.images.single.imageType, 'general');
    });

    test('parses higher backup version cleanly for version gate', () {
      final rawJson = jsonEncode({
        'version': 99,
        'exported_at': '2026-12-14T10:00:00.000',
      });

      final snapshot = serializer.fromJsonString(rawJson);
      expect(snapshot.version, 99);
      expect(snapshot.customers, isEmpty);
    });
  });
}
