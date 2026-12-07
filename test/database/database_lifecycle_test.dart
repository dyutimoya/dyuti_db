import 'dart:io';

import 'package:dyuti_db/dyuti_db.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('dyuti_db_lifecycle_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('create, list, open, close, and delete multiple databases', () async {
    await DyutiDB.createDatabase('alpha', directory: tempDir.path);
    await DyutiDB.createDatabase('beta', directory: tempDir.path);

    expect(
      await DyutiDB.listDatabases(directory: tempDir.path),
      equals(['alpha', 'beta']),
    );
    expect(
      await DyutiDB.databaseExists('alpha', directory: tempDir.path),
      isTrue,
    );

    expect(
      () => DyutiDB.createDatabase('alpha', directory: tempDir.path),
      throwsA(isA<DatabaseAlreadyExistsException>()),
    );

    final dbAlpha = await DyutiDB.open(name: 'alpha', directory: tempDir.path);
    final dbBeta = await DyutiDB.open(name: 'beta', directory: tempDir.path);

    await dbAlpha.collection('items').insert({'v': 1}, id: 'i1');
    await dbBeta.collection('items').insert({'v': 2}, id: 'i1');

    expect((await dbAlpha.collection('items').doc('i1').get())?['v'], 1);
    expect((await dbBeta.collection('items').doc('i1').get())?['v'], 2);

    await dbAlpha.close();
    expect(dbAlpha.isClosed, isTrue);
    expect(() => dbAlpha.listCollections(), throwsA(isA<StorageException>()));

    // Cannot delete open database.
    expect(
      () => DyutiDB.deleteDatabase('beta', directory: tempDir.path),
      throwsA(isA<StorageException>()),
    );

    await dbBeta.close();
    await DyutiDB.deleteDatabase('alpha', directory: tempDir.path);
    await DyutiDB.deleteDatabase('beta', directory: tempDir.path);

    expect(await DyutiDB.listDatabases(directory: tempDir.path), isEmpty);
    expect(
      () => DyutiDB.deleteDatabase('alpha', directory: tempDir.path),
      throwsA(isA<DatabaseNotFoundException>()),
    );
  });

  test(
    'open with createIfMissing=false throws DatabaseNotFoundException',
    () async {
      expect(
        () => DyutiDB.open(
          name: 'non_existent',
          directory: tempDir.path,
          createIfMissing: false,
        ),
        throwsA(isA<DatabaseNotFoundException>()),
      );
    },
  );

  test('data persists cleanly across close and reopen', () async {
    final db1 = await DyutiDB.open(name: 'persist_db', directory: tempDir.path);
    await db1.collection('users').insert({
      'name': 'Dyuti',
      'age': 28,
    }, id: 'u1');
    await db1.close();

    final db2 = await DyutiDB.open(name: 'persist_db', directory: tempDir.path);
    final snap = await db2.collection('users').doc('u1').get();
    expect(snap, isNotNull);
    expect(snap!['name'], 'Dyuti');
    expect(snap['age'], 28);
    await db2.close();
  });

  test(
    'schema migrations upgrade data safely and roll back on failure',
    () async {
      final dbV1 = await DyutiDB.open(
        name: 'mig_db',
        directory: tempDir.path,
        schemaVersion: 1,
      );
      await dbV1.collection('users').insert({
        'first': 'Ada',
        'last': 'Lovelace',
      }, id: 'u1');
      await dbV1.close();

      // Failing migration from v1 -> v2 must roll back cleanly.
      await expectLater(
        () => DyutiDB.open(
          name: 'mig_db',
          directory: tempDir.path,
          schemaVersion: 2,
          migrations: [
            Migration(
              fromVersion: 1,
              toVersion: 2,
              migrate: (ctx) async {
                await ctx.writeAllDocuments('users', {
                  'u1': {'broken': true},
                });
                throw StateError('Simulated migration crash');
              },
            ),
          ],
        ),
        throwsA(isA<StorageException>()),
      );

      // Reopen at v1 and verify original data was preserved.
      final recovered = await DyutiDB.open(
        name: 'mig_db',
        directory: tempDir.path,
        schemaVersion: 1,
      );
      final orig = await recovered.collection('users').doc('u1').get();
      expect(orig?['first'], 'Ada');
      expect(orig?.data.containsKey('broken'), isFalse);
      await recovered.close();

      // Successful migration v1 -> v2.
      final dbV2 = await DyutiDB.open(
        name: 'mig_db',
        directory: tempDir.path,
        schemaVersion: 2,
        migrations: [
          Migration(
            fromVersion: 1,
            toVersion: 2,
            migrate: (ctx) async {
              final docs = await ctx.readAllDocuments('users');
              for (final entry in docs.entries) {
                entry.value['fullName'] =
                    '${entry.value['first']} ${entry.value['last']}';
              }
              await ctx.writeAllDocuments('users', docs);
            },
          ),
        ],
      );
      expect(dbV2.metadata.schemaVersion, 2);
      final upgraded = await dbV2.collection('users').doc('u1').get();
      expect(upgraded?['fullName'], 'Ada Lovelace');
      await dbV2.close();
    },
  );

  test('rejects invalid database names', () async {
    expect(
      () => DyutiDB.createDatabase('../escape', directory: tempDir.path),
      throwsA(isA<StorageException>()),
    );
  });
}
