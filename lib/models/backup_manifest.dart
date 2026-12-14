import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Immutable manifest mapping each backed-up image's relative path to its
/// uploaded byte size.
class BackupManifest {
  /// Current manifest schema version.
  static const int currentVersion = 1;

  /// Manifest schema version.
  final int version;

  /// Unmodifiable mapping of relative image path -> uploaded byte size.
  final Map<String, int> images;

  /// Creates an immutable [BackupManifest].
  BackupManifest({
    this.version = currentVersion,
    required Map<String, int> images,
  }) : images = Map<String, int>.unmodifiable(images);

  /// Creates an empty [BackupManifest].
  const BackupManifest.empty({this.version = currentVersion})
      : images = const <String, int>{};

  /// Returns `true` if [relativePath] is present with the exact [byteSize].
  bool hasMatchingImage(String relativePath, int byteSize) =>
      images[relativePath] == byteSize;

  /// Serializes this manifest to a JSON-compatible map.
  Map<String, dynamic> toJsonMap() {
    return <String, dynamic>{
      'version': version,
      'images': images,
    };
  }

  /// Encodes this manifest as a JSON string.
  String toJsonString() => jsonEncode(toJsonMap());

  /// Encodes this manifest as UTF-8 JSON bytes.
  Uint8List toJsonBytes() => Uint8List.fromList(utf8.encode(toJsonString()));

  /// Parses a [BackupManifest] from a decoded JSON map.
  factory BackupManifest.fromJsonMap(Map<String, dynamic> json) {
    final version = (json['version'] as num?)?.toInt() ?? currentVersion;
    final rawImages = json['images'] as Map<String, dynamic>? ?? const {};
    final parsedImages = <String, int>{};
    for (final entry in rawImages.entries) {
      final value = entry.value;
      if (value is num) {
        parsedImages[entry.key] = value.toInt();
      }
    }
    return BackupManifest(version: version, images: parsedImages);
  }

  /// Parses a [BackupManifest] from a JSON string.
  factory BackupManifest.fromJsonString(String rawJson) {
    final decoded = jsonDecode(rawJson) as Map<String, dynamic>;
    return BackupManifest.fromJsonMap(decoded);
  }

  /// Parses a [BackupManifest] from UTF-8 JSON bytes.
  factory BackupManifest.fromJsonBytes(Uint8List bytes) =>
      BackupManifest.fromJsonString(utf8.decode(bytes));

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackupManifest &&
        other.version == version &&
        mapEquals(other.images, images);
  }

  @override
  int get hashCode => Object.hash(
        version,
        Object.hashAllUnordered(
          images.entries.map((e) => Object.hash(e.key, e.value)),
        ),
      );

  @override
  String toString() => 'BackupManifest(version: $version, images: $images)';
}
