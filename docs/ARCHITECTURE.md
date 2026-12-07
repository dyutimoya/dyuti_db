# DyutiDB Architecture

**Tagline:** *Your data. Your device. Your control.*

DyutiDB is an independent, offline-first, encrypted JSON document database engine written in pure Dart for Flutter applications, backed by native platform cryptographic primitives (Android Keystore and iOS Keychain + CryptoKit) over Flutter MethodChannels.

---

## 1. Design Principles

1. **Zero external database dependencies**: No SQLite, Hive, Isar, Sembast, ObjectBox, or Realm. All storage, indexing, querying, journaling, transactions, and recovery are implemented from scratch.
2. **Zero third-party crypto packages**: Cryptographic key generation, key storage, and AES-256-GCM authenticated encryption are delegated exclusively to native OS security subsystems (Android Keystore + `javax.crypto`, iOS Keychain + Apple `CryptoKit`).
3. **Integrity before convenience**: Every mutation is validated, serialized, optionally authenticated/encrypted, written through a Write-Ahead Log (WAL), and flushed before acknowledgment. Corrupted files are never silently replaced with empty databases.
4. **Incremental persistence**: Mutations append WAL frames instead of rewriting entire collection snapshots on every write. Snapshots are periodically compacted via atomic file replacement.
5. **UI-framework independence**: The Dart database engine (`lib/src/...`) depends only on `dart:io`, `dart:convert`, `dart:async`, `dart:typed_data`, `dart:collection`, and an abstract `CipherProvider` / `PlatformPathProvider` boundary.

---

## 2. Layered Component Architecture

```text
+-------------------------------------------------------------------+
|                     Public Developer API                          |
|  DyutiDB | DyutiDatabase | DyutiCollection | DocumentRef | Tx     |
+-------------------------------------------------------------------+
|                     Engine & Query Layer                          |
|  QueryEngine | IndexEngine | TransactionEngine | MigrationEngine  |
|  BackupEngine | CacheManager (LRU)                                |
+-------------------------------------------------------------------+
|                  Durability & Storage Layer                       |
|  StorageEngine | JournalEngine (TX WAL + Col WAL) | RecoveryEngine|
+-------------------------------------------------------------------+
|               Serialization & Filesystem Layer                    |
|  DocumentSerializer | AtomicWriter | FileManager | RwLock         |
+-------------------------------------------------------------------+
|                 Security & Platform Abstraction                   |
|  EncryptionManager | KeyManager | CipherProvider | MethodChannel  |
+------------------------------+------------------------------------+
                               |
          +--------------------+--------------------+
          v                                         v
+------------------------+             +----------------------------+
|   Android (Kotlin)     |             |       iOS (Swift)          |
| - AndroidKeyStore      |             | - Keychain (SecItem*)      |
| - AES/GCM/NoPadding    |             | - Apple CryptoKit AES.GCM  |
| - PBKDF2WithHmacSHA256 |             | - CommonCrypto PBKDF2      |
| - App filesDir         |             | - Application Support Dir  |
+------------------------+             +----------------------------+
```

---

## 3. Logical Hierarchy

- **DyutiDB Manager (`DyutiDB`)**: Lifecycle entry point for creating, opening, listing, deleting, backing up, and restoring independent databases under a root storage directory.
- **Database (`DyutiDatabase`)**: Owns a single database directory, its manifest, database-wide write lock, transaction coordinator, collection cache, and recovery engine.
- **Collection (`DyutiCollection`)**: Represents a logical namespace of JSON documents backed by dedicated snapshot, metadata, and incremental WAL files, plus optional secondary indexes.
- **Document (`DocumentSnapshot` / `DocumentReference`)**: Pure JSON object (`Map<String, dynamic>`) addressed by a unique string ID within its collection.

---

## 4. Concurrency & Handle Safety

- **Single-process handle registry**: Opening the same database path twice within the same process shares or serializes against a single canonical `DatabaseLockManager` and rejects conflicting dual-handle corruption.
- **Per-database Async Reader-Writer Lock (`AsyncRwLock`)**:
  - Multiple concurrent read operations can execute in parallel when no write holds the lock.
  - All write operations, checkpoints, index rebuilds, key rotations, backups, and transactions acquire an exclusive write lock, preventing write-write races and torn reads.
- **Advisory lockfile (`db.lock`)**: Written on database open with PID and timestamp metadata and removed cleanly on `close()`.
- **Multi-process limitation**: DyutiDB guarantees thread/isolate-safe single-process access within a Flutter app. Concurrent multi-process access to the same database files from separate OS processes is **not** supported and must be avoided.

---

## 5. Memory Management & Caching

- Collections are loaded lazily when first accessed rather than loading all collections at `DyutiDB.open()`.
- An LRU `CollectionCache` bounds the number of materialized collections held in memory (`CacheConfig.maxCachedCollections`).
- Before a collection is evicted from memory, any pending WAL threshold compaction is checked, and memory references are released cleanly.
- Returning document snapshots performs deep cloning so caller mutations never corrupt cached state.

---

## 6. Security-Sensitive Architectural Decisions

1. **Key isolation**: Raw encryption keys are generated inside Android Keystore / iOS Keychain and never serialized to disk inside database directories, manifests, logs, or error messages.
2. **Authenticated Encryption (AES-256-GCM) with AAD**: Every encrypted payload binds Additional Authenticated Data (AAD) containing the `databaseId`, target scope (`manifest`, `snapshot`, `wal`, `tx_wal`, `index`, `backup`), and format/key version. This prevents ciphertext swapping across databases, collections, or record types.
3. **Device-bound keys vs. portable exports**: Standard at-rest keys are hardware/OS-bound to the device and cannot be extracted. Cross-device portable exports explicitly require a user-supplied passphrase used with PBKDF2-HMAC-SHA256 key derivation.
4. **Fail-closed corruption handling**: Authentication failures (`AuthenticationException` / `DecryptionException`) or structural corruption (`DatabaseCorruptedException`) always surface explicitly and never fall back to empty data.
