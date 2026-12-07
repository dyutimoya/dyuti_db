# DyutiDB

**Your data. Your device. Your control.**

DyutiDB is an independent, encrypted, offline-first, JSON-based document database for Flutter and Dart applications. It provides local document storage, collections, fluent querying, secondary indexing, write-ahead logging, crash recovery, ACID multi-collection transactions, and AES-256-GCM encryption backed by native Android Keystore and iOS Keychain + CryptoKit—without relying on SQLite, Hive, Isar, ObjectBox, Sembast, Realm, or third-party crypto packages.

---

## Features

- **Pure Dart Database Engine**: Built from scratch with zero external database or encryption package dependencies.
- **Native AES-256-GCM Encryption**: Authenticated encryption via Android Keystore (`AES/GCM/NoPadding`) and iOS Keychain + Apple `CryptoKit`, with AAD context binding and key rotation.
- **Incremental Write-Ahead Logging (WAL)**: O(1) append-only WAL frames for mutations, avoiding full-collection rewrites on small changes, with automatic and manual snapshot compaction.
- **Crash Recovery**: Idempotent recovery on `DyutiDB.open()` cleans stale temp files, trims incomplete tail frames, replays committed multi-collection transactions, and never silently discards corrupted data.
- **Fluent Query Engine**: Comparison, string, array, null vs. missing field operators, dotted nested paths, `AND`/`OR` groups, multi-field sorting, `offset`/`limit` pagination, `count`, and `first`.
- **Secondary Indexing**: Single-field and nested-field indexes, unique constraints, query acceleration, and automatic rebuild from collection documents.
- **ACID Transactions**: Multi-collection transactions with read-your-own-writes, rollback on exception, and two-phase WAL durability.
- **Backup, Restore & Portable Export**: Checksum-verified database/collection backups, atomic restores, and passphrase-protected PBKDF2-HMAC-SHA256 portable exports.
- **Schema Migrations**: Versioned upgrades with automatic pre-migration safety backups and rollback on failure.
- **LRU Memory Management**: Lazy collection loading and configurable LRU collection cache eviction.

---

## Requirements

- **Dart SDK**: `>= 3.13.5` (compatible with Flutter `>= 3.3.0`, tested on Flutter `3.47.6`)
- **Android**: `minSdk = 24` (Android 7.0+)
- **iOS**: `iOS 15.0+` (CryptoKit + Keychain)

---

## Supported Platforms

| Platform | Storage Engine | Native Key Store & AES-256-GCM | Verification Status |
| --- | --- | --- | --- |
| **Android** | Supported | `AndroidKeyStore` + `javax.crypto` (`DyutiDbPlugin.kt`) | Build & unit test checked on host; on-device Android Keystore integration test requires Android emulator/device |
| **iOS** | Supported | iOS Keychain + `CryptoKit` (`DyutiDbPlugin.swift`) | Code implemented; requires macOS/Xcode/iOS device to compile and test natively |
| **Pure Dart / Host Tests** | Supported (with explicit `directory`) | Requires a custom `CipherProvider` if encryption is enabled | Verified with 31 automated tests + benchmark on `linux_x64` |

---

## Installation

Add `dyuti_db` to your `pubspec.yaml`:

```yaml
dependencies:
  dyuti_db: ^0.1.0
```

Then run:

```bash
flutter pub get
```

---

## Initialization

```dart
import 'package:dyuti_db/dyuti_db.dart';

final db = await DyutiDB.open(
  name: 'my_database',
  encryption: EncryptionConfig.enabled(),
);
```

To use an unencrypted database (for non-sensitive local caches):

```dart
final db = await DyutiDB.open(
  name: 'cache_db',
  encryption: EncryptionConfig.disabled(),
);
```

Optional parameters on `DyutiDB.open`:
- `directory`: Custom root directory (defaults to Android `filesDir/dyuti_db` or iOS `Application Support/dyuti_db`).
- `cache`: `CacheConfig(maxCachedCollections: 16, walCheckpointThreshold: 500, walMaxBytes: 2 * 1024 * 1024)`.
- `schemaVersion` and `migrations`: Schema migration configuration.
- `createIfMissing`: Set `false` to throw `DatabaseNotFoundException` if missing.

---

## Database Management

```dart
// Create explicitly without opening
await DyutiDB.createDatabase(
  'my_database',
  encryption: EncryptionConfig.enabled(),
);

// List all databases
final databases = await DyutiDB.listDatabases();

// Open and close
final db = await DyutiDB.open(
  name: 'my_database',
  encryption: EncryptionConfig.enabled(),
);
await db.close();

// Delete permanently (also removes Keystore/Keychain keys)
await DyutiDB.deleteDatabase('my_database');
```

---

## Collection Management

```dart
final users = db.collection('users');

await db.createCollection('products');
final collections = await db.listCollections();
await db.renameCollection('products', 'catalog');
await db.deleteCollection('catalog');
```

---

## Document Operations

```dart
// Insert with auto-generated ID
final inserted = await users.insert({
  'name': 'John',
  'age': 25,
  'active': true,
});

// Insert with custom ID
await users.insert(
  {'name': 'Alex', 'age': 30, 'address': {'city': 'Kolkata'}},
  id: 'user_002',
);

// Bulk insert
await users.insertMany([
  {'name': 'Maya', 'age': 22},
  {'name': 'Rohan', 'age': 34},
]);

// Read
final allUsers = await users.get();
final user = await users.doc('user_002').get();
final exists = await users.exists('user_002');
final total = await users.count();

// Partial update (merges top-level fields)
await users.doc('user_002').update({'age': 31});

// Bulk update
await users.updateMany(
  {'verified': true},
  where: users.where('age').greaterThanOrEqual(18),
);

// Full replacement & upsert
await users.doc('user_002').replace({'name': 'Alex R.', 'age': 31});
await users.upsert('user_003', {'name': 'Neha', 'age': 27});

// Delete
await users.doc('user_002').delete();
await users.deleteIfExists('user_999');
await users.deleteMany(where: users.where('active').equals(false));
await users.clear();
await users.dropCollection();
```

---

## Query Examples

```dart
final results = await db
    .collection('users')
    .where('age')
    .greaterThan(18)
    .where('active')
    .equals(true)
    .orderBy('name')
    .limit(20)
    .offset(0)
    .get();

// Nested fields & OR conditions
final matched = await db
    .collection('users')
    .where('address.city')
    .equals('Kolkata')
    .or((q) => q.where('role').equals('admin').where('active').equals(true))
    .orderBy('age', descending: true)
    .get();

// Missing fields vs explicit null values
final explicitNulls = await db.collection('users').where('bio').isNull().get();
final missingFields = await db.collection('users').where('bio').isMissing().get();
final firstUser = await db.collection('users').where('age').greaterThan(21).first();
final adultCount = await db.collection('users').where('age').greaterThanOrEqual(18).count();
```

Supported operators:
- **Comparison**: `equals`, `notEquals`, `greaterThan`, `greaterThanOrEqual`, `lessThan`, `lessThanOrEqual`
- **String**: `contains`, `startsWith`, `endsWith`
- **Null / Presence**: `isNull`, `isNotNull`, `isMissing`, `isPresent`, `isNullOrMissing`
- **Array / Set**: `arrayContains`, `inList`, `notInList`

---

## Encryption

When `EncryptionConfig.enabled()` is set:
- Every collection snapshot, incremental WAL frame, multi-collection transaction WAL record, and persisted index file is encrypted with **AES-256-GCM** using a unique 96-bit nonce and 128-bit authentication tag.
- Every envelope binds Additional Authenticated Data (`aadContext`) to the database ID, artifact scope, and collection/sequence number, rejecting ciphertext substitution.
- Decryption never returns plaintext before GCM authentication verification succeeds.
- See [docs/ENCRYPTION.md](docs/ENCRYPTION.md) for envelope format and details.

---

## Secure Key Management

- Keys are generated and stored exclusively inside **Android Keystore** (`AndroidKeyStore`) on Android and **Keychain** (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) on iOS.
- Raw keys are never written to database files, manifests, or logs.
- **Key Rotation**:
  ```dart
  final newKeyVersion = await db.rotateKey();
  ```
  Generates key version `N + 1`, compacts and re-encrypts all artifacts atomically, updates the manifest, and deletes key version `N` only after commit.
- **Missing Key Behavior**: Opening an encrypted database without its key throws `KeyNotFoundException` without touching or wiping files.

---

## Backup and Restore

```dart
// Full database backup (checksum-verified)
await db.backup('/path/to/backup_dir');

// Individual collection backup
await db.collection('users').backup('/path/to/users_backup_dir');

// Verify backup integrity prior to restore
final verification = await DyutiDB.verifyBackup('/path/to/backup_dir');
if (verification.valid) {
  await DyutiDB.restore(
    backupDir: '/path/to/backup_dir',
    targetName: 'restored_db',
  );
}

// Portable cross-device encrypted export & import (PBKDF2-HMAC-SHA256 + AES-256-GCM)
await db.exportEncrypted(
  '/path/to/export.dyuti',
  passphrase: 'your-strong-passphrase',
);

await DyutiDB.importEncrypted(
  sourceFilePath: '/path/to/export.dyuti',
  targetName: 'imported_db',
  passphrase: 'your-strong-passphrase',
  targetEncryption: EncryptionConfig.enabled(),
);
```

> **Device-Bound Key Limitation**: Standard local backups (`db.backup`) remain encrypted with the device-bound Keystore/Keychain key and cannot be decrypted on another device. Use `exportEncrypted` / `importEncrypted` with a strong passphrase for cross-device migration.

---

## Error Handling

All errors inherit from `DyutiDBException`:
- `DatabaseNotFoundException`, `DatabaseAlreadyExistsException`
- `CollectionNotFoundException`, `CollectionAlreadyExistsException`
- `DocumentNotFoundException`, `DuplicateDocumentException`
- `EncryptionException`, `DecryptionException`, `AuthenticationException`, `KeyNotFoundException`
- `DatabaseCorruptedException`, `TransactionException`, `StorageException`
- `InvalidQueryException`, `InvalidDocumentException`, `UnsupportedPlatformException`

Corrupted files and failed authentication checks always fail explicitly and never silently replace data with empty databases.

---

## Transactions

```dart
await db.transaction((tx) async {
  await tx.collection('users').insert({'name': 'John'}, id: 'u1');
  await tx.collection('logs').insert({'action': 'user_created'});
});
```

Transactions are serialized under the database write lock, support read-your-own-writes, roll back completely if any exception is thrown, and use a two-phase WAL (`TX_PREPARE` -> `TX_COMMIT` -> `TX_DONE`) for crash-safe multi-collection durability. See [docs/RECOVERY.md](docs/RECOVERY.md).

---

## Indexing

```dart
await db.collection('users').createIndex(
  name: 'email_index',
  field: 'email',
  unique: true,
);

await db.collection('users').rebuildIndexes();
await db.collection('users').dropIndex('email_index');
```

Indexes support equality, `inList`, and numeric/string range queries (`>`, `>=`, `<`, `<=`), enforce uniqueness on mutations and transactions, and automatically rebuild from ground-truth documents if missing or corrupted.

---

## Performance

Measured on `linux_x64` (`AMD Ryzen 3 3250U`, 4 cores, 9.2 GiB RAM, Dart `3.13.5` stable) using `dart run benchmark/dyuti_db_benchmark.dart`:

| Scale | Bulk Insert | Point Reads (500 docs) | Incremental WAL Updates (200 docs) | Incremental WAL Deletes (200 docs) | Indexed Range Query (limit 50) | Full-Scan Nested Query (limit 50) | RSS Delta | Disk Footprint |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **1,000 docs** | 107 ms | 16 ms (32.4 us/doc) | 309 ms | 285 ms | 15.15 ms | 4 ms | +21.38 MB | 161.9 KB |
| **10,000 docs** | 575 ms | 4 ms (9.8 us/doc) | 238 ms | 202 ms | 2.47 ms | 26 ms | +31.29 MB | 1,999.5 KB |
| **100,000 docs** | 19,436 ms | 4 ms (9.2 us/doc) | 235 ms | 195 ms | 30.75 ms | 26 ms | +125.81 MB | 20,734.1 KB |

Encryption overhead (1,000 individual WAL inserts + compaction via host `python3` `cryptography` AES-256-GCM worker over stdio IPC):
- **Unencrypted**: `999 ms`, `195.9 KB`
- **Encrypted**: `1,793 ms`, `261.2 KB`

*(On-device Android Keystore and iOS CryptoKit timings will differ from the host Python IPC harness.)*

---

## Security

See [docs/SECURITY.md](docs/SECURITY.md), [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md), and [docs/STORAGE_FORMAT.md](docs/STORAGE_FORMAT.md) for the threat model, AAD context design, path traversal protection, and physical layout.

---

## Limitations

- **Single-process concurrency only**: Thread/isolate safety is enforced within a single application process using `AsyncRwLock` and an in-process session registry. Concurrent access from multiple OS processes to the same database files is not supported.
- **In-memory materialized collection cache**: Active collections loaded into the LRU cache keep their document maps in RAM; very large collections (100k+ documents) consume proportional heap memory (~126 MB RSS delta at 100k documents in benchmark).
- **Platform verification**: Native iOS Swift compilation/tests require macOS + Xcode (not available in the Linux build environment); native Android Keystore hardware behavior requires an Android emulator/device instrumentation run.

---

## Roadmap

- Native FFI or Pigeon binary transport option for reduced MethodChannel overhead on large batches.
- Background isolate compaction and query execution helpers.
- Streaming cursor / paginated snapshot iteration without full collection materialization in RAM.
- Compound multi-field indexes.
