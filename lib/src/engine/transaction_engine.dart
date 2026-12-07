import 'dart:async';

import '../exceptions/dyuti_db_exception.dart';
import '../filesystem/atomic_writer.dart';
import '../models/document_metadata.dart';
import '../query/query_filter.dart';
import '../serialization/document_serializer.dart';
import '../utils/id_generator.dart';
import '../utils/validators.dart';
import 'index_engine.dart';
import 'journal_engine.dart';
import 'query_engine.dart';
import 'storage_engine.dart';

/// Per-collection working overlay used inside an active [TransactionContext].
class _StagedCollectionState {
  final String name;
  final Map<String, DocumentRecord> documents;
  final Map<String, CollectionIndex> indexes;
  int nextSeq;
  final List<CollectionWalFrame> pendingFrames = [];

  _StagedCollectionState({
    required this.name,
    required this.documents,
    required this.indexes,
    required this.nextSeq,
  });
}

/// Scoped transaction handle passed to `db.transaction((tx) async { ... })`.
class TransactionContext {
  final StorageEngine _storage;
  final String txId;
  final Map<String, _StagedCollectionState> _staged = {};
  final Set<String> _createdCollections = {};
  bool _completed = false;

  TransactionContext._(this._storage, this.txId);

  void _ensureActive() {
    if (_completed) {
      throw const TransactionException(
        'Cannot use transaction handle after transaction has completed.',
      );
    }
  }

  /// Returns a transactional handle to [collectionName].
  TransactionCollection collection(String collectionName) {
    _ensureActive();
    Validators.validateCollectionName(collectionName);
    return TransactionCollection._(this, collectionName);
  }

  Future<_StagedCollectionState> _getOrStageCollection(
    String collectionName, {
    required bool createIfMissing,
  }) async {
    _ensureActive();
    final existingStaged = _staged[collectionName];
    if (existingStaged != null) return existingStaged;

    if (!_storage.hasCollection(collectionName) &&
        !_createdCollections.contains(collectionName)) {
      if (!createIfMissing) {
        throw CollectionNotFoundException(
          'Collection "$collectionName" does not exist.',
        );
      }
      _createdCollections.add(collectionName);
      final emptyState = _StagedCollectionState(
        name: collectionName,
        documents: {},
        indexes: {},
        nextSeq: 0,
      );
      _staged[collectionName] = emptyState;
      return emptyState;
    }

    final loaded = await _storage.loadCollection(collectionName);
    final clonedDocs = <String, DocumentRecord>{};
    for (final entry in loaded.documents.entries) {
      clonedDocs[entry.key] = entry.value.copyWith();
    }
    final clonedIndexes = <String, CollectionIndex>{};
    for (final entry in loaded.indexes.entries) {
      clonedIndexes[entry.key] = CollectionIndex(entry.value.definition)
        ..rebuildFromDocuments(clonedDocs);
    }

    final state = _StagedCollectionState(
      name: collectionName,
      documents: clonedDocs,
      indexes: clonedIndexes,
      nextSeq: loaded.metadata.lastSeq,
    );
    _staged[collectionName] = state;
    return state;
  }

  Future<_StagedCollectionState?> _tryGetStagedCollection(
    String collectionName,
  ) async {
    _ensureActive();
    if (_staged.containsKey(collectionName)) return _staged[collectionName];
    if (!_storage.hasCollection(collectionName)) return null;
    return _getOrStageCollection(collectionName, createIfMissing: false);
  }
}

/// Transactional collection operations supporting read-your-own-writes and
/// atomic rollback.
class TransactionCollection {
  final TransactionContext _tx;
  final String name;

  TransactionCollection._(this._tx, this.name);

  Future<DocumentSnapshot> insert(
    Map<String, dynamic> data, {
    String? id,
  }) async {
    final state = await _tx._getOrStageCollection(name, createIfMissing: true);
    final docId = id != null
        ? Validators.validateDocumentId(id)
        : IdGenerator.generateDocumentId();
    if (state.documents.containsKey(docId)) {
      throw DuplicateDocumentException(
        'Document "$docId" already exists in "$name".',
      );
    }
    final clean = DocumentSerializer.prepareDocumentData(data);
    for (final idx in state.indexes.values) {
      idx.validateConstraint(docId, clean);
    }

    final now = DateTime.now().toUtc();
    final record = DocumentRecord(
      id: docId,
      version: 1,
      createdAt: now,
      updatedAt: now,
      data: clean,
    );
    state.nextSeq++;
    state.documents[docId] = record;
    for (final idx in state.indexes.values) {
      idx.indexDocument(docId, clean);
    }
    state.pendingFrames.add(
      CollectionWalFrame(
        seq: state.nextSeq,
        op: WalOperationType.put,
        docId: docId,
        record: record,
        txId: _tx.txId,
      ),
    );
    return record.toSnapshot();
  }

  Future<DocumentSnapshot?> getById(String id) async {
    Validators.validateDocumentId(id);
    final state = await _tx._tryGetStagedCollection(name);
    return state?.documents[id]?.toSnapshot();
  }

  Future<List<DocumentSnapshot>> get() async {
    final state = await _tx._tryGetStagedCollection(name);
    if (state == null) return const [];
    return QueryEngine.execute(
      spec: const QuerySpec(),
      documents: state.documents,
      indexes: state.indexes,
    );
  }

  Future<bool> exists(String id) async {
    Validators.validateDocumentId(id);
    final state = await _tx._tryGetStagedCollection(name);
    return state?.documents.containsKey(id) ?? false;
  }

  Future<int> count() async {
    final state = await _tx._tryGetStagedCollection(name);
    return state?.documents.length ?? 0;
  }

  Future<DocumentSnapshot> update(String id, Map<String, dynamic> patch) async {
    Validators.validateDocumentId(id);
    final state = await _tx._tryGetStagedCollection(name);
    final existing = state?.documents[id];
    if (state == null || existing == null) {
      throw DocumentNotFoundException(
        'Document "$id" not found in collection "$name".',
      );
    }
    final cleanPatch = DocumentSerializer.prepareDocumentData(patch);
    final merged = Validators.sanitizeDocumentMap(existing.data)
      ..addAll(cleanPatch);
    for (final idx in state.indexes.values) {
      idx.validateConstraint(id, merged);
    }

    final now = DateTime.now().toUtc();
    final updated = DocumentRecord(
      id: id,
      version: existing.version + 1,
      createdAt: existing.createdAt,
      updatedAt: now,
      data: merged,
    );
    state.nextSeq++;
    state.documents[id] = updated;
    for (final idx in state.indexes.values) {
      idx.indexDocument(id, merged);
    }
    state.pendingFrames.add(
      CollectionWalFrame(
        seq: state.nextSeq,
        op: WalOperationType.put,
        docId: id,
        record: updated,
        txId: _tx.txId,
      ),
    );
    return updated.toSnapshot();
  }

  Future<DocumentSnapshot> replace(String id, Map<String, dynamic> data) async {
    Validators.validateDocumentId(id);
    final state = await _tx._tryGetStagedCollection(name);
    final existing = state?.documents[id];
    if (state == null || existing == null) {
      throw DocumentNotFoundException(
        'Document "$id" not found in collection "$name".',
      );
    }
    final clean = DocumentSerializer.prepareDocumentData(data);
    for (final idx in state.indexes.values) {
      idx.validateConstraint(id, clean);
    }

    final now = DateTime.now().toUtc();
    final replaced = DocumentRecord(
      id: id,
      version: existing.version + 1,
      createdAt: existing.createdAt,
      updatedAt: now,
      data: clean,
    );
    state.nextSeq++;
    state.documents[id] = replaced;
    for (final idx in state.indexes.values) {
      idx.indexDocument(id, clean);
    }
    state.pendingFrames.add(
      CollectionWalFrame(
        seq: state.nextSeq,
        op: WalOperationType.put,
        docId: id,
        record: replaced,
        txId: _tx.txId,
      ),
    );
    return replaced.toSnapshot();
  }

  Future<DocumentSnapshot> upsert(String id, Map<String, dynamic> data) async {
    Validators.validateDocumentId(id);
    final state = await _tx._getOrStageCollection(name, createIfMissing: true);
    final existing = state.documents[id];
    final clean = DocumentSerializer.prepareDocumentData(data);
    for (final idx in state.indexes.values) {
      idx.validateConstraint(id, clean);
    }

    final now = DateTime.now().toUtc();
    final record = DocumentRecord(
      id: id,
      version: existing != null ? existing.version + 1 : 1,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
      data: clean,
    );
    state.nextSeq++;
    state.documents[id] = record;
    for (final idx in state.indexes.values) {
      idx.indexDocument(id, clean);
    }
    state.pendingFrames.add(
      CollectionWalFrame(
        seq: state.nextSeq,
        op: WalOperationType.put,
        docId: id,
        record: record,
        txId: _tx.txId,
      ),
    );
    return record.toSnapshot();
  }

  Future<void> delete(String id) async {
    Validators.validateDocumentId(id);
    final state = await _tx._tryGetStagedCollection(name);
    if (state == null || !state.documents.containsKey(id)) {
      throw DocumentNotFoundException(
        'Document "$id" not found in collection "$name".',
      );
    }
    state.nextSeq++;
    state.documents.remove(id);
    for (final idx in state.indexes.values) {
      idx.removeDocument(id);
    }
    state.pendingFrames.add(
      CollectionWalFrame(
        seq: state.nextSeq,
        op: WalOperationType.delete,
        docId: id,
        txId: _tx.txId,
      ),
    );
  }
}

/// Coordinates ACID multi-collection transactions via two-phase WAL commit.
class TransactionEngine {
  TransactionEngine._();

  /// Executes [action] inside an isolated, atomic transaction against [storage].
  ///
  /// Callers must already hold the database exclusive write lock.
  static Future<T> execute<T>(
    StorageEngine storage,
    FutureOr<T> Function(TransactionContext tx) action,
  ) async {
    final txId = IdGenerator.generateTransactionId();
    final tx = TransactionContext._(storage, txId);

    late final T result;
    try {
      result = await action(tx);
    } catch (e) {
      tx._completed = true;
      rethrow;
    }

    tx._completed = true;

    // Collect all staged operations across collections.
    final allOps = <TxStagedOperation>[];
    for (final state in tx._staged.values) {
      for (final frame in state.pendingFrames) {
        allOps.add(TxStagedOperation(collection: state.name, frame: frame));
      }
    }

    if (allOps.isEmpty && tx._createdCollections.isEmpty) {
      return result;
    }

    // Create any newly referenced collections cleanly before writing WAL.
    for (final colName in tx._createdCollections) {
      await storage.createCollection(colName, ignoreIfExists: true);
    }

    if (allOps.isNotEmpty) {
      final txWalPath = storage.files.txWalFile;
      final now = DateTime.now().toUtc();

      // 1. Prepare record (contains full redo operations).
      await storage.journalEngine.appendTxEntry(
        txWalPath: txWalPath,
        entry: TxWalEntry(
          stage: TxWalStage.prepare,
          txId: txId,
          timestamp: now,
          operations: allOps,
        ),
      );

      // 2. Commit marker (durability point).
      await storage.journalEngine.appendTxEntry(
        txWalPath: txWalPath,
        entry: TxWalEntry(
          stage: TxWalStage.commit,
          txId: txId,
          timestamp: DateTime.now().toUtc(),
        ),
      );

      // 3. Apply to target collection WALs & in-memory state/indexes.
      await storage.applyTransactionOperations(allOps, txId: txId);

      // 4. Mark done & compact tx_wal cleanly.
      await storage.journalEngine.appendTxEntry(
        txWalPath: txWalPath,
        entry: TxWalEntry(
          stage: TxWalStage.done,
          txId: txId,
          timestamp: DateTime.now().toUtc(),
        ),
      );
      await AtomicWriter.writeBytesAtomic(txWalPath, const []);
    }

    return result;
  }
}
