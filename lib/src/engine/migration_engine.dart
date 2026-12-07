import 'dart:io';

import '../exceptions/dyuti_db_exception.dart';
import '../models/database_config.dart';
import '../utils/id_generator.dart';
import '../utils/path_utils.dart';
import '../utils/validators.dart';
import 'backup_engine.dart';
import 'storage_engine.dart';

class _StorageMigrationContext implements MigrationContext {
  final StorageEngine _storage;

  _StorageMigrationContext(this._storage);

  @override
  Future<List<String>> listCollections() async => _storage.listCollections();

  @override
  Future<void> createCollection(String collectionName) =>
      _storage.createCollection(collectionName, ignoreIfExists: true);

  @override
  Future<void> deleteCollection(String collectionName) =>
      _storage.deleteCollection(collectionName);

  @override
  Future<void> renameCollection(String oldName, String newName) =>
      _storage.renameCollection(oldName, newName);

  @override
  Future<Map<String, Map<String, dynamic>>> readAllDocuments(
    String collectionName,
  ) async {
    final loaded = await _storage.loadCollection(collectionName);
    final result = <String, Map<String, dynamic>>{};
    for (final entry in loaded.documents.entries) {
      result[entry.key] = Validators.sanitizeDocumentMap(entry.value.data);
    }
    return result;
  }

  @override
  Future<void> writeAllDocuments(
    String collectionName,
    Map<String, Map<String, dynamic>> documents,
  ) async {
    await _storage.clearCollection(collectionName);
    final batch = [
      for (final e in documents.entries) (id: e.key, data: e.value),
    ];
    await _storage.insertMany(collectionName: collectionName, documents: batch);
  }
}

/// Validates and executes database schema migrations with automatic
/// pre-migration safety backups and rollback on failure.
class MigrationEngine {
  MigrationEngine._();

  /// Upgrades [storage] from its current `schemaVersion` to [targetVersion].
  static Future<void> runMigrationsIfNeeded({
    required StorageEngine storage,
    required int targetVersion,
    required List<Migration> migrations,
  }) async {
    final currentVersion = storage.manifest.schemaVersion;
    if (targetVersion == currentVersion) return;

    if (targetVersion < currentVersion) {
      throw StorageException(
        'Cannot downgrade database "${storage.manifest.name}" from schema '
        'version $currentVersion to $targetVersion.',
      );
    }

    // Build contiguous migration chain currentVersion -> targetVersion.
    final chain = <Migration>[];
    var cursor = currentVersion;
    while (cursor < targetVersion) {
      final matches = migrations.where((m) => m.fromVersion == cursor).toList();
      if (matches.isEmpty) {
        throw StorageException(
          'Missing migration path from schema version $cursor toward $targetVersion.',
        );
      }
      // Prefer the largest valid step <= targetVersion.
      matches.sort((a, b) => b.toVersion.compareTo(a.toVersion));
      final next = matches.firstWhere(
        (m) => m.toVersion > cursor && m.toVersion <= targetVersion,
        orElse: () => throw StorageException(
          'No valid migration step from schema version $cursor to <= $targetVersion.',
        ),
      );
      chain.add(next);
      cursor = next.toVersion;
    }

    // Create automatic pre-migration safety backup.
    final backupName =
        'pre_migration_v${currentVersion}_to_v${targetVersion}_${IdGenerator.randomHex(4)}';
    final backupPath = PathUtils.join(storage.files.backupsDir, backupName);
    await BackupEngine.backupDatabase(
      storage: storage,
      destinationDir: backupPath,
    );

    final ctx = _StorageMigrationContext(storage);
    try {
      for (final step in chain) {
        await step.migrate(ctx);
        await storage.checkpointAll();
        await storage.saveManifest(
          storage.manifest.copyWith(
            schemaVersion: step.toVersion,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
      }
    } catch (e) {
      // Restore pre-migration backup on failure so data is never left half-migrated.
      try {
        await storage.close();
        await BackupEngine.restoreDatabase(
          backupDir: backupPath,
          rootDirectory: storage.files.rootDirectory,
          targetName: storage.manifest.name,
          overwrite: true,
        );
      } catch (restoreError) {
        throw StorageException(
          'Migration failed AND automatic rollback encountered an error. '
          'Pre-migration backup preserved at "$backupPath".',
          cause: restoreError,
        );
      }
      throw StorageException(
        'Database migration failed and was rolled back to schema v$currentVersion.',
        cause: e,
      );
    }

    // Clean up temporary backup only if migration succeeded? Keep or remove?
    // Keeping pre-migration backup or pruning old ones can be useful; let's
    // leave the backup intact or clean if desired—actually keeping it or
    // returning cleanly ensures zero data loss. Let's verify directory exists.
    if (!await Directory(backupPath).exists()) {
      throw const StorageException(
        'Pre-migration backup unexpectedly missing.',
      );
    }
  }
}
