import 'dart:convert';
import 'dart:io';

import 'package:dyuti_db/dyuti_db.dart';
import 'package:dyuti_db/src/engine/journal_engine.dart';
import 'package:dyuti_db/src/models/document_metadata.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('dyuti_db_rel_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('crash recovery trims incomplete WAL tail frame and cleans stale temp files', () async {
    final db = await DyutiDB.open(name: 'crash_db', directory: tempDir.path);
    await db.collection('orders').insert({'total': 100}, id: 'o1');
    await db.collection('orders').insert({'total': 200}, id: 'o2');
    await db.close();

    // Simulate interrupted partial WAL append + stale atomic temp file.
    final walFile = File(
      '${tempDir.path}/databases/crash_db/collections/orders.wal',
    );
    await walFile.writeAsString(
      '{"seq":3,"payload":{"seq":3,"op":"put"',
      mode: FileMode.append,
    );
    final staleTmp = File(
      '${tempDir.path}/databases/crash_db/collections/orders.data.json.tmp.123.abc',
    );
    await staleTmp.writeAsString('partial');

    final reopened = await DyutiDB.open(
      name: 'crash_db',
      directory: tempDir.path,
    );
    expect(await staleTmp.exists(), isFalse);
    expect(await reopened.collection('orders').count(), 2);
    expect(
      (await reopened.collection('orders').doc('o2').get())?['total'],
      200,
    );
    await reopened.close();
  });

  test(
    'detects mid-WAL or snapshot corruption without silently wiping data',
    () async {
      final db = await DyutiDB.open(
        name: 'corrupt_db',
        directory: tempDir.path,
      );
      await db.collection('items').insert({'k': 1}, id: 'i1');
      await db.compact();
      await db.close();

      final dataFile = File(
        '${tempDir.path}/databases/corrupt_db/collections/items.data.json',
      );
      final json =
          jsonDecode(await dataFile.readAsString()) as Map<String, dynamic>;
      (json['documents'] as Map)['i1']['data']['k'] = 999; // Checksum mismatch!
      await dataFile.writeAsString(jsonEncode(json));

      await expectLater(
        () => DyutiDB.open(name: 'corrupt_db', directory: tempDir.path),
        throwsA(isA<DatabaseCorruptedException>()),
      );
    },
  );

  test('transactions: atomic commit, rollback on error, and TX WAL crash recovery', () async {
    final db = await DyutiDB.open(name: 'tx_db', directory: tempDir.path);

    // 1. Rollback on exception.
    await expectLater(
      () => db.transaction((tx) async {
        await tx.collection('users').insert({'name': 'John'}, id: 'u1');
        await tx.collection('logs').insert({'action': 'created'}, id: 'l1');
        throw StateError('Abort tx');
      }),
      throwsA(isA<StateError>()),
    );
    expect(await db.hasCollection('users'), isFalse);
    expect(await db.hasCollection('logs'), isFalse);

    // 2. Successful multi-collection commit + read-your-own-writes inside tx.
    await db.transaction((tx) async {
      await tx.collection('users').insert({'name': 'John'}, id: 'u1');
      final inside = await tx.collection('users').getById('u1');
      expect(inside?['name'], 'John');
      await tx.collection('logs').insert({'action': 'user_created'}, id: 'l1');
    });
    expect((await db.collection('users').doc('u1').get())?['name'], 'John');
    expect(
      (await db.collection('logs').doc('l1').get())?['action'],
      'user_created',
    );
    await db.close();

    // 3. Simulate committed TX in tx_wal.log without TX_DONE (crash mid-apply).
    final reopenedForMeta = await DyutiDB.open(
      name: 'tx_db',
      directory: tempDir.path,
    );
    final dbId = reopenedForMeta.metadata.databaseId;
    await reopenedForMeta.close();

    final journal = JournalEngine(
      databaseId: dbId,
      encryptionEnabled: false,
      keyVersion: 0,
    );
    final txWalPath = '${tempDir.path}/databases/tx_db/journal/tx_wal.log';
    final now = DateTime.now().toUtc();
    final rec = DocumentRecord(
      id: 'u2',
      version: 1,
      createdAt: now,
      updatedAt: now,
      data: {'name': 'Recovered'},
    );
    await journal.appendTxEntry(
      txWalPath: txWalPath,
      entry: TxWalEntry(
        stage: TxWalStage.prepare,
        txId: 'tx_crash_1',
        timestamp: now,
        operations: [
          TxStagedOperation(
            collection: 'users',
            frame: CollectionWalFrame(
              seq: 2,
              op: WalOperationType.put,
              docId: 'u2',
              record: rec,
              txId: 'tx_crash_1',
            ),
          ),
        ],
      ),
    );
    await journal.appendTxEntry(
      txWalPath: txWalPath,
      entry: TxWalEntry(
        stage: TxWalStage.commit,
        txId: 'tx_crash_1',
        timestamp: now,
      ),
    );
    // Also append an uncommitted TX_PREPARE that must be discarded.
    await journal.appendTxEntry(
      txWalPath: txWalPath,
      entry: TxWalEntry(
        stage: TxWalStage.prepare,
        txId: 'tx_uncommitted',
        timestamp: now,
        operations: [
          TxStagedOperation(
            collection: 'users',
            frame: CollectionWalFrame(
              seq: 3,
              op: WalOperationType.put,
              docId: 'u3',
              record: rec.copyWith(id: 'u3', data: {'name': 'Ghost'}),
              txId: 'tx_uncommitted',
            ),
          ),
        ],
      ),
    );

    final recovered = await DyutiDB.open(
      name: 'tx_db',
      directory: tempDir.path,
    );
    expect(
      (await recovered.collection('users').doc('u2').get())?['name'],
      'Recovered',
    );
    expect(await recovered.collection('users').doc('u3').get(), isNull);
    await recovered.close();
  });

  test('unique and non-unique indexing, query acceleration, and rebuild after corruption', () async {
    final db = await DyutiDB.open(name: 'idx_db', directory: tempDir.path);
    final users = db.collection('users');
    await users.createIndex(name: 'email_idx', field: 'email', unique: true);
    await users.createIndex(name: 'city_idx', field: 'address.city');

    await users.insert({
      'email': 'a@example.com',
      'address': {'city': 'Kolkata'},
    }, id: 'u1');

    // Unique index violation throws DuplicateDocumentException.
    await expectLater(
      () => users.insert({
        'email': 'a@example.com',
        'address': {'city': 'Delhi'},
      }, id: 'u2'),
      throwsA(isA<DuplicateDocumentException>()),
    );

    await users.insert({
      'email': 'b@example.com',
      'address': {'city': 'Kolkata'},
    }, id: 'u2');

    expect(await users.validateIndexes(), isTrue);
    expect(
      (await users.where('email').equals('b@example.com').first())?.id,
      'u2',
    );
    expect(
      (await users.where('address.city').equals('Kolkata').get()).length,
      2,
    );
    await db.close();

    // Corrupt index file on disk and verify automatic/manual rebuild from documents.
    final idxFile = File(
      '${tempDir.path}/databases/idx_db/indexes/users__email_idx.idx.json',
    );
    await idxFile.writeAsString('{corrupted index!');

    final reopened = await DyutiDB.open(
      name: 'idx_db',
      directory: tempDir.path,
    );
    expect(await reopened.collection('users').validateIndexes(), isTrue);
    expect(
      (await reopened
              .collection('users')
              .where('email')
              .equals('a@example.com')
              .first())
          ?.id,
      'u1',
    );
    await reopened.close();
  });

  test(
    'backup, verify, corrupted backup rejection, and atomic restore',
    () async {
      final db = await DyutiDB.open(name: 'bkp_src', directory: tempDir.path);
      await db.collection('notes').insert({'text': 'important'}, id: 'n1');

      final dbBackupDir = '${tempDir.path}/backups/full_bkp';
      final colBackupDir = '${tempDir.path}/backups/col_bkp';
      await db.backup(dbBackupDir);
      await db.collection('notes').backup(colBackupDir);
      await db.close();

      final verifyOk = await DyutiDB.verifyBackup(dbBackupDir);
      expect(verifyOk.valid, isTrue);

      // Restore full DB under a new name.
      await DyutiDB.restore(
        backupDir: dbBackupDir,
        targetName: 'bkp_restored',
        directory: tempDir.path,
      );
      final restoredDb = await DyutiDB.open(
        name: 'bkp_restored',
        directory: tempDir.path,
      );
      expect(
        (await restoredDb.collection('notes').doc('n1').get())?['text'],
        'important',
      );

      // Restore collection backup into another collection name.
      await restoredDb.restoreCollection(
        colBackupDir,
        targetCollectionName: 'notes_copy',
      );
      expect(
        (await restoredDb.collection('notes_copy').doc('n1').get())?['text'],
        'important',
      );
      await restoredDb.close();

      // Tamper backup file and verify restore refuses to overwrite/restore.
      final bkpDataFile = File('$dbBackupDir/collections/notes.data.json');
      await bkpDataFile.writeAsString('tampered!');
      final verifyBad = await DyutiDB.verifyBackup(dbBackupDir);
      expect(verifyBad.valid, isFalse);

      await expectLater(
        () => DyutiDB.restore(
          backupDir: dbBackupDir,
          targetName: 'bkp_restored',
          directory: tempDir.path,
          overwrite: true,
        ),
        throwsA(isA<DatabaseCorruptedException>()),
      );
    },
  );

  test('concurrency: parallel reads, writes, multiple handles, and duplicate concurrent inserts', () async {
    final h1 = await DyutiDB.open(name: 'conc_db', directory: tempDir.path);
    final h2 = await DyutiDB.open(name: 'conc_db', directory: tempDir.path);

    // Concurrent writes across two handles.
    await Future.wait([
      for (var i = 0; i < 25; i++)
        (i.isEven ? h1 : h2).collection('items').insert({'i': i}, id: 'id_$i'),
    ]);

    // Concurrent reads.
    final counts = await Future.wait([
      for (var i = 0; i < 10; i++)
        (i.isEven ? h1 : h2).collection('items').count(),
    ]);
    expect(counts, everyElement(25));

    // Concurrent duplicate inserts: exactly 1 succeeds, 1 throws DuplicateDocumentException.
    var successes = 0;
    var duplicates = 0;
    await Future.wait([
      h1
          .collection('items')
          .insert({'dup': 1}, id: 'race_id')
          .then((_) {
            successes++;
          })
          .catchError((Object e) {
            if (e is DuplicateDocumentException) duplicates++;
          }),
      h2
          .collection('items')
          .insert({'dup': 2}, id: 'race_id')
          .then((_) {
            successes++;
          })
          .catchError((Object e) {
            if (e is DuplicateDocumentException) duplicates++;
          }),
    ]);
    expect(successes, 1);
    expect(duplicates, 1);

    // Closing h1 keeps h2 operational until h2 closes.
    await h1.close();
    expect(await h2.collection('items').count(), 26);
    await h2.close();
  });
}
