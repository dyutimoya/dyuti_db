import 'dart:io';

import '../encryption/cipher_interface.dart';
import '../encryption/encryption_manager.dart';
import '../encryption/encryption_metadata.dart';
import '../exceptions/dyuti_db_exception.dart';
import '../filesystem/atomic_writer.dart';
import '../filesystem/database_files.dart';
import '../filesystem/file_manager.dart';
import '../filesystem/file_reader.dart';
import '../models/backup_metadata.dart';
import '../models/collection_metadata.dart';
import '../models/database_config.dart';
import '../models/database_metadata.dart';
import '../models/document_metadata.dart';
import '../models/index_metadata.dart';
import '../serialization/document_serializer.dart';
import '../serialization/json_decoder.dart';
import '../serialization/json_encoder.dart';
import '../utils/checksum.dart';
import '../utils/id_generator.dart';
import '../utils/path_utils.dart';
import '../utils/validators.dart';
import 'storage_engine.dart';

/// Handles full database backups, collection backups, verification, atomic
/// restoration, and portable passphrase-encrypted exports/imports.
class BackupEngine {
  BackupEngine._();

  static const String backupManifestFileName = 'backup_manifest.json';

  /// Creates a verified full database backup at [destinationDir].
  static Future<BackupMetadata> backupDatabase({
    required StorageEngine storage,
    required String destinationDir,
  }) async {
    await storage.checkpointAll();

    final dest = Directory(destinationDir);
    if (await dest.exists()) {
      final entries = await dest.list().toList();
      if (entries.isNotEmpty) {
        throw StorageException(
          'Backup destination "$destinationDir" already exists and is not empty.',
        );
      }
    }

    final stagingPath = '$destinationDir.staging.${IdGenerator.randomHex(6)}';
    try {
      await Directory(stagingPath).create(recursive: true);

      final manifestBytes = await FileReader.readBytes(
        storage.files.manifestFile,
      );
      await AtomicWriter.writeBytesAtomic(
        PathUtils.join(stagingPath, 'manifest.json'),
        manifestBytes,
      );
      await FileManager.copyDirectoryAtomic(
        storage.files.collectionsDir,
        PathUtils.join(stagingPath, 'collections'),
      );
      await FileManager.copyDirectoryAtomic(
        storage.files.indexesDir,
        PathUtils.join(stagingPath, 'indexes'),
      );

      final checksums = await _computeDirectoryChecksums(stagingPath);
      final meta = BackupMetadata(
        scope: 'database',
        databaseId: storage.manifest.databaseId,
        databaseName: storage.manifest.name,
        formatVersion: storage.manifest.formatVersion,
        schemaVersion: storage.manifest.schemaVersion,
        encryptionEnabled: storage.manifest.encryptionEnabled,
        keyVersion: storage.manifest.keyVersion,
        createdAt: DateTime.now().toUtc(),
        fileChecksums: checksums,
      );

      await AtomicWriter.writeStringAtomic(
        PathUtils.join(stagingPath, backupManifestFileName),
        DyutiJsonEncoder.encodePretty(meta.toJson()),
      );

      if (await dest.exists()) {
        await dest.delete(recursive: true);
      }
      await Directory(stagingPath).rename(destinationDir);
      return meta;
    } catch (e) {
      final stagingDir = Directory(stagingPath);
      if (await stagingDir.exists()) {
        await stagingDir.delete(recursive: true);
      }
      if (e is DyutiDBException) rethrow;
      throw StorageException('Failed to create database backup.', cause: e);
    }
  }

  /// Creates an independent backup of [collectionName] at [destinationDir].
  static Future<BackupMetadata> backupCollection({
    required StorageEngine storage,
    required String collectionName,
    required String destinationDir,
  }) async {
    Validators.validateCollectionName(collectionName);
    if (!storage.hasCollection(collectionName)) {
      throw CollectionNotFoundException(
        'Collection "$collectionName" does not exist.',
      );
    }
    await storage.checkpointCollection(collectionName);

    final dest = Directory(destinationDir);
    if (await dest.exists()) {
      final entries = await dest.list().toList();
      if (entries.isNotEmpty) {
        throw StorageException(
          'Backup destination "$destinationDir" already exists and is not empty.',
        );
      }
    }

    final stagingPath = '$destinationDir.staging.${IdGenerator.randomHex(6)}';
    try {
      final colStageDir = PathUtils.join(stagingPath, 'collections');
      final idxStageDir = PathUtils.join(stagingPath, 'indexes');
      await Directory(colStageDir).create(recursive: true);
      await Directory(idxStageDir).create(recursive: true);

      for (final filePath in [
        storage.files.collectionMetaFile(collectionName),
        storage.files.collectionDataFile(collectionName),
        storage.files.collectionWalFile(collectionName),
      ]) {
        final file = File(filePath);
        if (await file.exists()) {
          final name = file.uri.pathSegments.last;
          await AtomicWriter.writeBytesAtomic(
            PathUtils.join(colStageDir, name),
            await file.readAsBytes(),
          );
        }
      }

      final entry = storage.manifest.collections[collectionName]!;
      for (final idxName in entry.indexes) {
        final idxPath = storage.files.indexFile(collectionName, idxName);
        final idxFile = File(idxPath);
        if (await idxFile.exists()) {
          final name = idxFile.uri.pathSegments.last;
          await AtomicWriter.writeBytesAtomic(
            PathUtils.join(idxStageDir, name),
            await idxFile.readAsBytes(),
          );
        }
      }

      final checksums = await _computeDirectoryChecksums(stagingPath);
      final meta = BackupMetadata(
        scope: 'collection',
        databaseId: storage.manifest.databaseId,
        databaseName: storage.manifest.name,
        collectionName: collectionName,
        formatVersion: storage.manifest.formatVersion,
        schemaVersion: storage.manifest.schemaVersion,
        encryptionEnabled: storage.manifest.encryptionEnabled,
        keyVersion: storage.manifest.keyVersion,
        createdAt: DateTime.now().toUtc(),
        fileChecksums: checksums,
      );

      await AtomicWriter.writeStringAtomic(
        PathUtils.join(stagingPath, backupManifestFileName),
        DyutiJsonEncoder.encodePretty(meta.toJson()),
      );

      if (await dest.exists()) {
        await dest.delete(recursive: true);
      }
      await Directory(stagingPath).rename(destinationDir);
      return meta;
    } catch (e) {
      final stagingDir = Directory(stagingPath);
      if (await stagingDir.exists()) {
        await stagingDir.delete(recursive: true);
      }
      if (e is DyutiDBException) rethrow;
      throw StorageException('Failed to create collection backup.', cause: e);
    }
  }

  /// Verifies backup manifest presence, version compatibility, and per-file
  /// checksums before any restore modifies live database files.
  static Future<BackupVerificationResult> verifyBackup(String backupDir) async {
    final errors = <String>[];
    final dir = Directory(backupDir);
    if (!await dir.exists()) {
      return BackupVerificationResult(
        valid: false,
        errors: ['Backup directory "$backupDir" does not exist.'],
      );
    }

    final manifestPath = PathUtils.join(backupDir, backupManifestFileName);
    if (!await FileReader.exists(manifestPath)) {
      return const BackupVerificationResult(
        valid: false,
        errors: ['Missing backup_manifest.json in backup directory.'],
      );
    }

    BackupMetadata metadata;
    try {
      final raw = await FileReader.readString(manifestPath);
      metadata = BackupMetadata.fromJson(
        DyutiJsonDecoder.decodeMap(raw, context: 'backup manifest'),
      );
    } on DyutiDBException catch (e) {
      return BackupVerificationResult(valid: false, errors: [e.message]);
    }

    if (metadata.backupFormatVersion != 1 ||
        metadata.formatVersion > kCurrentFormatVersion) {
      errors.add(
        'Incompatible backup format version (${metadata.backupFormatVersion} / ${metadata.formatVersion}).',
      );
    }

    for (final entry in metadata.fileChecksums.entries) {
      final relPath = entry.key;
      final expectedCrc = entry.value;
      final fullPath = PathUtils.join(backupDir, relPath);
      final file = File(fullPath);
      if (!await file.exists()) {
        errors.add('Missing backed-up file: $relPath');
        continue;
      }
      final actualCrc = Crc32.hexOfBytes(await file.readAsBytes());
      if (actualCrc != expectedCrc) {
        errors.add('Checksum mismatch for backed-up file: $relPath');
      }
    }

    return BackupVerificationResult(
      valid: errors.isEmpty,
      metadata: metadata,
      errors: errors,
    );
  }

  /// Validates and atomically restores a full database backup into
  /// `<rootDirectory>/databases/<targetName>`.
  static Future<DatabaseMetadata> restoreDatabase({
    required String backupDir,
    required String rootDirectory,
    required String targetName,
    bool overwrite = false,
  }) async {
    Validators.validateDatabaseName(targetName);
    final verification = await verifyBackup(backupDir);
    if (!verification.valid || verification.metadata == null) {
      throw DatabaseCorruptedException(
        'Backup verification failed: ${verification.errors.join('; ')}',
      );
    }
    final backupMeta = verification.metadata!;
    if (backupMeta.scope != 'database') {
      throw const StorageException('Backup is not a full database backup.');
    }

    final targetFiles = DatabaseFiles(
      rootDirectory: rootDirectory,
      databaseName: targetName,
    );
    final targetDir = Directory(targetFiles.databaseDir);
    if (await targetDir.exists() && !overwrite) {
      throw DatabaseAlreadyExistsException(
        'Target database "$targetName" already exists.',
      );
    }

    final databasesRoot = DatabaseFiles.databasesRootDir(rootDirectory);
    await Directory(databasesRoot).create(recursive: true);

    final stagingDir = PathUtils.join(
      databasesRoot,
      '.restore_tmp.${IdGenerator.randomHex(6)}',
    );
    final rollbackDir = PathUtils.join(
      databasesRoot,
      '.rollback_tmp.${IdGenerator.randomHex(6)}',
    );

    try {
      final stagingFiles = DatabaseFiles(
        rootDirectory: rootDirectory,
        databaseName: targetName,
      );
      await Directory(stagingDir).create(recursive: true);
      await Directory(PathUtils.join(stagingDir, 'collections')).create();
      await Directory(PathUtils.join(stagingDir, 'indexes')).create();
      await Directory(PathUtils.join(stagingDir, 'journal')).create();
      await Directory(PathUtils.join(stagingDir, 'backups')).create();

      final rawManifest = await FileReader.readString(
        PathUtils.join(backupDir, 'manifest.json'),
      );
      var restoredMeta = DatabaseMetadata.fromJson(
        DyutiJsonDecoder.decodeMap(rawManifest, context: 'restored manifest'),
      );
      if (restoredMeta.name != targetName) {
        restoredMeta = restoredMeta.copyWith(
          name: targetName,
          updatedAt: DateTime.now().toUtc(),
        );
      }

      await AtomicWriter.writeStringAtomic(
        PathUtils.join(stagingDir, 'manifest.json'),
        DyutiJsonEncoder.encodePretty(restoredMeta.toJson()),
      );
      await FileManager.copyDirectoryAtomic(
        PathUtils.join(backupDir, 'collections'),
        PathUtils.join(stagingDir, 'collections'),
      );
      await FileManager.copyDirectoryAtomic(
        PathUtils.join(backupDir, 'indexes'),
        PathUtils.join(stagingDir, 'indexes'),
      );

      // Safe atomic swap with rollback protection if target already exists.
      final hadTarget = await targetDir.exists();
      if (hadTarget) {
        await targetDir.rename(rollbackDir);
      }
      try {
        await Directory(stagingDir).rename(stagingFiles.databaseDir);
      } catch (e) {
        if (hadTarget && await Directory(rollbackDir).exists()) {
          await Directory(rollbackDir).rename(stagingFiles.databaseDir);
        }
        rethrow;
      }

      if (await Directory(rollbackDir).exists()) {
        await Directory(rollbackDir).delete(recursive: true);
      }
      return restoredMeta;
    } catch (e) {
      if (await Directory(stagingDir).exists()) {
        await Directory(stagingDir).delete(recursive: true);
      }
      if (e is DyutiDBException) rethrow;
      throw StorageException('Failed to restore database backup.', cause: e);
    }
  }

  /// Validates and restores an individual collection backup into [storage].
  static Future<void> restoreCollection({
    required StorageEngine storage,
    required String backupDir,
    String? targetCollectionName,
    bool overwrite = false,
  }) async {
    final verification = await verifyBackup(backupDir);
    if (!verification.valid || verification.metadata == null) {
      throw DatabaseCorruptedException(
        'Collection backup verification failed: ${verification.errors.join('; ')}',
      );
    }
    final backupMeta = verification.metadata!;
    if (backupMeta.scope != 'collection' || backupMeta.collectionName == null) {
      throw const StorageException(
        'Backup is not an individual collection backup.',
      );
    }
    if (backupMeta.encryptionEnabled != storage.encryptionEnabled) {
      throw const EncryptionException(
        'Encryption mode mismatch between collection backup and target database.',
      );
    }
    if (backupMeta.encryptionEnabled &&
        backupMeta.databaseId != storage.databaseId) {
      throw const EncryptionException(
        'Cannot restore device/database-bound encrypted collection into a different databaseId; '
        'use portable passphrase export/import instead.',
      );
    }

    final srcCol = backupMeta.collectionName!;
    final destCol = Validators.validateCollectionName(
      targetCollectionName ?? srcCol,
    );
    if (storage.hasCollection(destCol) && !overwrite) {
      throw CollectionAlreadyExistsException(
        'Collection "$destCol" already exists.',
      );
    }

    final backupColDir = PathUtils.join(backupDir, 'collections');
    final backupIdxDir = PathUtils.join(backupDir, 'indexes');

    if (storage.hasCollection(destCol)) {
      await storage.deleteCollection(destCol);
    }

    if (destCol == srcCol) {
      // Direct file restoration preserves exact AAD bindings.
      for (final suffix in ['.meta.json', '.data.json', '.wal']) {
        final srcFile = File(PathUtils.join(backupColDir, '$srcCol$suffix'));
        if (await srcFile.exists()) {
          await AtomicWriter.writeBytesAtomic(
            PathUtils.join(storage.files.collectionsDir, '$destCol$suffix'),
            await srcFile.readAsBytes(),
          );
        }
      }

      final idxNames = <String>[];
      final idxDir = Directory(backupIdxDir);
      if (await idxDir.exists()) {
        final prefix = '${srcCol}__';
        await for (final entity in idxDir.list()) {
          if (entity is File) {
            final fileName = entity.uri.pathSegments.last;
            if (fileName.startsWith(prefix) && fileName.endsWith('.idx.json')) {
              final idxName = fileName.substring(
                prefix.length,
                fileName.length - '.idx.json'.length,
              );
              idxNames.add(idxName);
              await AtomicWriter.writeBytesAtomic(
                storage.files.indexFile(destCol, idxName),
                await entity.readAsBytes(),
              );
            }
          }
        }
      }

      final now = DateTime.now().toUtc();
      final updatedCollections = Map<String, CollectionRegistryEntry>.from(
        storage.manifest.collections,
      );
      updatedCollections[destCol] = CollectionRegistryEntry(
        name: destCol,
        version: 1,
        createdAt: now,
        updatedAt: now,
        indexes: idxNames,
      );
      await storage.saveManifest(
        storage.manifest.copyWith(
          updatedAt: now,
          collections: updatedCollections,
        ),
      );
      await storage.loadCollection(destCol);
      return;
    }

    // Restoring under a different collection name: decode snapshot/metadata
    // under srcCol's AAD context and materialize into destCol cleanly.
    final rawMeta = await FileReader.readString(
      PathUtils.join(backupColDir, '$srcCol.meta.json'),
    );
    final colMeta = CollectionMetadata.fromJson(
      DyutiJsonDecoder.decodeMap(rawMeta, context: 'backed-up collection meta'),
    );

    final rawSnapshot = await FileReader.readString(
      PathUtils.join(backupColDir, '$srcCol.data.json'),
    );
    final snapshotPlaintext = storage.encryptionEnabled
        ? await storage.encryptionManager!.decryptString(
            databaseId: storage.databaseId,
            envelope: EncryptedEnvelope.fromJson(
              DyutiJsonDecoder.decodeMap(
                rawSnapshot,
                context: 'backed-up encrypted snapshot',
              ),
            ),
            expectedAadContext: EncryptionManager.buildAadContext(
              databaseId: storage.databaseId,
              scope: 'snapshot',
              detail: srcCol,
            ),
          )
        : rawSnapshot;
    final parsed = DocumentSerializer.deserializeCollectionSnapshot(
      snapshotPlaintext,
    );

    await storage.createCollection(destCol);
    await storage.insertMany(
      collectionName: destCol,
      documents: [
        for (final rec in parsed.documents.values) (id: rec.id, data: rec.data),
      ],
    );
    for (final def in colMeta.indexDefinitions) {
      await storage.createIndex(
        collectionName: destCol,
        name: def.name,
        field: def.field,
        unique: def.unique,
      );
    }
  }

  /// Exports the entire database into a single portable passphrase-encrypted file.
  static Future<void> exportEncrypted({
    required StorageEngine storage,
    required String destinationFilePath,
    required String passphrase,
    required CipherProvider cipherProvider,
  }) async {
    final manager = EncryptionManager(cipherProvider);
    final collectionsData = <String, dynamic>{};

    for (final colName in storage.listCollections()) {
      final loaded = await storage.loadCollection(colName);
      collectionsData[colName] = {
        'metadata': loaded.metadata.toJson(),
        'documents': {
          for (final doc in loaded.documents.entries)
            doc.key: doc.value.toJson(),
        },
        'indexes': [
          for (final idx in loaded.indexes.values) idx.definition.toJson(),
        ],
      };
    }

    final bundle = {
      'exportFormatVersion': 1,
      'sourceDatabaseId': storage.manifest.databaseId,
      'sourceDatabaseName': storage.manifest.name,
      'schemaVersion': storage.manifest.schemaVersion,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'collections': collectionsData,
    };

    final plaintext = DyutiJsonEncoder.encode(bundle);
    final envelopeMap = await manager.encryptPortableExport(
      passphrase: passphrase,
      plaintext: plaintext,
      aadContext: 'dyutidb:v1:portable_export',
    );

    await AtomicWriter.writeStringAtomic(
      destinationFilePath,
      DyutiJsonEncoder.encodePretty(envelopeMap),
    );
  }

  /// Imports a portable passphrase-encrypted export file into a new database.
  static Future<DatabaseMetadata> importEncrypted({
    required String sourceFilePath,
    required String rootDirectory,
    required String targetName,
    required String passphrase,
    required CipherProvider cipherProvider,
    bool enableEncryption = true,
    bool overwrite = false,
  }) async {
    Validators.validateDatabaseName(targetName);
    if (!await FileReader.exists(sourceFilePath)) {
      throw StorageException(
        'Encrypted export file "$sourceFilePath" does not exist.',
      );
    }

    final targetFiles = DatabaseFiles(
      rootDirectory: rootDirectory,
      databaseName: targetName,
    );
    final targetDir = Directory(targetFiles.databaseDir);
    if (await targetDir.exists() && !overwrite) {
      throw DatabaseAlreadyExistsException(
        'Target database "$targetName" already exists.',
      );
    }

    // Decrypt and verify authentication BEFORE creating or overwriting anything.
    final manager = EncryptionManager(cipherProvider);
    final raw = await FileReader.readString(sourceFilePath);
    final envelopeMap = DyutiJsonDecoder.decodeMap(
      raw,
      context: 'portable encrypted export',
    );
    final plaintext = await manager.decryptPortableExport(
      passphrase: passphrase,
      envelopeMap: envelopeMap,
      expectedAadContext: 'dyutidb:v1:portable_export',
    );
    final bundle = DyutiJsonDecoder.decodeMap(
      plaintext,
      context: 'decrypted export bundle',
    );

    if (await targetDir.exists()) {
      await targetDir.delete(recursive: true);
    }

    final newDbId = IdGenerator.uuidV4();
    if (enableEncryption) {
      await manager.keyManager.generateKey(newDbId, keyVersion: 1);
    }

    final now = DateTime.now().toUtc();
    final manifest = DatabaseMetadata(
      databaseId: newDbId,
      name: targetName,
      formatVersion: kCurrentFormatVersion,
      storageFormatVersion: kCurrentStorageFormatVersion,
      schemaVersion: (bundle['schemaVersion'] as num?)?.toInt() ?? 1,
      createdAt: now,
      updatedAt: now,
      encryptionEnabled: enableEncryption,
      encryptionAlgorithm: enableEncryption ? 'AES-256-GCM' : 'NONE',
      keyVersion: enableEncryption ? 1 : 0,
      collections: const {},
    );

    await FileManager.ensureDatabaseDirectories(targetFiles);
    await AtomicWriter.writeStringAtomic(
      targetFiles.manifestFile,
      DyutiJsonEncoder.encodePretty(manifest.toJson()),
    );

    final storage = StorageEngine(
      files: targetFiles,
      manifest: manifest,
      cacheConfig: const CacheConfig(),
      encryptionManager: enableEncryption ? manager : null,
    );

    final rawCollections = bundle['collections'] as Map<String, dynamic>? ?? {};
    for (final entry in rawCollections.entries) {
      final colName = entry.key;
      final colBundle = entry.value as Map<String, dynamic>;
      await storage.createCollection(colName);

      final rawDocs = colBundle['documents'] as Map<String, dynamic>? ?? {};
      final docsToInsert = <({String? id, Map<String, dynamic> data})>[];
      for (final docEntry in rawDocs.entries) {
        final rec = DocumentRecord.fromJson(
          docEntry.value as Map<String, dynamic>,
        );
        docsToInsert.add((id: rec.id, data: rec.data));
      }
      await storage.insertMany(
        collectionName: colName,
        documents: docsToInsert,
      );

      final rawIndexes = colBundle['indexes'] as List<dynamic>? ?? const [];
      for (final idxJson in rawIndexes) {
        final def = IndexDefinition.fromJson(idxJson as Map<String, dynamic>);
        await storage.createIndex(
          collectionName: colName,
          name: def.name,
          field: def.field,
          unique: def.unique,
        );
      }
    }

    await storage.close();
    return storage.manifest;
  }

  static Future<Map<String, String>> _computeDirectoryChecksums(
    String dirPath,
  ) async {
    final result = <String, String>{};
    final baseDir = Directory(dirPath);
    final basePrefix = baseDir.absolute.path.endsWith(Platform.pathSeparator)
        ? baseDir.absolute.path
        : '${baseDir.absolute.path}${Platform.pathSeparator}';

    await for (final entity in baseDir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File) {
        final abs = entity.absolute.path;
        final rel = abs.startsWith(basePrefix)
            ? abs.substring(basePrefix.length)
            : entity.uri.pathSegments.last;
        // Normalize separator to '/' for cross-platform backup manifests.
        final normalizedRel = rel.replaceAll('\\', '/');
        result[normalizedRel] = Crc32.hexOfBytes(await entity.readAsBytes());
      }
    }
    return result;
  }
}
