import 'package:atelier/services/change_tracker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SharedPreferencesChangeTracker', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('isDirty defaults to false', () async {
      final tracker = SharedPreferencesChangeTracker();
      expect(await tracker.isDirty, isFalse);
    });

    test('markDirty persists dirty state across instances', () async {
      final tracker = SharedPreferencesChangeTracker();
      await tracker.markDirty();

      final freshTracker = SharedPreferencesChangeTracker();
      expect(await freshTracker.isDirty, isTrue);
    });

    test('clearDirty resets dirty state across instances', () async {
      final tracker = SharedPreferencesChangeTracker();
      await tracker.markDirty();
      expect(await tracker.isDirty, isTrue);

      await tracker.clearDirty();

      final freshTracker = SharedPreferencesChangeTracker();
      expect(await freshTracker.isDirty, isFalse);
    });

    test('markDirty and clearDirty are idempotent', () async {
      final tracker = SharedPreferencesChangeTracker();

      await tracker.clearDirty();
      expect(await tracker.isDirty, isFalse);

      await tracker.markDirty();
      await tracker.markDirty();
      expect(await tracker.isDirty, isTrue);

      await tracker.clearDirty();
      await tracker.clearDirty();
      expect(await tracker.isDirty, isFalse);
    });
  });
}
