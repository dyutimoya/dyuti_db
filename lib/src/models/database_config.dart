import 'dart:async';

import '../encryption/cipher_interface.dart';

/// Encryption configuration for a DyutiDB database.
class EncryptionConfig {
  /// Whether at-rest AES-256-GCM encryption is enabled.
  final bool enabled;

  /// Optional custom [CipherProvider] (defaults to the native platform provider).
  final CipherProvider? cipherProvider;

  const EncryptionConfig._({required this.enabled, this.cipherProvider});

  /// Enables AES-256-GCM authenticated encryption backed by native Keystore/Keychain.
  factory EncryptionConfig.enabled({CipherProvider? cipherProvider}) {
    return EncryptionConfig._(enabled: true, cipherProvider: cipherProvider);
  }

  /// Disables encryption (stores documents as unencrypted JSON with integrity checksums).
  factory EncryptionConfig.disabled() {
    return const EncryptionConfig._(enabled: false);
  }
}

/// Cache and WAL compaction configuration for memory and I/O tuning.
class CacheConfig {
  /// Maximum number of collections kept materialized in the LRU cache.
  /// Collections beyond this limit are evicted (after flushing) when idle.
  final int maxCachedCollections;

  /// Number of incremental WAL frames appended to a collection before an
  /// automatic snapshot checkpoint compacts the WAL.
  final int walCheckpointThreshold;

  /// Maximum WAL file size in bytes before triggering automatic checkpointing.
  final int walMaxBytes;

  const CacheConfig({
    this.maxCachedCollections = 16,
    this.walCheckpointThreshold = 500,
    this.walMaxBytes = 2 * 1024 * 1024,
  }) : assert(maxCachedCollections >= 1),
       assert(walCheckpointThreshold >= 1),
       assert(walMaxBytes >= 4096);
}

/// Callback invoked during a database schema migration.
///
/// The migration receives a mutable migration handle for transforming
/// collections/documents before the schema version is committed.
typedef MigrationCallback = FutureOr<void> Function(MigrationContext context);

/// Represents a single version-to-version database schema migration step.
class Migration {
  /// Expected current schema version before this migration runs.
  final int fromVersion;

  /// Target schema version after this migration succeeds.
  final int toVersion;

  /// Migration logic to execute.
  final MigrationCallback migrate;

  const Migration({
    required this.fromVersion,
    required this.toVersion,
    required this.migrate,
  });
}

/// Context passed to [MigrationCallback] allowing safe reads/writes on collections
/// during a schema upgrade.
abstract class MigrationContext {
  /// Lists all existing collection names in the database.
  Future<List<String>> listCollections();

  /// Reads all documents in [collectionName].
  Future<Map<String, Map<String, dynamic>>> readAllDocuments(
    String collectionName,
  );

  /// Replaces the full document map of [collectionName].
  Future<void> writeAllDocuments(
    String collectionName,
    Map<String, Map<String, dynamic>> documents,
  );

  /// Creates an empty collection if it does not yet exist.
  Future<void> createCollection(String collectionName);

  /// Deletes a collection if it exists.
  Future<void> deleteCollection(String collectionName);

  /// Renames an existing collection.
  Future<void> renameCollection(String oldName, String newName);
}

/// Complete configuration used when opening or creating a DyutiDB database.
class DatabaseConfig {
  final String name;
  final String? directory;
  final EncryptionConfig encryption;
  final CacheConfig cache;
  final int schemaVersion;
  final List<Migration> migrations;
  final bool createIfMissing;

  DatabaseConfig({
    required this.name,
    this.directory,
    EncryptionConfig? encryption,
    this.cache = const CacheConfig(),
    this.schemaVersion = 1,
    this.migrations = const [],
    this.createIfMissing = true,
  }) : encryption = encryption ?? EncryptionConfig.disabled();
}
