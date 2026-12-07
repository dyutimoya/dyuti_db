import 'dart:io';

import 'package:dyuti_db/dyuti_db.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('dyuti_db_cols_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'create, list, rename, drop collections and handle duplicates',
    () async {
      final db = await DyutiDB.open(name: 'cols_db', directory: tempDir.path);

      await db.createCollection('users');
      await db.createCollection('products');
      expect(await db.listCollections(), equals(['products', 'users']));
      expect(await db.hasCollection('users'), isTrue);

      expect(
        () => db.createCollection('users'),
        throwsA(isA<CollectionAlreadyExistsException>()),
      );

      await db.collection('users').insert({'name': 'Alice'}, id: 'u1');
      await db.renameCollection('users', 'members');
      expect(await db.hasCollection('users'), isFalse);
      expect(await db.hasCollection('members'), isTrue);
      expect(
        (await db.collection('members').doc('u1').get())?['name'],
        'Alice',
      );

      await db.collection('products').dropCollection();
      expect(await db.hasCollection('products'), isFalse);

      expect(
        () => db.deleteCollection('products'),
        throwsA(isA<CollectionNotFoundException>()),
      );

      await db.close();
    },
  );

  test(
    'LRU collection cache evicts idle collections beyond configured limit',
    () async {
      final db = await DyutiDB.open(
        name: 'lru_db',
        directory: tempDir.path,
        cache: const CacheConfig(maxCachedCollections: 2),
      );

      for (final name in ['c1', 'c2', 'c3', 'c4']) {
        await db.collection(name).insert({'col': name}, id: 'd1');
      }

      expect(db.cachedCollectionCount, 2);

      // Evicted collections reload seamlessly from disk when accessed again.
      expect((await db.collection('c1').doc('d1').get())?['col'], 'c1');
      expect(db.cachedCollectionCount, 2);
      await db.close();
    },
  );
}
