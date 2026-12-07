import '../utils/path_utils.dart';
import '../utils/validators.dart';

/// Resolves all physical directories and files belonging to a single database.
class DatabaseFiles {
  /// Root directory containing `databases/<dbName>`.
  final String rootDirectory;

  /// Name of the database.
  final String databaseName;

  /// Canonical directory path of this database (`<root>/databases/<name>`).
  final String databaseDir;

  DatabaseFiles({required this.rootDirectory, required this.databaseName})
    : databaseDir = PathUtils.join(
        rootDirectory,
        'databases',
        Validators.validateDatabaseName(databaseName),
      );

  static String databasesRootDir(String rootDirectory) =>
      PathUtils.join(rootDirectory, 'databases');

  String get manifestFile => PathUtils.join(databaseDir, 'manifest.json');
  String get lockFile => PathUtils.join(databaseDir, 'db.lock');
  String get collectionsDir => PathUtils.join(databaseDir, 'collections');
  String get indexesDir => PathUtils.join(databaseDir, 'indexes');
  String get journalDir => PathUtils.join(databaseDir, 'journal');
  String get backupsDir => PathUtils.join(databaseDir, 'backups');
  String get txWalFile => PathUtils.join(journalDir, 'tx_wal.log');

  String collectionMetaFile(String collectionName) {
    final safe = Validators.validateCollectionName(collectionName);
    return PathUtils.join(collectionsDir, '$safe.meta.json');
  }

  String collectionDataFile(String collectionName) {
    final safe = Validators.validateCollectionName(collectionName);
    return PathUtils.join(collectionsDir, '$safe.data.json');
  }

  String collectionWalFile(String collectionName) {
    final safe = Validators.validateCollectionName(collectionName);
    return PathUtils.join(collectionsDir, '$safe.wal');
  }

  String indexFile(String collectionName, String indexName) {
    final safeCol = Validators.validateCollectionName(collectionName);
    final safeIdx = Validators.validateIndexName(indexName);
    return PathUtils.join(indexesDir, '${safeCol}__$safeIdx.idx.json');
  }
}
