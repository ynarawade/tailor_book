/// Immutable state for background photo restoration shown on `HomeScreen`.
class BackgroundRestoreState {
  /// Whether missing restored photos are currently downloading in the background.
  final bool isRestoring;

  /// Number of photos downloaded or already present so far.
  final int completedImages;

  /// Total number of photos in the restored database.
  final int totalImages;

  /// Creates a [BackgroundRestoreState].
  const BackgroundRestoreState({
    this.isRestoring = false,
    this.completedImages = 0,
    this.totalImages = 0,
  });

  /// Completion fraction in `[0.0, 1.0]`, or `null` while scanning files.
  double? get progressFraction => totalImages > 0
      ? (completedImages / totalImages).clamp(0.0, 1.0).toDouble()
      : null;

  /// Returns a copy with updated progress fields.
  BackgroundRestoreState copyWith({
    bool? isRestoring,
    int? completedImages,
    int? totalImages,
  }) {
    return BackgroundRestoreState(
      isRestoring: isRestoring ?? this.isRestoring,
      completedImages: completedImages ?? this.completedImages,
      totalImages: totalImages ?? this.totalImages,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BackgroundRestoreState &&
        other.isRestoring == isRestoring &&
        other.completedImages == completedImages &&
        other.totalImages == totalImages;
  }

  @override
  int get hashCode => Object.hash(isRestoring, completedImages, totalImages);
}
