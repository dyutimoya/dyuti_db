import 'dart:io';

import 'package:dyuti_db/dyuti_db.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;
  late DyutiDatabase db;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('dyuti_db_crud_');
    db = await DyutiDB.open(name: 'crud_db', directory: tempDir.path);
  });

  tearDown(() async {
    if (!db.isClosed) await db.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('full CRUD lifecycle with custom and generated IDs', () async {
    final users = db.collection('users');

    // Auto-generated ID.
    final s1 = await users.insert({
      'name': 'John',
      'age': 25,
      'active': true,
      'score': 98.5,
      'bio': null,
      'tags': ['dart', 'flutter'],
      'address': {
        'city': 'Kolkata',
        'coords': [22.57, 88.36],
      },
    });
    expect(s1.id, isNotEmpty);
    expect(s1.version, 1);

    // Custom ID.
    final s2 = await users.insert({'name': 'Alex', 'age': 30}, id: 'user_002');
    expect(s2.id, 'user_002');

    // Duplicate ID rejected.
    expect(
      () => users.insert({'name': 'Clone'}, id: 'user_002'),
      throwsA(isA<DuplicateDocumentException>()),
    );

    // Read all & read by ID.
    final all = await users.get();
    expect(all.length, 2);
    expect(await users.count(), 2);
    expect(await users.exists('user_002'), isTrue);
    expect(await users.exists('missing'), isFalse);

    final alex = await users.doc('user_002').get();
    expect(alex?['name'], 'Alex');
    expect(await users.doc('missing').get(), isNull);

    // Update merges top-level fields and increments version.
    final updated = await users.doc('user_002').update({'age': 31});
    expect(updated['name'], 'Alex');
    expect(updated['age'], 31);
    expect(updated.version, 2);

    // Replace overwrites entire document data.
    final replaced = await users.doc('user_002').replace({'only': 'new'});
    expect(replaced.data.containsKey('name'), isFalse);
    expect(replaced['only'], 'new');
    expect(replaced.version, 3);

    // Upsert inserts when missing and updates when present.
    final upsertedNew = await users.upsert('user_003', {'name': 'Maya'});
    expect(upsertedNew.version, 1);
    final upsertedExisting = await users.upsert('user_003', {
      'name': 'Maya R.',
    });
    expect(upsertedExisting.version, 2);
    expect(upsertedExisting['name'], 'Maya R.');

    // Delete and missing document errors.
    await users.doc('user_002').delete();
    expect(await users.exists('user_002'), isFalse);
    expect(
      () => users.doc('user_002').delete(),
      throwsA(isA<DocumentNotFoundException>()),
    );
    expect(
      () => users.doc('user_002').update({'x': 1}),
      throwsA(isA<DocumentNotFoundException>()),
    );
    expect(
      () => users.doc('user_002').replace({'x': 1}),
      throwsA(isA<DocumentNotFoundException>()),
    );
    expect(await users.doc('user_002').deleteIfExists(), isFalse);
  });

  test('bulk insertMany, updateMany, deleteMany, and clear', () async {
    final items = db.collection('items');
    final inserted = await items.insertMany([
      {'category': 'book', 'price': 10},
      {'category': 'book', 'price': 20},
      {'category': 'tech', 'price': 100},
    ]);
    expect(inserted.length, 3);

    final updatedCount = await items.updateMany({
      'onSale': true,
    }, where: items.where('category').equals('book'));
    expect(updatedCount, 2);

    final onSale = await items.where('onSale').equals(true).get();
    expect(onSale.length, 2);

    final deletedCount = await items.deleteMany(
      where: items.where('price').lessThan(50),
    );
    expect(deletedCount, 2);
    expect(await items.count(), 1);

    await items.clear();
    expect(await items.count(), 0);
  });

  test(
    'validates JSON types, NaN/Infinity, invalid IDs, and snapshot isolation',
    () async {
      final col = db.collection('validation');

      expect(
        () => col.insert({'bad': double.nan}),
        throwsA(isA<InvalidDocumentException>()),
      );
      expect(
        () => col.insert({'bad': double.infinity}),
        throwsA(isA<InvalidDocumentException>()),
      );
      expect(
        () => col.insert({'bad': DateTime.now()}),
        throwsA(isA<InvalidDocumentException>()),
      );
      expect(
        () => col.insert({'ok': true}, id: '../bad'),
        throwsA(isA<InvalidDocumentException>()),
      );
      expect(
        () => col.insert({'ok': true}, id: 'a/b'),
        throwsA(isA<InvalidDocumentException>()),
      );

      // Caller mutation of returned snapshot must not mutate stored document.
      final mutableInput = <String, dynamic>{
        'nested': {'k': 'v1'},
      };
      await col.insert(mutableInput, id: 'iso1');
      (mutableInput['nested'] as Map)['k'] = 'mutated_input';

      final snap = await col.doc('iso1').get();
      expect((snap!['nested'] as Map)['k'], 'v1');
      (snap['nested'] as Map)['k'] = 'mutated_snap';

      final snap2 = await col.doc('iso1').get();
      expect((snap2!['nested'] as Map)['k'], 'v1');
    },
  );
}
