import 'dart:convert';
import 'dart:typed_data';

import 'package:path/path.dart' as path;

import '../models/backup_snapshot.dart';

/// Converts between SQLite rows, [BackupSnapshot], and JSON payloads.
class BackupSnapshotSerializer {
  /// Current backup schema version written on export.
  static const int currentVersion = 1;

  /// Creates a [BackupSnapshotSerializer].
  const BackupSnapshotSerializer();

  /// Builds a [BackupSnapshot] from raw SQLite `customers` and `images` rows.
  BackupSnapshot fromDatabaseRows({
    required List<Map<String, dynamic>> customerRows,
    required Map<int, List<Map<String, dynamic>>> imagesByCustomerId,
    int version = currentVersion,
    DateTime? exportedAt,
  }) {
    final customers = customerRows.map((customerRow) {
      final customerId = customerRow['id'] as int;
      final imageRows = imagesByCustomerId[customerId] ?? const [];

      final images = imageRows.map((imageRow) {
        return BackupImageRecord(
          imageType: (imageRow['image_type'] as String?) ?? 'general',
          createdAt: imageRow['created_at'] as String,
          fileName: path.basename(imageRow['image_path'] as String),
        );
      }).toList(growable: false);

      return BackupCustomerRecord(
        id: customerId,
        name: customerRow['name'] as String,
        mobileNumber: customerRow['mobile_number'] as String,
        createdAt: customerRow['created_at'] as String,
        images: images,
      );
    }).toList(growable: false);

    return BackupSnapshot(
      version: version,
      exportedAt: exportedAt ?? DateTime.now(),
      customers: customers,
    );
  }

  /// Serializes [snapshot] to a JSON-compatible map.
  Map<String, dynamic> toJsonMap(BackupSnapshot snapshot) {
    return {
      'version': snapshot.version,
      'exported_at': snapshot.exportedAt.toIso8601String(),
      'customers': snapshot.customers
          .map(
            (customer) => {
              'id': customer.id,
              'name': customer.name,
              'mobile_number': customer.mobileNumber,
              'created_at': customer.createdAt,
              'images': customer.images
                  .map(
                    (image) => {
                      'image_type': image.imageType,
                      'created_at': image.createdAt,
                      'file_name': image.fileName,
                    },
                  )
                  .toList(growable: false),
            },
          )
          .toList(growable: false),
    };
  }

  /// Encodes [snapshot] as a JSON string.
  String toJsonString(BackupSnapshot snapshot) =>
      jsonEncode(toJsonMap(snapshot));

  /// Encodes [snapshot] as UTF-8 JSON bytes.
  Uint8List toJsonBytes(BackupSnapshot snapshot) =>
      Uint8List.fromList(utf8.encode(toJsonString(snapshot)));

  /// Deserializes a JSON map into a [BackupSnapshot].
  BackupSnapshot fromJsonMap(Map<String, dynamic> json) {
    final version = (json['version'] as num?)?.toInt() ?? 0;
    final exportedAt = _parseExportedAt(json['exported_at']);

    final rawCustomers = json['customers'];
    if (rawCustomers == null && version > currentVersion) {
      return BackupSnapshot(
        version: version,
        exportedAt: exportedAt,
        customers: const [],
      );
    }

    final customers = (rawCustomers as List<dynamic>).map((rawCustomer) {
      final customerMap = rawCustomer as Map<String, dynamic>;
      final rawImages = customerMap['images'] as List<dynamic>;

      final images = rawImages.map((rawImage) {
        final imageMap = rawImage as Map<String, dynamic>;
        return BackupImageRecord(
          fileName: imageMap['file_name'] as String,
          imageType: (imageMap['image_type'] as String?) ?? 'general',
          createdAt: imageMap['created_at'] as String,
        );
      }).toList(growable: false);

      return BackupCustomerRecord(
        id: (customerMap['id'] as num).toInt(),
        name: customerMap['name'] as String,
        mobileNumber: customerMap['mobile_number'] as String,
        createdAt: customerMap['created_at'] as String,
        images: images,
      );
    }).toList(growable: false);

    return BackupSnapshot(
      version: version,
      exportedAt: exportedAt,
      customers: customers,
    );
  }

  /// Decodes a JSON string into a [BackupSnapshot].
  BackupSnapshot fromJsonString(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    return fromJsonMap(decoded);
  }

  /// Decodes UTF-8 JSON bytes into a [BackupSnapshot].
  BackupSnapshot fromJsonBytes(Uint8List bytes) =>
      fromJsonString(utf8.decode(bytes));

  /// Converts a [BackupCustomerRecord] to a SQLite row map for insertion.
  Map<String, dynamic> toNewCustomerRow(BackupCustomerRecord customer) {
    return {
      'name': customer.name,
      'mobile_number': customer.mobileNumber,
      'created_at': customer.createdAt,
    };
  }

  /// Converts a [BackupCustomerRecord] to a SQLite row map for updating an
  /// existing customer without overwriting `created_at`.
  Map<String, dynamic> toUpdateCustomerRow(BackupCustomerRecord customer) {
    return {
      'name': customer.name,
      'mobile_number': customer.mobileNumber,
    };
  }

  /// Converts a [BackupImageRecord] to a SQLite `images` table row map.
  Map<String, dynamic> toImageRow(
    BackupImageRecord image, {
    required int customerId,
    required String relativeImagePath,
  }) {
    return {
      'customer_id': customerId,
      'image_path': relativeImagePath,
      'image_type': image.imageType,
      'created_at': image.createdAt,
    };
  }

  DateTime _parseExportedAt(Object? raw) {
    if (raw is String) {
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) {
        return parsed;
      }
    }
    return DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }
}
