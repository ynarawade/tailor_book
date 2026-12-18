import 'package:atelier/models/backup_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('BackupFrequency', () {
    test('contains off, daily, and weekly', () {
      expect(
        BackupFrequency.values,
        equals([
          BackupFrequency.off,
          BackupFrequency.daily,
          BackupFrequency.weekly,
        ]),
      );
    });

    test('tryParse parses valid names and returns null otherwise', () {
      expect(BackupFrequency.tryParse('off'), BackupFrequency.off);
      expect(BackupFrequency.tryParse('daily'), BackupFrequency.daily);
      expect(BackupFrequency.tryParse('weekly'), BackupFrequency.weekly);
      expect(BackupFrequency.tryParse('monthly'), isNull);
      expect(BackupFrequency.tryParse(null), isNull);
    });
  });

  group('BackupSettings', () {
    test('uses expected defaults', () {
      const settings = BackupSettings();

      expect(settings.frequency, BackupFrequency.daily);
      expect(settings.wifiOnly, isTrue);
      expect(settings.lastBackupAt, isNull);
      expect(settings.lastError, isNull);
      expect(settings.googleAccountEmail, isNull);
    });

    test('copyWith updates fields and clears nullable fields with null', () {
      final timestamp = DateTime(2026, 12, 14, 10, 30);
      final initial = BackupSettings(
        frequency: BackupFrequency.daily,
        wifiOnly: false,
        lastBackupAt: timestamp,
        lastError: 'Network timeout',
        googleAccountEmail: 'tailor@example.com',
      );

      final updated = initial.copyWith(
        frequency: BackupFrequency.weekly,
        wifiOnly: true,
        lastError: null,
        googleAccountEmail: null,
      );

      expect(updated.frequency, BackupFrequency.weekly);
      expect(updated.wifiOnly, isTrue);
      expect(updated.lastBackupAt, timestamp);
      expect(updated.lastError, isNull);
      expect(updated.googleAccountEmail, isNull);

      final clearedDate = updated.copyWith(lastBackupAt: null);
      expect(clearedDate.lastBackupAt, isNull);
    });

    test('supports value equality and hashCode', () {
      final timestamp = DateTime(2026, 12, 14, 10, 30);
      final a = BackupSettings(
        frequency: BackupFrequency.daily,
        wifiOnly: true,
        lastBackupAt: timestamp,
        lastError: 'err',
        googleAccountEmail: 'a@b.com',
      );
      final b = BackupSettings(
        frequency: BackupFrequency.daily,
        wifiOnly: true,
        lastBackupAt: timestamp,
        lastError: 'err',
        googleAccountEmail: 'a@b.com',
      );
      final c = b.copyWith(wifiOnly: false);

      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(c)));
    });
  });
}
