import 'dart:io';

import 'package:dyuti_db/dyuti_db.dart';

import '../test/helpers/test_cipher_provider.dart';

/// Genuine performance & storage benchmark for DyutiDB across 1k, 10k, and
/// 100k documents, measuring insert, read, update, delete, indexed/unindexed
/// query latency, RSS memory footprint, disk size, and encryption overhead.
Future<void> main() async {
  stdout.writeln('DyutiDB Benchmark');
  stdout.writeln('Platform: ${Platform.operatingSystem} ${Platform.version}');
  stdout.writeln(
    '------------------------------------------------------------',
  );

  for (final count in [1000, 10000, 100000]) {
    await _runScaleBenchmark(count);
  }

  // Measure encryption overhead at 1,000 documents (bulk + single-doc).
  await _runEncryptionOverheadBenchmark(1000);
}

Future<void> _runScaleBenchmark(int docCount) async {
  final dir = await Directory.systemTemp.createTemp('dyuti_bench_${docCount}_');
  try {
    final db = await DyutiDB.open(
      name: 'bench_$docCount',
      directory: dir.path,
      cache: const CacheConfig(
        walCheckpointThreshold: 5000,
        walMaxBytes: 16 * 1024 * 1024,
      ),
    );
    final col = db.collection('users');
    await col.createIndex(name: 'age_idx', field: 'age');

    final rssStart = ProcessInfo.currentRss;

    // 1. Bulk insert (batched in chunks of 1,000 to mirror realistic ingestion).
    final insertSw = Stopwatch()..start();
    const batchSize = 1000;
    for (var base = 0; base < docCount; base += batchSize) {
      final end = (base + batchSize) > docCount ? docCount : (base + batchSize);
      final batch = <({String? id, Map<String, dynamic> data})>[
        for (var i = base; i < end; i++)
          (
            id: 'u_$i',
            data: {
              'name': 'User $i',
              'age': 18 + (i % 60),
              'active': i % 2 == 0,
              'address': {'city': i % 3 == 0 ? 'Kolkata' : 'Delhi'},
            },
          ),
      ];
      await col.insertManyWithIds(batch);
    }
    insertSw.stop();

    // 2. Point reads (sample 500 random/strided IDs).
    final readSw = Stopwatch()..start();
    final readSample = docCount < 500 ? docCount : 500;
    final stride = docCount ~/ readSample;
    for (var i = 0; i < readSample; i++) {
      await col.doc('u_${i * stride}').get();
    }
    readSw.stop();

    // 3. Single-document incremental updates (sample 200 docs via WAL).
    final updateSw = Stopwatch()..start();
    const updateSample = 200;
    for (var i = 0; i < updateSample; i++) {
      await col.doc('u_${i * stride}').update({'updated': true});
    }
    updateSw.stop();

    // 4. Indexed query & unindexed query.
    final indexedQuerySw = Stopwatch()..start();
    final indexedRes = await col
        .where('age')
        .greaterThanOrEqual(65)
        .limit(50)
        .get();
    indexedQuerySw.stop();

    final scanQuerySw = Stopwatch()..start();
    final scanRes = await col
        .where('address.city')
        .equals('Kolkata')
        .where('active')
        .equals(true)
        .limit(50)
        .get();
    scanQuerySw.stop();

    // 5. Incremental deletes (sample 200 docs).
    final deleteSw = Stopwatch()..start();
    for (var i = 0; i < updateSample; i++) {
      await col.doc('u_${i * stride}').delete();
    }
    deleteSw.stop();

    await db.compact();
    final rssEnd = ProcessInfo.currentRss;
    await db.close();

    final diskBytes = await _directorySize(dir);

    stdout.writeln('Scale: $docCount documents');
    stdout.writeln(
      '  Bulk Insert ($docCount): ${insertSw.elapsedMilliseconds} ms',
    );
    stdout.writeln(
      '  Point Reads ($readSample docs): ${readSw.elapsedMilliseconds} ms '
      '(${(readSw.elapsedMicroseconds / readSample).toStringAsFixed(1)} us/doc)',
    );
    stdout.writeln(
      '  Incremental Updates ($updateSample docs): ${updateSw.elapsedMilliseconds} ms '
      '(${(updateSw.elapsedMicroseconds / updateSample).toStringAsFixed(1)} us/doc)',
    );
    stdout.writeln(
      '  Incremental Deletes ($updateSample docs): ${deleteSw.elapsedMilliseconds} ms '
      '(${(deleteSw.elapsedMicroseconds / updateSample).toStringAsFixed(1)} us/doc)',
    );
    stdout.writeln(
      '  Indexed Range Query (found ${indexedRes.length}): ${indexedQuerySw.elapsedMicroseconds} us',
    );
    stdout.writeln(
      '  Full-Scan Nested Query (found ${scanRes.length}): ${scanQuerySw.elapsedMilliseconds} ms',
    );
    stdout.writeln(
      '  RSS Delta: ${((rssEnd - rssStart) / (1024 * 1024)).toStringAsFixed(2)} MB '
      '(Current RSS: ${(rssEnd / (1024 * 1024)).toStringAsFixed(2)} MB)',
    );
    stdout.writeln(
      '  Disk Footprint: ${(diskBytes / 1024).toStringAsFixed(1)} KB',
    );
    stdout.writeln('');
  } finally {
    if (await dir.exists()) await dir.delete(recursive: true);
  }
}

Future<void> _runEncryptionOverheadBenchmark(int docCount) async {
  final plainDir = await Directory.systemTemp.createTemp('dyuti_plain_');
  final encDir = await Directory.systemTemp.createTemp('dyuti_enc_');
  final cipher = HostAesGcmTestCipherProvider();

  try {
    final plainDb = await DyutiDB.open(name: 'plain', directory: plainDir.path);
    final encDb = await DyutiDB.open(
      name: 'enc',
      directory: encDir.path,
      encryption: EncryptionConfig.enabled(cipherProvider: cipher),
    );

    final plainSw = Stopwatch()..start();
    for (var i = 0; i < docCount; i++) {
      await plainDb.collection('items').insert({'i': i, 'text': 'sample_$i'});
    }
    await plainDb.compact();
    plainSw.stop();

    final encSw = Stopwatch()..start();
    for (var i = 0; i < docCount; i++) {
      await encDb.collection('items').insert({'i': i, 'text': 'sample_$i'});
    }
    await encDb.compact();
    encSw.stop();

    await plainDb.close();
    await encDb.close();

    final plainSize = await _directorySize(plainDir);
    final encSize = await _directorySize(encDir);

    stdout.writeln(
      'Encryption Overhead ($docCount individual WAL inserts + compact, '
      'host AES-256-GCM worker):',
    );
    stdout.writeln(
      '  Unencrypted: ${plainSw.elapsedMilliseconds} ms, ${(plainSize / 1024).toStringAsFixed(1)} KB',
    );
    stdout.writeln(
      '  Encrypted:   ${encSw.elapsedMilliseconds} ms, ${(encSize / 1024).toStringAsFixed(1)} KB',
    );
  } finally {
    await cipher.dispose();
    if (await plainDir.exists()) await plainDir.delete(recursive: true);
    if (await encDir.exists()) await encDir.delete(recursive: true);
  }
}

Future<int> _directorySize(Directory dir) async {
  var total = 0;
  await for (final entity in dir.list(recursive: true, followLinks: false)) {
    if (entity is File) {
      total += await entity.length();
    }
  }
  return total;
}
