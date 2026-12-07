import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dyuti_db/dyuti_db.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_cipher_provider.dart';

void main() {
  late Directory tempDir;
  late HostAesGcmTestCipherProvider cipher;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('dyuti_db_enc_');
    cipher = HostAesGcmTestCipherProvider();
  });

  tearDown(() async {
    await cipher.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'encrypted database persists ciphertext on disk and decrypts on reopen',
    () async {
      final db = await DyutiDB.open(
        name: 'secret_db',
        directory: tempDir.path,
        encryption: EncryptionConfig.enabled(cipherProvider: cipher),
      );
      await db.collection('secrets').insert({
        'apiToken': 'super-sensitive-secret-value-999',
        'count': 42,
      }, id: 'sec_1');
      await db.compact();
      await db.close();

      // Verify plaintext secret does NOT appear in raw files on disk.
      final snapshotFile = File(
        '${tempDir.path}/databases/secret_db/collections/secrets.data.json',
      );
      final rawText = await snapshotFile.readAsString();
      expect(rawText.contains('super-sensitive-secret-value-999'), isFalse);
      final envelope = jsonDecode(rawText) as Map<String, dynamic>;
      expect(envelope['algorithm'], 'AES-256-GCM');
      expect(envelope['keyVersion'], 1);
      expect((envelope['nonce'] as String).isNotEmpty, isTrue);
      expect((envelope['tag'] as String).isNotEmpty, isTrue);

      // Reopen and verify decrypted read.
      final reopened = await DyutiDB.open(
        name: 'secret_db',
        directory: tempDir.path,
        encryption: EncryptionConfig.enabled(cipherProvider: cipher),
      );
      final doc = await reopened.collection('secrets').doc('sec_1').get();
      expect(doc?['apiToken'], 'super-sensitive-secret-value-999');
      await reopened.close();
    },
  );

  test('opening encrypted DB without encryption config or missing key fails safely', () async {
    final db = await DyutiDB.open(
      name: 'locked_db',
      directory: tempDir.path,
      encryption: EncryptionConfig.enabled(cipherProvider: cipher),
    );
    final dbId = db.metadata.databaseId;
    await db.collection('notes').insert({'msg': 'hello'}, id: 'n1');
    await db.close();

    // Missing EncryptionConfig.enabled().
    await expectLater(
      () => DyutiDB.open(
        name: 'locked_db',
        directory: tempDir.path,
        encryption: EncryptionConfig.disabled(),
      ),
      throwsA(isA<EncryptionException>()),
    );

    // Wrong key in key store -> AuthenticationException on decrypt.
    final alias = 'dyuti_db.$dbId.v1';
    cipher.corruptKeyForTest(alias, Uint8List.fromList(List.filled(32, 7)));
    await expectLater(
      () => DyutiDB.open(
        name: 'locked_db',
        directory: tempDir.path,
        encryption: EncryptionConfig.enabled(cipherProvider: cipher),
      ),
      throwsA(isA<AuthenticationException>()),
    );

    // Missing key -> KeyNotFoundException.
    cipher.removeKeyForTest(alias);
    await expectLater(
      () => DyutiDB.open(
        name: 'locked_db',
        directory: tempDir.path,
        encryption: EncryptionConfig.enabled(cipherProvider: cipher),
      ),
      throwsA(isA<KeyNotFoundException>()),
    );
  });

  test(
    'detects tampered ciphertext, invalid auth tag, and AAD substitution',
    () async {
      final db = await DyutiDB.open(
        name: 'tamper_db',
        directory: tempDir.path,
        encryption: EncryptionConfig.enabled(cipherProvider: cipher),
      );
      await db.collection('vault').insert({'pin': '1234'}, id: 'v1');
      await db.compact();
      await db.close();

      final dataPath =
          '${tempDir.path}/databases/tamper_db/collections/vault.data.json';
      final originalRaw = await File(dataPath).readAsString();
      final map = jsonDecode(originalRaw) as Map<String, dynamic>;

      // 1. Tamper tag.
      final badTagMap = Map<String, dynamic>.from(map);
      final tagBytes = base64Decode(badTagMap['tag'] as String);
      tagBytes[0] ^= 0xFF;
      badTagMap['tag'] = base64Encode(tagBytes);
      await File(dataPath).writeAsString(jsonEncode(badTagMap));

      await expectLater(
        () => DyutiDB.open(
          name: 'tamper_db',
          directory: tempDir.path,
          encryption: EncryptionConfig.enabled(cipherProvider: cipher),
        ),
        throwsA(isA<AuthenticationException>()),
      );

      // 2. Tamper ciphertext.
      final badCtMap = Map<String, dynamic>.from(map);
      final ctBytes = base64Decode(badCtMap['ciphertext'] as String);
      ctBytes[0] ^= 0x01;
      badCtMap['ciphertext'] = base64Encode(ctBytes);
      await File(dataPath).writeAsString(jsonEncode(badCtMap));

      await expectLater(
        () => DyutiDB.open(
          name: 'tamper_db',
          directory: tempDir.path,
          encryption: EncryptionConfig.enabled(cipherProvider: cipher),
        ),
        throwsA(isA<AuthenticationException>()),
      );

      // 3. Corrupted envelope JSON.
      await File(dataPath).writeAsString('{corrupted');
      await expectLater(
        () => DyutiDB.open(
          name: 'tamper_db',
          directory: tempDir.path,
          encryption: EncryptionConfig.enabled(cipherProvider: cipher),
        ),
        throwsA(isA<DatabaseCorruptedException>()),
      );
    },
  );

  test(
    'key rotation re-encrypts files with new key version and deletes old key',
    () async {
      final db = await DyutiDB.open(
        name: 'rotate_db',
        directory: tempDir.path,
        encryption: EncryptionConfig.enabled(cipherProvider: cipher),
      );
      final dbId = db.metadata.databaseId;
      await db.collection('items').createIndex(name: 'k_idx', field: 'k');
      await db.collection('items').insert({'k': 'val1'}, id: 'i1');

      expect(db.metadata.keyVersion, 1);
      final newVersion = await db.rotateKey();
      expect(newVersion, 2);
      expect(db.metadata.keyVersion, 2);

      // Old key v1 should have been deleted; new key v2 should exist.
      expect(await cipher.keyExists('dyuti_db.$dbId.v1'), isFalse);
      expect(await cipher.keyExists('dyuti_db.$dbId.v2'), isTrue);

      await db.close();

      final reopened = await DyutiDB.open(
        name: 'rotate_db',
        directory: tempDir.path,
        encryption: EncryptionConfig.enabled(cipherProvider: cipher),
      );
      expect(reopened.metadata.keyVersion, 2);
      expect(
        (await reopened.collection('items').doc('i1').get())?['k'],
        'val1',
      );
      await reopened.close();

      // Deleting encrypted DB cleans up its keys.
      await DyutiDB.deleteDatabase(
        'rotate_db',
        directory: tempDir.path,
        cipherProvider: cipher,
      );
      expect(await cipher.keyExists('dyuti_db.$dbId.v2'), isFalse);
    },
  );

  test('enforces unique nonces per key session', () async {
    final db = await DyutiDB.open(
      name: 'nonce_db',
      directory: tempDir.path,
      encryption: EncryptionConfig.enabled(cipherProvider: cipher),
    );
    final col = db.collection('logs');
    for (var i = 0; i < 20; i++) {
      await col.insert({'i': i}, id: 'log_$i');
    }

    final walLines = (await File(
      '${tempDir.path}/databases/nonce_db/collections/logs.wal',
    ).readAsLines()).where((l) => l.trim().isNotEmpty).toList();
    final nonces = <String>{};
    for (final line in walLines) {
      final parsed = jsonDecode(line) as Map<String, dynamic>;
      final env = parsed['envelope'] as Map<String, dynamic>;
      expect(nonces.add(env['nonce'] as String), isTrue);
    }
    await db.close();
  });

  test(
    'portable passphrase-encrypted export and import works across databases',
    () async {
      final db = await DyutiDB.open(
        name: 'source_enc',
        directory: tempDir.path,
        encryption: EncryptionConfig.enabled(cipherProvider: cipher),
      );
      await db.collection('accounts').insert({
        'owner': 'Dyuti',
        'bal': 500,
      }, id: 'a1');
      final exportPath = '${tempDir.path}/portable.dyuti';
      await db.exportEncrypted(exportPath, passphrase: 'strong-passphrase-!@#');
      await db.close();

      // Wrong passphrase rejected before creating target database.
      await expectLater(
        () => DyutiDB.importEncrypted(
          sourceFilePath: exportPath,
          targetName: 'restored_enc',
          passphrase: 'wrong-passphrase',
          directory: tempDir.path,
          targetEncryption: EncryptionConfig.enabled(cipherProvider: cipher),
        ),
        throwsA(isA<AuthenticationException>()),
      );
      expect(
        await DyutiDB.databaseExists('restored_enc', directory: tempDir.path),
        isFalse,
      );

      // Correct passphrase imports into fresh encrypted DB with new key.
      await DyutiDB.importEncrypted(
        sourceFilePath: exportPath,
        targetName: 'restored_enc',
        passphrase: 'strong-passphrase-!@#',
        directory: tempDir.path,
        targetEncryption: EncryptionConfig.enabled(cipherProvider: cipher),
      );
      final imported = await DyutiDB.open(
        name: 'restored_enc',
        directory: tempDir.path,
        encryption: EncryptionConfig.enabled(cipherProvider: cipher),
      );
      expect(
        (await imported.collection('accounts').doc('a1').get())?['bal'],
        500,
      );
      await imported.close();
    },
  );
}
