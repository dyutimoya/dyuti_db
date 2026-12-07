import 'dart:io';

import 'package:dyuti_db/dyuti_db.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;
  late DyutiDatabase db;
  late DyutiCollection users;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('dyuti_db_query_');
    db = await DyutiDB.open(name: 'query_db', directory: tempDir.path);
    users = db.collection('users');

    await users.insertManyWithIds([
      (
        id: 'u1',
        data: {
          'name': 'Alice',
          'age': 28,
          'active': true,
          'role': 'admin',
          'bio': null,
          'tags': ['dart', 'security'],
          'address': {'city': 'Kolkata', 'zip': 700001},
        },
      ),
      (
        id: 'u2',
        data: {
          'name': 'Bob',
          'age': 17,
          'active': true,
          'role': 'member',
          'tags': ['flutter'],
          'address': {'city': 'Delhi', 'zip': 110001},
        },
      ),
      (
        id: 'u3',
        data: {
          'name': 'Charlie',
          'age': 35.0,
          'active': false,
          'role': 'moderator',
          'bio': 'Engineer',
          'tags': ['systems', 'dart'],
          'address': {'city': 'Kolkata', 'zip': 700002},
        },
      ),
      (
        id: 'u4',
        data: {
          'name': 'Diana',
          'age': 22,
          'active': true,
          'role': 'member',
          'bio': 'Designer',
          'tags': ['ui'],
          'address': {'city': 'Mumbai', 'zip': 400001},
        },
      ),
    ]);
  });

  tearDown(() async {
    if (!db.isClosed) await db.close();
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  test('comparison, nested fields, sorting, and pagination', () async {
    final adults = await users
        .where('age')
        .greaterThan(18)
        .where('active')
        .equals(true)
        .orderBy('name')
        .limit(1)
        .offset(1)
        .get();

    expect(adults.length, 1);
    expect(adults.first['name'], 'Diana');

    final kolkata = await users
        .where('address.city')
        .equals('Kolkata')
        .orderBy('age', descending: true)
        .get();
    expect(kolkata.map((d) => d.id).toList(), ['u3', 'u1']);

    // Cross-numeric int/double equality & bounds.
    expect((await users.where('age').equals(35).first())?.id, 'u3');
    expect(await users.where('age').greaterThanOrEqual(28).count(), 2);
    expect(await users.where('age').lessThan(28).count(), 2);
    expect(await users.where('age').lessThanOrEqual(22).count(), 2);
    expect(await users.where('role').notEquals('member').count(), 2);
  });

  test('string and array operators', () async {
    expect((await users.where('name').startsWith('Ch').get()).length, 1);
    expect((await users.where('name').endsWith('ce').get()).length, 1);
    expect(
      (await users.where('name').contains('li').get()).length,
      2,
    ); // Alice, Charlie

    expect(
      (await users.where('tags').arrayContains('dart').orderBy('name').get())
          .map((d) => d.id),
      ['u1', 'u3'],
    );
    expect(
      (await users.where('address.city').inList([
        'Delhi',
        'Mumbai',
      ]).get()).length,
      2,
    );
    expect(
      (await users.where('address.city').notInList(['Kolkata']).get()).length,
      2,
    );
  });

  test('distinguishes missing fields from explicit null values', () async {
    // u1 has explicit 'bio': null; u2 has NO 'bio' key at all.
    final explicitNull = await users.where('bio').isNull().get();
    expect(explicitNull.map((d) => d.id).toList(), ['u1']);

    final missing = await users.where('bio').isMissing().get();
    expect(missing.map((d) => d.id).toList(), ['u2']);

    final nullOrMissing = await users
        .where('bio')
        .isNullOrMissing()
        .orderBy('name')
        .get();
    expect(nullOrMissing.map((d) => d.id).toList(), ['u1', 'u2']);

    final notNull = await users.where('bio').isNotNull().get();
    expect(notNull.map((d) => d.id).toSet(), {'u3', 'u4'});

    final present = await users.where('bio').isPresent().get();
    expect(present.map((d) => d.id).toSet(), {'u1', 'u3', 'u4'});
  });

  test('AND and OR grouped conditions', () async {
    final res = await users
        .where('role')
        .equals('admin')
        .or((q) => q.where('age').lessThan(20).where('active').equals(true))
        .orderBy('name')
        .get();
    expect(res.map((d) => d.id).toList(), ['u1', 'u2']);

    final orWhereRes = await users
        .where('role')
        .equals('admin')
        .orWhere('role')
        .equals('moderator')
        .orderBy('name')
        .get();
    expect(orWhereRes.map((d) => d.id).toList(), ['u1', 'u3']);
  });

  test('invalid query parameters throw InvalidQueryException', () {
    expect(() => users.where(''), throwsA(isA<InvalidQueryException>()));
    expect(
      () => users.query().limit(-1),
      throwsA(isA<InvalidQueryException>()),
    );
    expect(
      () => users.query().offset(-5),
      throwsA(isA<InvalidQueryException>()),
    );
    expect(
      () => users.where('age').greaterThan(double.nan),
      throwsA(isA<InvalidQueryException>()),
    );
  });
}
