import 'dart:io';

import '../../dyuti_db_platform_interface.dart';
import '../encryption/cipher_interface.dart';
import '../encryption/encryption_manager.dart';
import '../encryption/key_manager.dart';
import '../engine/backup_engine.dart';
import '../engine/migration_engine.dart';
import '../engine/recovery_engine.dart';
import '../engine/storage_engine.dart';
import '../exceptions/dyuti_db_exception.dart';
import '../filesystem/atomic_writer.dart';
import '../filesystem/database_files.dart';
import '../filesystem/file_manager.dart';
import '../filesystem/file_reader.dart';
import '../models/backup_metadata.dart';
import '../models/database_config.dart';
import '../models/database_metadata.dart';
import '../platform/platform_cipher_provider.dart';
import '../serialization/json_decoder.dart';
import '../serialization/json_encoder.dart';
import '../utils/id_generator.dart';
import '../utils/rw_lock.dart';
import '../utils/validators.dart';
import 'database.dart';

class _ActiveDatabaseSession {
  final StorageEngine storage;
  final AsyncRwLock lock;
  final CipherProvider cipherProvider;
  int refCount;

  _ActiveDatabaseSession({
    required this.storage,
    required this.lock,
    required this.cipherProvider,
    this.refCount = 0,
  });
}

/// Entry point for creating, opening, listing, deleting, backing up, and
/// restoring DyutiDB databases.
class DyutiDB {
  DyutiDB._();

  static final Map<String, _ActiveDatabaseSession> _activeSessions = {};
  static final AsyncRwLock _managerLock = AsyncRwLock();

  static Future<String> _resolveRootDirectory(String? directory) async {
    if (directory != null && directory.trim().isNotEmpty) {
      return directory;
    }
    return DyutiDbPlatform.instance.getDefaultStorageDirectory();
  }

  static CipherProvider _resolveCipherProvider(EncryptionConfig config) {
    return config.cipherProvider ?? const PlatformCipherProvider();
  }

  /// Creates a new database named [name] without opening a handle.
  ///
  /// Throws [DatabaseAlreadyExistsException] if the database already exists.
  static Future<DatabaseMetadata> createDatabase(
    String name, {
    String? directory,
    EncryptionConfig? encryption,
    int schemaVersion = 1,
  }) {
    return _managerLock.write(() async {
      Validators.validateDatabaseName(name);
      final rootDir = await _resolveRootDirectory(directory);
      final files = DatabaseFiles(rootDirectory: rootDir, databaseName: name);
      final encConfig = encryption ?? EncryptionConfig.disabled();
      final cipher = _resolveCipherProvider(encConfig);

      return _createDatabaseInternal(
        files: files,
        encryption: encConfig,
        cipherProvider: cipher,
        schemaVersion: schemaVersion,
      );
    });
  }

  /// Opens an existing database or creates it if [createIfMissing] is `true`.
  ///
  /// Automatically runs crash recovery and registered schema migrations before
  /// returning the [DyutiDatabase] handle.
  static Future<DyutiDatabase> open({
    required String name,
    String? directory,
    EncryptionConfig? encryption,
    CacheConfig cache = const CacheConfig(),
    int schemaVersion = 1,
    List<Migration> migrations = const [],
    bool createIfMissing = true,
  }) {
    return _managerLock.write(() async {
      Validators.validateDatabaseName(name);
      final rootDir = await _resolveRootDirectory(directory);
      final files = DatabaseFiles(rootDirectory: rootDir, databaseName: name);
      final canonicalDir = Directory(files.databaseDir).absolute.path;
      final encConfig = encryption ?? EncryptionConfig.disabled();
      final cipher = _resolveCipherProvider(encConfig);

      final existingSession = _activeSessions[canonicalDir];
      if (existingSession != null) {
        if (existingSession.storage.encryptionEnabled != encConfig.enabled) {
          throw const EncryptionException(
            'Database is already open with a different encryption configuration.',
          );
        }
        existingSession.refCount++;
        return DyutiDatabase.internal(
          storage: existingSession.storage,
          lock: existingSession.lock,
          cipherProvider: existingSession.cipherProvider,
          onClose: () => _releaseSession(canonicalDir),
        );
      }

      final manifestExists = await FileReader.exists(files.manifestFile);
      final dirExists = await Directory(files.databaseDir).exists();

      DatabaseMetadata manifest;
      if (!manifestExists && !dirExists) {
        if (!createIfMissing) {
          throw DatabaseNotFoundException('Database "$name" does not exist.');
        }
        manifest = await _createDatabaseInternal(
          files: files,
          encryption: encConfig,
          cipherProvider: cipher,
          schemaVersion: schemaVersion,
        );
      } else if (!manifestExists && dirExists) {
        throw DatabaseCorruptedException(
          'Database directory for "$name" exists without a manifest.json file.',
        );
      } else {
        final rawManifest = await FileReader.readString(files.manifestFile);
        manifest = DatabaseMetadata.fromJson(
          DyutiJsonDecoder.decodeMap(rawManifest, context: 'manifest.json'),
        );
        if (manifest.formatVersion > kCurrentFormatVersion ||
            manifest.storageFormatVersion > kCurrentStorageFormatVersion) {
          throw DatabaseCorruptedException(
            'Database "$name" uses unsupported format version '
            '${manifest.formatVersion}.',
          );
        }
        if (manifest.encryptionEnabled && !encConfig.enabled) {
          throw const EncryptionException(
            'Database is encrypted; EncryptionConfig.enabled() is required to open it.',
          );
        }
        if (!manifest.encryptionEnabled && encConfig.enabled) {
          throw const EncryptionException(
            'Database is unencrypted; cannot open with EncryptionConfig.enabled().',
          );
        }
      }

      EncryptionManager? encManager;
      if (manifest.encryptionEnabled) {
        encManager = EncryptionManager(cipher);
        await encManager.keyManager.ensureKeyAvailable(
          manifest.databaseId,
          manifest.keyVersion,
        );
      }

      await FileManager.writeLockFile(files);

      final storage = StorageEngine(
        files: files,
        manifest: manifest,
        cacheConfig: cache,
        encryptionManager: encManager,
      );

      try {
        await RecoveryEngine.recover(storage);
        if (schemaVersion != storage.manifest.schemaVersion) {
          await MigrationEngine.runMigrationsIfNeeded(
            storage: storage,
            targetVersion: schemaVersion,
            migrations: migrations,
          );
        }
      } catch (e) {
        try {
          await FileManager.releaseLockFile(files);
        } catch (_) {}
        rethrow;
      }

      final session = _ActiveDatabaseSession(
        storage: storage,
        lock: AsyncRwLock(),
        cipherProvider: cipher,
        refCount: 1,
      );
      _activeSessions[canonicalDir] = session;

      return DyutiDatabase.internal(
        storage: session.storage,
        lock: session.lock,
        cipherProvider: session.cipherProvider,
        onClose: () => _releaseSession(canonicalDir),
      );
    });
  }

  /// Lists the names of all databases in [directory] (or default app storage).
  static Future<List<String>> listDatabases({String? directory}) async {
    final rootDir = await _resolveRootDirectory(directory);
    final dbRoot = Directory(DatabaseFiles.databasesRootDir(rootDir));
    if (!await dbRoot.exists()) return const [];

    final names = <String>[];
    await for (final entity in dbRoot.list(followLinks: false)) {
      if (entity is Directory) {
        final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (name.startsWith('.')) continue;
        final manifestPath =
            '${entity.path}${Platform.pathSeparator}manifest.json';
        if (await File(manifestPath).exists()) {
          names.add(name);
        }
      }
    }
    names.sort();
    return names;
  }

  /// Checks whether database [name] exists on disk.
  static Future<bool> databaseExists(String name, {String? directory}) async {
    Validators.validateDatabaseName(name);
    final rootDir = await _resolveRootDirectory(directory);
    final files = DatabaseFiles(rootDirectory: rootDir, databaseName: name);
    return FileReader.exists(files.manifestFile);
  }

  /// Permanently deletes database [name], its files, and any associated
  /// Keystore/Keychain encryption keys.
  static Future<void> deleteDatabase(
    String name, {
    String? directory,
    CipherProvider? cipherProvider,
  }) {
    return _managerLock.write(() async {
      Validators.validateDatabaseName(name);
      final rootDir = await _resolveRootDirectory(directory);
      final files = DatabaseFiles(rootDirectory: rootDir, databaseName: name);
      final canonicalDir = Directory(files.databaseDir).absolute.path;

      if (_activeSessions.containsKey(canonicalDir)) {
        throw StorageException(
          'Cannot delete database "$name" while it is open. Close all handles first.',
        );
      }

      final dir = Directory(files.databaseDir);
      if (!await dir.exists()) {
        throw DatabaseNotFoundException('Database "$name" does not exist.');
      }

      DatabaseMetadata? manifest;
      if (await FileReader.exists(files.manifestFile)) {
        try {
          final raw = await FileReader.readString(files.manifestFile);
          manifest = DatabaseMetadata.fromJson(
            DyutiJsonDecoder.decodeMap(raw, context: 'manifest'),
          );
        } catch (_) {
          // Even if manifest is corrupted, allow deleting the directory.
        }
      }

      await dir.delete(recursive: true);

      if (manifest != null && manifest.encryptionEnabled) {
        final keyManager = KeyManager(
          cipherProvider ?? const PlatformCipherProvider(),
        );
        await keyManager.deleteAllKeyVersions(
          manifest.databaseId,
          manifest.keyVersion,
        );
      }
    });
  }

  /// Verifies the integrity of a backup directory before restoration.
  static Future<BackupVerificationResult> verifyBackup(String backupDir) {
    return BackupEngine.verifyBackup(backupDir);
  }

  /// Restores a verified full database backup into [targetName].
  static Future<DatabaseMetadata> restore({
    required String backupDir,
    required String targetName,
    String? directory,
    bool overwrite = false,
  }) {
    return _managerLock.write(() async {
      final rootDir = await _resolveRootDirectory(directory);
      final files = DatabaseFiles(
        rootDirectory: rootDir,
        databaseName: targetName,
      );
      final canonicalDir = Directory(files.databaseDir).absolute.path;
      if (_activeSessions.containsKey(canonicalDir)) {
        throw StorageException(
          'Cannot restore over database "$targetName" while it is open.',
        );
      }
      return BackupEngine.restoreDatabase(
        backupDir: backupDir,
        rootDirectory: rootDir,
        targetName: targetName,
        overwrite: overwrite,
      );
    });
  }

  /// Imports a portable passphrase-encrypted export file into [targetName].
  static Future<DatabaseMetadata> importEncrypted({
    required String sourceFilePath,
    required String targetName,
    required String passphrase,
    String? directory,
    EncryptionConfig? targetEncryption,
    CipherProvider? cipherProvider,
    bool overwrite = false,
  }) {
    return _managerLock.write(() async {
      final rootDir = await _resolveRootDirectory(directory);
      final files = DatabaseFiles(
        rootDirectory: rootDir,
        databaseName: targetName,
      );
      final canonicalDir = Directory(files.databaseDir).absolute.path;
      if (_activeSessions.containsKey(canonicalDir)) {
        throw StorageException(
          'Cannot import over database "$targetName" while it is open.',
        );
      }
      final enc = targetEncryption ?? EncryptionConfig.enabled();
      final cipher =
          cipherProvider ??
          enc.cipherProvider ??
          const PlatformCipherProvider();

      return BackupEngine.importEncrypted(
        sourceFilePath: sourceFilePath,
        rootDirectory: rootDir,
        targetName: targetName,
        passphrase: passphrase,
        cipherProvider: cipher,
        enableEncryption: enc.enabled,
        overwrite: overwrite,
      );
    });
  }

  static Future<DatabaseMetadata> _createDatabaseInternal({
    required DatabaseFiles files,
    required EncryptionConfig encryption,
    required CipherProvider cipherProvider,
    required int schemaVersion,
  }) async {
    final dir = Directory(files.databaseDir);
    if (await dir.exists() || await FileReader.exists(files.manifestFile)) {
      throw DatabaseAlreadyExistsException(
        'Database "${files.databaseName}" already exists.',
      );
    }

    final dbId = IdGenerator.uuidV4();
    if (encryption.enabled) {
      final km = KeyManager(cipherProvider);
      await km.generateKey(dbId, keyVersion: 1);
    }

    final now = DateTime.now().toUtc();
    final manifest = DatabaseMetadata(
      databaseId: dbId,
      name: files.databaseName,
      formatVersion: kCurrentFormatVersion,
      storageFormatVersion: kCurrentStorageFormatVersion,
      schemaVersion: schemaVersion,
      createdAt: now,
      updatedAt: now,
      encryptionEnabled: encryption.enabled,
      encryptionAlgorithm: encryption.enabled ? 'AES-256-GCM' : 'NONE',
      keyVersion: encryption.enabled ? 1 : 0,
      collections: const {},
    );

    try {
      await FileManager.ensureDatabaseDirectories(files);
      await AtomicWriter.writeStringAtomic(
        files.manifestFile,
        DyutiJsonEncoder.encodePretty(manifest.toJson()),
      );
    } catch (e) {
      if (encryption.enabled) {
        try {
          await KeyManager(cipherProvider).deleteKey(dbId, 1);
        } catch (_) {}
      }
      if (await dir.exists()) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
      rethrow;
    }

    return manifest;
  }

  static Future<void> _releaseSession(String canonicalDir) {
    return _managerLock.write(() async {
      final session = _activeSessions[canonicalDir];
      if (session == null) return;
      session.refCount--;
      if (session.refCount <= 0) {
        _activeSessions.remove(canonicalDir);
        await session.lock.write(() async {
          await session.storage.close();
          await FileManager.releaseLockFile(session.storage.files);
        });
      }
    });
  }
}
