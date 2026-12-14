import 'package:atelier/database/database_helper.dart';
import 'package:atelier/services/change_tracker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';

class _InMemoryChangeTracker implements ChangeTracker {
  bool _dirty = false;
  int markDirtyCalls = 0;

  @override
  Future<bool> get isDirty async => _dirty;

  @override
  Future<void> markDirty() async {
    markDirtyCalls++;
    _dirty = true;
  }

  @override
  Future<void> clearDirty() async {
    _dirty = false;
  }
}

class _FakeDatabase implements Database {
  final List<Map<String, dynamic>> customers = [];
  final List<Map<String, dynamic>> images = [];
  int _nextCustomerId = 1;
  int _nextImageId = 1;
  Object? errorToThrow;

  @override
  Future<int> insert(
    String table,
    Map<String, Object?> values, {
    String? nullColumnHack,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    if (errorToThrow != null) throw errorToThrow!;
    final row = Map<String, dynamic>.from(values);
    if (table == 'customers') {
      final id = _nextCustomerId++;
      row['id'] = id;
      customers.add(row);
      return id;
    }
    if (table == 'images') {
      final id = _nextImageId++;
      row['id'] = id;
      images.add(row);
      return id;
    }
    throw ArgumentError('Unknown table: $table');
  }

  @override
  Future<int> update(
    String table,
    Map<String, Object?> values, {
    String? where,
    List<Object?>? whereArgs,
    ConflictAlgorithm? conflictAlgorithm,
  }) async {
    if (errorToThrow != null) throw errorToThrow!;
    if (table == 'customers' && where == 'id = ?' && whereArgs != null) {
      final id = whereArgs.single as int;
      var updated = 0;
      for (final row in customers) {
        if (row['id'] == id) {
          row.addAll(values);
          updated++;
        }
      }
      return updated;
    }
    return 0;
  }

  @override
  Future<int> delete(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async {
    if (errorToThrow != null) throw errorToThrow!;
    if (table == 'customers' && where == 'id = ?' && whereArgs != null) {
      final id = whereArgs.single as int;
      final before = customers.length;
      customers.removeWhere((row) => row['id'] == id);
      return before - customers.length;
    }
    if (table == 'images' &&
        where == 'customer_id = ?' &&
        whereArgs != null) {
      final customerId = whereArgs.single as int;
      final before = images.length;
      images.removeWhere((row) => row['customer_id'] == customerId);
      return before - images.length;
    }
    if (table == 'images' && where == 'id = ?' && whereArgs != null) {
      final id = whereArgs.single as int;
      final before = images.length;
      images.removeWhere((row) => row['id'] == id);
      return before - images.length;
    }
    return 0;
  }

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
    int? offset,
  }) async {
    if (errorToThrow != null) throw errorToThrow!;
    if (table == 'customers' && where == 'id = ?' && whereArgs != null) {
      final id = whereArgs.single as int;
      return customers.where((c) => c['id'] == id).toList();
    }
    if (table == 'customers' &&
        where == 'mobile_number = ?' &&
        whereArgs != null) {
      final mobile = whereArgs.single as String;
      return customers.where((c) => c['mobile_number'] == mobile).toList();
    }
    if (table == 'images' &&
        where == 'customer_id = ?' &&
        whereArgs != null) {
      final customerId = whereArgs.single as int;
      return images.where((i) => i['customer_id'] == customerId).toList();
    }
    return const [];
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async {
    if (errorToThrow != null) throw errorToThrow!;
    if (sql.contains('COUNT(*)')) {
      return [
        {'count': customers.length},
      ];
    }
    return customers;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late _FakeDatabase fakeDb;
  late _InMemoryChangeTracker changeTracker;
  late DatabaseHelper dbHelper;

  setUp(() {
    fakeDb = _FakeDatabase();
    changeTracker = _InMemoryChangeTracker();
    dbHelper = DatabaseHelper.withDependencies(
      databaseProvider: () async => fakeDb,
      changeTracker: changeTracker,
    );
  });

  group('DatabaseHelper dirty tracking', () {
    test('customer insert, update, and delete each mark dirty', () async {
      final customerId = await dbHelper.insertCustomer({
        'name': 'Asha',
        'mobile_number': '9999999999',
        'created_at': '2026-12-14T10:00:00.000',
      });
      expect(await changeTracker.isDirty, isTrue);
      expect(changeTracker.markDirtyCalls, 1);

      await changeTracker.clearDirty();
      await dbHelper.updateCustomer(customerId, {
        'name': 'Asha Devi',
        'mobile_number': '9999999999',
      });
      expect(await changeTracker.isDirty, isTrue);
      expect(changeTracker.markDirtyCalls, 2);

      await changeTracker.clearDirty();
      await dbHelper.deleteCustomer(customerId);
      expect(await changeTracker.isDirty, isTrue);
      expect(changeTracker.markDirtyCalls, 3);
    });

    test('image insert and delete each mark dirty', () async {
      final imageId = await dbHelper.insertImage({
        'customer_id': 1,
        'image_path': 'customer_images/customer_1/img_1.jpg',
        'image_type': 'general',
        'created_at': '2026-12-14T10:05:00.000',
      });
      expect(await changeTracker.isDirty, isTrue);
      expect(changeTracker.markDirtyCalls, 1);

      await changeTracker.clearDirty();
      await dbHelper.deleteImage(imageId);
      expect(await changeTracker.isDirty, isTrue);
      expect(changeTracker.markDirtyCalls, 2);
    });

    test('all read methods do not mark dirty', () async {
      // Seed directly into underlying store without triggering writes
      fakeDb.customers.add({
        'id': 1,
        'name': 'Asha',
        'mobile_number': '9999999999',
        'created_at': '2026-12-14T10:00:00.000',
      });
      fakeDb.images.add({
        'id': 10,
        'customer_id': 1,
        'image_path': 'customer_images/customer_1/img_1.jpg',
        'image_type': 'general',
        'created_at': '2026-12-14T10:05:00.000',
      });

      await dbHelper.getAllCustomers();
      await dbHelper.getTotalCustomerCount();
      await dbHelper.getTotalCustomerCount(searchQuery: 'Asha');
      await dbHelper.getCustomersPaginated(limit: 10, offset: 0);
      await dbHelper.getCustomersPaginated(
        limit: 10,
        offset: 0,
        searchQuery: 'Asha',
      );
      await dbHelper.getCustomerImages(1);
      await dbHelper.getCustomer(1);
      await dbHelper.getCustomerByMobile('9999999999');

      expect(await changeTracker.isDirty, isFalse);
      expect(changeTracker.markDirtyCalls, 0);
    });

    test('failed or zero-row writes do not mark dirty', () async {
      // Zero-row update/delete
      await dbHelper.updateCustomer(999, {'name': 'Missing'});
      await dbHelper.deleteCustomer(999);
      await dbHelper.deleteImage(999);
      expect(await changeTracker.isDirty, isFalse);
      expect(changeTracker.markDirtyCalls, 0);

      // Throwing write
      fakeDb.errorToThrow = StateError('Disk full');
      await expectLater(
        dbHelper.insertCustomer({'name': 'Fail'}),
        throwsStateError,
      );
      await expectLater(
        dbHelper.insertImage({'customer_id': 1}),
        throwsStateError,
      );
      expect(await changeTracker.isDirty, isFalse);
      expect(changeTracker.markDirtyCalls, 0);
    });
  });
}
