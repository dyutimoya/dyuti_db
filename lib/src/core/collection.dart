import '../engine/backup_engine.dart';
import '../engine/query_engine.dart';
import '../engine/storage_engine.dart';
import '../models/backup_metadata.dart';
import '../models/document_metadata.dart';
import '../models/index_metadata.dart';
import '../query/query_builder.dart';
import '../query/query_filter.dart';
import '../utils/rw_lock.dart';
import '../utils/validators.dart';
import 'document.dart';

/// Handle to a logical collection inside a [DyutiDatabase].
class DyutiCollection {
  final String name;
  final StorageEngine _storage;
  final AsyncRwLock _lock;
  final void Function() _ensureOpen;

  DyutiCollection({
    required this.name,
    required this._storage,
    required this._lock,
    required this._ensureOpen,
  }) {
    Validators.validateCollectionName(name);
  }

  /// Returns a [DocumentReference] for [id].
  DocumentReference doc(String id) {
    _ensureOpen();
    Validators.validateDocumentId(id);
    return DocumentReference(this, id);
  }

  /// Inserts a single JSON document. Generates a secure unique ID if [id] is omitted.
  Future<DocumentSnapshot> insert(Map<String, dynamic> data, {String? id}) {
    _ensureOpen();
    return _lock.write(
      () => _storage.insert(collectionName: name, data: data, id: id),
    );
  }

  /// Inserts multiple documents atomically in a single WAL flush.
  ///
  /// Each entry may be either a plain `Map<String, dynamic>` or a record
  /// `({String? id, Map<String, dynamic> data})`. Let's provide a clear typed API
  /// accepting `List<Map<String, dynamic>>` and `insertManyWithIds` as well.
  Future<List<DocumentSnapshot>> insertMany(
    List<Map<String, dynamic>> documents,
  ) {
    _ensureOpen();
    return _lock.write(
      () => _storage.insertMany(
        collectionName: name,
        documents: [for (final doc in documents) (id: null, data: doc)],
      ),
    );
  }

  /// Inserts multiple documents with explicit or optional custom IDs atomically.
  Future<List<DocumentSnapshot>> insertManyWithIds(
    List<({String? id, Map<String, dynamic> data})> documents,
  ) {
    _ensureOpen();
    return _lock.write(
      () => _storage.insertMany(collectionName: name, documents: documents),
    );
  }

  /// Returns all documents currently stored in this collection.
  Future<List<DocumentSnapshot>> get() {
    _ensureOpen();
    return _lock.read(
      () => _storage.query(collectionName: name, spec: const QuerySpec()),
    );
  }

  /// Reads a single document by [id], or returns `null` if missing.
  Future<DocumentSnapshot?> getById(String id) {
    _ensureOpen();
    return _lock.read(() => _storage.getById(collectionName: name, id: id));
  }

  /// Partially updates an existing document by merging [patch] keys.
  /// Throws `DocumentNotFoundException` if [id] does not exist.
  Future<DocumentSnapshot> update(String id, Map<String, dynamic> patch) {
    _ensureOpen();
    return _lock.write(
      () => _storage.update(collectionName: name, id: id, patch: patch),
    );
  }

  /// Updates all documents matching optional [filter] (or all documents if null).
  Future<int> updateMany(Map<String, dynamic> patch, {QueryBuilder? where}) {
    _ensureOpen();
    return _lock.write(
      () => _storage.updateMany(
        collectionName: name,
        filter: where?.buildSpec().filter,
        patch: patch,
      ),
    );
  }

  /// Replaces an existing document's data completely.
  /// Throws `DocumentNotFoundException` if [id] does not exist.
  Future<DocumentSnapshot> replace(String id, Map<String, dynamic> data) {
    _ensureOpen();
    return _lock.write(
      () => _storage.replace(collectionName: name, id: id, data: data),
    );
  }

  /// Inserts or replaces document [id] with [data].
  Future<DocumentSnapshot> upsert(String id, Map<String, dynamic> data) {
    _ensureOpen();
    return _lock.write(
      () => _storage.upsert(collectionName: name, id: id, data: data),
    );
  }

  /// Deletes document [id]. Throws `DocumentNotFoundException` if missing.
  Future<void> delete(String id) {
    _ensureOpen();
    return _lock.write(() => _storage.delete(collectionName: name, id: id));
  }

  /// Deletes document [id] if present; returns `true` if removed.
  Future<bool> deleteIfExists(String id) {
    _ensureOpen();
    return _lock.write(
      () => _storage.deleteIfExists(collectionName: name, id: id),
    );
  }

  /// Deletes all documents matching optional [where] query filter (or all if omitted).
  Future<int> deleteMany({QueryBuilder? where}) {
    _ensureOpen();
    return _lock.write(
      () => _storage.deleteMany(
        collectionName: name,
        filter: where?.buildSpec().filter,
      ),
    );
  }

  /// Returns the total number of documents in this collection.
  Future<int> count() {
    _ensureOpen();
    return _lock.read(() => _storage.count(collectionName: name));
  }

  /// Checks whether document [id] exists in this collection.
  Future<bool> exists(String id) {
    _ensureOpen();
    return _lock.read(() => _storage.exists(collectionName: name, id: id));
  }

  /// Removes all documents from this collection while keeping the collection
  /// and its indexes intact.
  Future<void> clear() {
    _ensureOpen();
    return _lock.write(() => _storage.clearCollection(name));
  }

  /// Drops this collection permanently from the database.
  Future<void> dropCollection() {
    _ensureOpen();
    return _lock.write(() => _storage.deleteCollection(name));
  }

  /// Starts a fluent query on this collection.
  QueryBuilder query() {
    _ensureOpen();
    return QueryBuilder(
      executor: (spec) {
        _ensureOpen();
        return _lock.read(
          () => _storage.query(collectionName: name, spec: spec),
        );
      },
      countExecutor: (filter) {
        _ensureOpen();
        return _lock.read(
          () => _storage.count(collectionName: name, filter: filter),
        );
      },
    );
  }

  /// Starts a fluent query with an initial `where(field)` predicate.
  FieldConditionBuilder where(String field) => query().where(field);

  /// Creates a secondary index on [field] (supports dotted nested paths).
  Future<void> createIndex({
    required String name,
    required String field,
    bool unique = false,
  }) {
    _ensureOpen();
    return _lock.write(
      () => _storage.createIndex(
        collectionName: this.name,
        name: name,
        field: field,
        unique: unique,
      ),
    );
  }

  /// Drops secondary index [indexName] from this collection.
  Future<void> dropIndex(String indexName) {
    _ensureOpen();
    return _lock.write(
      () => _storage.dropIndex(collectionName: name, name: indexName),
    );
  }

  /// Lists definitions of all indexes registered on this collection.
  Future<List<IndexDefinition>> listIndexes() {
    _ensureOpen();
    return _lock.read(() async {
      if (!_storage.hasCollection(name)) return const [];
      final col = await _storage.loadCollection(name);
      return col.indexes.values.map((i) => i.definition).toList();
    });
  }

  /// Rebuilds all indexes on this collection from ground-truth documents.
  Future<void> rebuildIndexes() {
    _ensureOpen();
    return _lock.write(() => _storage.rebuildIndexes(name));
  }

  /// Validates that all persisted/in-memory indexes match collection documents.
  Future<bool> validateIndexes() {
    _ensureOpen();
    return _lock.read(() => _storage.validateIndexes(name));
  }

  /// Compacts this collection's WAL into its base snapshot atomically.
  Future<void> compact() {
    _ensureOpen();
    return _lock.write(() => _storage.checkpointCollection(name));
  }

  /// Creates an independent verified backup of this collection at [destinationDir].
  Future<BackupMetadata> backup(String destinationDir) {
    _ensureOpen();
    return _lock.write(
      () => BackupEngine.backupCollection(
        storage: _storage,
        collectionName: name,
        destinationDir: destinationDir,
      ),
    );
  }

  /// Utility helper to run an ad-hoc [QuerySpec].
  Future<List<DocumentSnapshot>> executeQuery(QuerySpec spec) {
    _ensureOpen();
    return _lock.read(() => _storage.query(collectionName: name, spec: spec));
  }

  /// Utility helper matching [QueryEngine] directly if needed.
  static bool matchesPredicate(
    Map<String, dynamic> data,
    QueryPredicate predicate,
  ) => QueryEngine.matchesPredicate(data, predicate);
}
