import 'package:flutter/foundation.dart';

/// Immutable image metadata captured inside a [BackupCustomerRecord].
class BackupImageRecord {
  /// Image filename (e.g. `img_123.jpg`), relative to the customer's folder.
  final String fileName;

  /// Category/type stored in `images.image_type` (e.g. `general`).
  final String imageType;

  /// ISO-8601 creation timestamp stored in `images.created_at`.
  final String createdAt;

  /// Creates an immutable [BackupImageRecord].
  const BackupImageRecord({
    required this.fileName,
    required this.imageType,
    required this.createdAt,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupImageRecord &&
        other.fileName == fileName &&
        other.imageType == imageType &&
        other.createdAt == createdAt;
  }

  @override
  int get hashCode => Object.hash(fileName, imageType, createdAt);

  @override
  String toString() {
    return 'BackupImageRecord('
        'fileName: $fileName, '
        'imageType: $imageType, '
        'createdAt: $createdAt'
        ')';
  }
}

/// Immutable customer record and attached images captured in a [BackupSnapshot].
class BackupCustomerRecord {
  /// Original SQLite `customers.id` at export time (used to locate archived files).
  final int id;

  /// Customer display name (`customers.name`).
  final String name;

  /// Customer mobile number (`customers.mobile_number`).
  final String mobileNumber;

  /// ISO-8601 creation timestamp (`customers.created_at`).
  final String createdAt;

  /// Unmodifiable list of image metadata belonging to this customer.
  final List<BackupImageRecord> images;

  /// Creates an immutable [BackupCustomerRecord].
  BackupCustomerRecord({
    required this.id,
    required this.name,
    required this.mobileNumber,
    required this.createdAt,
    required List<BackupImageRecord> images,
  }) : images = List.unmodifiable(images);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupCustomerRecord &&
        other.id == id &&
        other.name == name &&
        other.mobileNumber == mobileNumber &&
        other.createdAt == createdAt &&
        listEquals(other.images, images);
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        mobileNumber,
        createdAt,
        Object.hashAll(images),
      );

  @override
  String toString() {
    return 'BackupCustomerRecord('
        'id: $id, '
        'name: $name, '
        'mobileNumber: $mobileNumber, '
        'createdAt: $createdAt, '
        'images: $images'
        ')';
  }
}

/// Immutable representation of a `backup.json` payload.
class BackupSnapshot {
  /// Backup schema version.
  final int version;

  /// Timestamp when this snapshot was exported.
  final DateTime exportedAt;

  /// Unmodifiable list of backed-up customers and their images.
  final List<BackupCustomerRecord> customers;

  /// Creates an immutable [BackupSnapshot].
  BackupSnapshot({
    required this.version,
    required this.exportedAt,
    required List<BackupCustomerRecord> customers,
  }) : customers = List.unmodifiable(customers);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupSnapshot &&
        other.version == version &&
        other.exportedAt == exportedAt &&
        listEquals(other.customers, customers);
  }

  @override
  int get hashCode => Object.hash(
        version,
        exportedAt,
        Object.hashAll(customers),
      );

  @override
  String toString() {
    return 'BackupSnapshot('
        'version: $version, '
        'exportedAt: $exportedAt, '
        'customers: $customers'
        ')';
  }
}
