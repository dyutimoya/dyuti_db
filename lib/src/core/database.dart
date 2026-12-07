import 'dart:async';

import '../encryption/cipher_interface.dart';
import '../engine/backup_engine.dart';
import '../engine/recovery_engine.dart';
import '../engine/storage_engine.dart';
import '../engine/transaction_engine.dart';
import '../exceptions/dyuti_db_exception.dart';
import '../models/backup_metadata.dart';
import '../models/database_metadata.dart';
import '../utils/rw_lock.dart';
import 'collection.dart';

/// Public handle to an open DyutiDB database instance.
class DyutiDatabase {
  final StorageEngine _storage;
  final AsyncRwLock _lock;
  final CipherProvider _cipherProvider;
  final Future<void> Function() _onClose;
  bool _closed = false;

  DyutiDatabase.internal({
    required this._storage,
    required this._lock,
    required this._cipherProvider,
    required this._onClose,
  });

  void _ensureOpen() {
    if (_closed) {
      throw const StorageException('Database handle has been closed.');
    }
  }

  /// Whether this database handle has been closed.
  bool get isClosed => _closed;

  /// Current database manifest metadata.
  DatabaseMetadata get metadata {
    _ensureOpen();
    return _storage.manifest;
  }

  /// Number of collections currently materialized in the LRU cache.
  int get cachedCollectionCount {
    _ensureOpen();
    return _storage.cachedCollectionCount;
  }

  /// Returns a [DyutiCollection] handle for [name].
  DyutiCollection collection(String name) {
    _ensureOpen();
    return DyutiCollection(
      name: name,
      storage: _storage,
      lock: _lock,
      ensureOpen: _ensureOpen,
    );
  }

  /// Explicitly creates a new empty collection.
  /// Throws `CollectionAlreadyExistsException` if it already exists.
  Future<DyutiCollection> createCollection(String name) async {
    _ensureOpen();
    await _lock.write(() => _storage.createCollection(name));
    return collection(name);
  }

  /// Lists all collection names in this database.
  Future<List<String>> listCollections() {
    _ensureOpen();
    return _lock.read(() async => _storage.listCollections());
  }

  /// Returns `true` if collection [name] exists in this database.
  Future<bool> hasCollection(String name) {
    _ensureOpen();
    return _lock.read(() async => _storage.hasCollection(name));
  }

  /// Permanently deletes collection [name] and all its documents and indexes.
  Future<void> deleteCollection(String name) {
    _ensureOpen();
    return _lock.write(() => _storage.deleteCollection(name));
  }

  /// Safely renames [oldName] to [newName].
  Future<void> renameCollection(String oldName, String newName) {
    _ensureOpen();
    return _lock.write(() => _storage.renameCollection(oldName, newName));
  }

  /// Executes [action] inside an atomic, rollback-safe ACID transaction.
  Future<T> transaction<T>(FutureOr<T> Function(TransactionContext tx) action) {
    _ensureOpen();
    return _lock.write(() => TransactionEngine.execute(_storage, action));
  }

  /// Rotates the database encryption key to version `N + 1`, re-encrypting all
  /// collections and indexes atomically before deleting the old key.
  Future<int> rotateKey() {
    _ensureOpen();
    return _lock.write(() => _storage.rotateKey());
  }

  /// Compacts all collections' WALs into their base snapshots atomically.
  Future<void> compact() {
    _ensureOpen();
    return _lock.write(() => _storage.checkpointAll());
  }

  /// Verifies structural, cryptographic, and index integrity across the database.
  Future<void> verifyIntegrity() {
    _ensureOpen();
    return _lock.read(() => RecoveryEngine.verifyIntegrity(_storage));
  }

  /// Creates a verified full database backup at [destinationDir].
  Future<BackupMetadata> backup(String destinationDir) {
    _ensureOpen();
    return _lock.write(
      () => BackupEngine.backupDatabase(
        storage: _storage,
        destinationDir: destinationDir,
      ),
    );
  }

  /// Restores an individual collection backup from [backupDir].
  Future<void> restoreCollection(
    String backupDir, {
    String? targetCollectionName,
    bool overwrite = false,
  }) {
    _ensureOpen();
    return _lock.write(
      () => BackupEngine.restoreCollection(
        storage: _storage,
        backupDir: backupDir,
        targetCollectionName: targetCollectionName,
        overwrite: overwrite,
      ),
    );
  }

  /// Exports the entire database into a portable passphrase-encrypted file.
  Future<void> exportEncrypted(
    String destinationFilePath, {
    required String passphrase,
  }) {
    _ensureOpen();
    return _lock.read(
      () => BackupEngine.exportEncrypted(
        storage: _storage,
        destinationFilePath: destinationFilePath,
        passphrase: passphrase,
        cipherProvider: _cipherProvider,
      ),
    );
  }

  /// Closes this database handle, flushing pending WALs when the final handle
  /// closes.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _onClose();
  }
}
