import 'dart:collection';
import 'dart:io';

import '../encryption/encryption_manager.dart';
import '../encryption/encryption_metadata.dart';
import '../exceptions/dyuti_db_exception.dart';
import '../filesystem/atomic_writer.dart';
import '../filesystem/database_files.dart';
import '../filesystem/file_reader.dart';
import '../models/collection_metadata.dart';
import '../models/database_config.dart';
import '../models/database_metadata.dart';
import '../models/document_metadata.dart';
import '../models/index_metadata.dart';
import '../query/query_filter.dart';
import '../serialization/document_serializer.dart';
import '../serialization/json_decoder.dart';
import '../serialization/json_encoder.dart';
import '../utils/id_generator.dart';
import '../utils/validators.dart';
import 'index_engine.dart';
import 'journal_engine.dart';
import 'query_engine.dart';

/// In-memory materialized state of a single collection in the LRU cache.
class LoadedCollection {
  CollectionMetadata metadata;
  final Map<String, DocumentRecord> documents;
  final Map<String, CollectionIndex> indexes;
  int walFramesSinceCheckpoint;

  LoadedCollection({
    required this.metadata,
    required this.documents,
    required this.indexes,
    this.walFramesSinceCheckpoint = 0,
  });
}

/// Core storage engine managing manifest, LRU collection cache, incremental WAL
/// writes, snapshot checkpointing, indexes, and key rotation.
class StorageEngine {
  final DatabaseFiles files;
  final CacheConfig cacheConfig;
  final EncryptionManager? encryptionManager;

  DatabaseMetadata manifest;
  JournalEngine journalEngine;
  IndexEngine indexEngine;

  /// LRU cache ordered from least-recently-used (first) to most-recently-used (last).
  final LinkedHashMap<String, LoadedCollection> _cache = LinkedHashMap();

  StorageEngine({
    required this.files,
    required this.manifest,
    required this.cacheConfig,
    required this.encryptionManager,
  }) : journalEngine = JournalEngine(
         databaseId: manifest.databaseId,
         encryptionEnabled: manifest.encryptionEnabled,
         keyVersion: manifest.keyVersion,
         encryptionManager: encryptionManager,
       ),
       indexEngine = IndexEngine(
         files: files,
         databaseId: manifest.databaseId,
         encryptionEnabled: manifest.encryptionEnabled,
         keyVersion: manifest.keyVersion,
         encryptionManager: encryptionManager,
       );

  String get databaseId => manifest.databaseId;
  bool get encryptionEnabled => manifest.encryptionEnabled;

  /// Persists the updated [manifest] atomically.
  Future<void> saveManifest(DatabaseMetadata updated) async {
    manifest = updated;
    await AtomicWriter.writeStringAtomic(
      files.manifestFile,
      DyutiJsonEncoder.encodePretty(manifest.toJson()),
    );
  }

  /// Returns whether [collectionName] is registered in the manifest.
  bool hasCollection(String collectionName) =>
      manifest.collections.containsKey(collectionName);

  /// Lists all collection names registered in this database.
  List<String> listCollections() => manifest.collections.keys.toList()..sort();

  /// Creates a new empty collection on disk and registers it in the manifest.
  Future<void> createCollection(
    String collectionName, {
    bool ignoreIfExists = false,
  }) async {
    Validators.validateCollectionName(collectionName);
    if (manifest.collections.containsKey(collectionName)) {
      if (ignoreIfExists) return;
      throw CollectionAlreadyExistsException(
        'Collection "$collectionName" already exists in database "${manifest.name}".',
      );
    }

    final now = DateTime.now().toUtc();
    final meta = CollectionMetadata(
      collection: collectionName,
      formatVersion: kCurrentFormatVersion,
      version: 1,
      checkpointSeq: 0,
      lastSeq: 0,
      documentCount: 0,
      createdAt: now,
      updatedAt: now,
    );

    await _writeSnapshotFile(
      collectionName: collectionName,
      metadata: meta,
      documents: const {},
    );
    await AtomicWriter.writeStringAtomic(
      files.collectionMetaFile(collectionName),
      DyutiJsonEncoder.encodePretty(meta.toJson()),
    );
    await AtomicWriter.writeBytesAtomic(
      files.collectionWalFile(collectionName),
      const [],
    );

    final updatedCollections = Map<String, CollectionRegistryEntry>.from(
      manifest.collections,
    );
    updatedCollections[collectionName] = CollectionRegistryEntry(
      name: collectionName,
      version: 1,
      createdAt: now,
      updatedAt: now,
    );
    await saveManifest(
      manifest.copyWith(updatedAt: now, collections: updatedCollections),
    );

    await _putInCache(
      collectionName,
      LoadedCollection(metadata: meta, documents: {}, indexes: {}),
    );
  }

  /// Ensures [collectionName] exists (creating lazily if absent) and loads it.
  Future<LoadedCollection> getOrCreateCollection(String collectionName) async {
    Validators.validateCollectionName(collectionName);
    if (!manifest.collections.containsKey(collectionName)) {
      await createCollection(collectionName);
    }
    return loadCollection(collectionName);
  }

  /// Loads [collectionName] from cache or disk (snapshot + WAL replay).
  Future<LoadedCollection> loadCollection(String collectionName) async {
    Validators.validateCollectionName(collectionName);
    if (!manifest.collections.containsKey(collectionName)) {
      throw CollectionNotFoundException(
        'Collection "$collectionName" does not exist.',
      );
    }

    final cached = _cache.remove(collectionName);
    if (cached != null) {
      _cache[collectionName] = cached; // Move to MRU tail.
      return cached;
    }

    final metaPath = files.collectionMetaFile(collectionName);
    final dataPath = files.collectionDataFile(collectionName);
    final walPath = files.collectionWalFile(collectionName);

    if (!await FileReader.exists(metaPath) ||
        !await FileReader.exists(dataPath)) {
      throw DatabaseCorruptedException(
        'Missing collection storage files for "$collectionName".',
      );
    }

    final metaJson = DyutiJsonDecoder.decodeMap(
      await FileReader.readString(metaPath),
      context: 'collection metadata ($collectionName)',
    );
    var meta = CollectionMetadata.fromJson(metaJson);

    final snapshot = await _readSnapshotFile(collectionName);
    final documents = Map<String, DocumentRecord>.from(snapshot.documents);

    // Replay any WAL frames newer than snapshot.checkpointSeq.
    final walResult = await journalEngine.readCollectionWal(
      walPath: walPath,
      collectionName: collectionName,
    );
    var maxSeq = snapshot.checkpointSeq;
    var replayedFrames = 0;
    for (final frame in walResult.frames) {
      if (frame.seq <= snapshot.checkpointSeq) {
        continue;
      }
      _applyFrameInMemory(documents, frame);
      if (frame.seq > maxSeq) maxSeq = frame.seq;
      replayedFrames++;
    }

    meta = meta.copyWith(
      checkpointSeq: snapshot.checkpointSeq,
      lastSeq: maxSeq > meta.lastSeq ? maxSeq : meta.lastSeq,
      documentCount: documents.length,
    );

    // Load registered indexes; rebuild from collection documents if an index
    // file is missing or corrupted (indexes are derived, never source of truth).
    final registryEntry = manifest.collections[collectionName]!;
    final defByName = {for (final d in meta.indexDefinitions) d.name: d};
    final indexes = <String, CollectionIndex>{};
    for (final idxName in registryEntry.indexes) {
      CollectionIndex? loadedIdx;
      try {
        loadedIdx = await indexEngine.loadOrRebuildIndex(
          collectionName: collectionName,
          indexName: idxName,
          documents: documents,
        );
      } on DatabaseCorruptedException {
        loadedIdx = null;
      }
      if (loadedIdx == null && defByName.containsKey(idxName)) {
        loadedIdx = CollectionIndex(defByName[idxName]!)
          ..rebuildFromDocuments(documents);
        await indexEngine.persistIndex(collectionName, loadedIdx);
      }
      if (loadedIdx != null) {
        indexes[idxName] = loadedIdx;
      }
    }

    final loaded = LoadedCollection(
      metadata: meta,
      documents: documents,
      indexes: indexes,
      walFramesSinceCheckpoint: replayedFrames,
    );
    await _putInCache(collectionName, loaded);
    return loaded;
  }

  /// Deletes a collection and all its storage and index files.
  Future<void> deleteCollection(String collectionName) async {
    Validators.validateCollectionName(collectionName);
    final entry = manifest.collections[collectionName];
    if (entry == null) {
      throw CollectionNotFoundException(
        'Collection "$collectionName" does not exist.',
      );
    }

    _cache.remove(collectionName);

    for (final idxName in entry.indexes) {
      await indexEngine.deleteIndexFile(collectionName, idxName);
    }
    for (final path in [
      files.collectionWalFile(collectionName),
      files.collectionDataFile(collectionName),
      files.collectionMetaFile(collectionName),
    ]) {
      final f = File(path);
      if (await f.exists()) {
        await f.delete();
      }
    }

    final updatedCollections = Map<String, CollectionRegistryEntry>.from(
      manifest.collections,
    )..remove(collectionName);
    await saveManifest(
      manifest.copyWith(
        updatedAt: DateTime.now().toUtc(),
        collections: updatedCollections,
      ),
    );
  }

  /// Safely renames [oldName] to [newName], re-binding encrypted AAD contexts.
  Future<void> renameCollection(String oldName, String newName) async {
    Validators.validateCollectionName(oldName);
    Validators.validateCollectionName(newName);
    if (oldName == newName) return;

    final oldEntry = manifest.collections[oldName];
    if (oldEntry == null) {
      throw CollectionNotFoundException(
        'Collection "$oldName" does not exist.',
      );
    }
    if (manifest.collections.containsKey(newName)) {
      throw CollectionAlreadyExistsException(
        'Collection "$newName" already exists.',
      );
    }

    final loaded = await loadCollection(oldName);
    await checkpointCollection(oldName);

    final now = DateTime.now().toUtc();
    final newMeta = loaded.metadata.copyWith(
      collection: newName,
      updatedAt: now,
    );

    // Write new files (with new AAD context when encrypted) before removing old.
    await _writeSnapshotFile(
      collectionName: newName,
      metadata: newMeta,
      documents: loaded.documents,
    );
    await AtomicWriter.writeStringAtomic(
      files.collectionMetaFile(newName),
      DyutiJsonEncoder.encodePretty(newMeta.toJson()),
    );
    await AtomicWriter.writeBytesAtomic(
      files.collectionWalFile(newName),
      const [],
    );
    for (final idx in loaded.indexes.values) {
      await indexEngine.persistIndex(newName, idx);
    }

    // Commit manifest update atomically.
    final updatedCollections = Map<String, CollectionRegistryEntry>.from(
      manifest.collections,
    )..remove(oldName);
    updatedCollections[newName] = oldEntry.copyWith(
      name: newName,
      updatedAt: now,
    );
    await saveManifest(
      manifest.copyWith(updatedAt: now, collections: updatedCollections),
    );

    // Swap cache & delete old files.
    _cache.remove(oldName);
    await _putInCache(
      newName,
      LoadedCollection(
        metadata: newMeta,
        documents: loaded.documents,
        indexes: loaded.indexes,
      ),
    );

    for (final idxName in oldEntry.indexes) {
      await indexEngine.deleteIndexFile(oldName, idxName);
    }
    for (final path in [
      files.collectionWalFile(oldName),
      files.collectionDataFile(oldName),
      files.collectionMetaFile(oldName),
    ]) {
      final f = File(path);
      if (await f.exists()) await f.delete();
    }
  }

  /// Inserts a single document into [collectionName] using incremental WAL append.
  Future<DocumentSnapshot> insert({
    required String collectionName,
    required Map<String, dynamic> data,
    String? id,
  }) async {
    final results = await insertMany(
      collectionName: collectionName,
      documents: [(id: id, data: data)],
    );
    return results.first;
  }

  /// Inserts multiple documents atomically into [collectionName] in one WAL flush.
  Future<List<DocumentSnapshot>> insertMany({
    required String collectionName,
    required List<({String? id, Map<String, dynamic> data})> documents,
  }) async {
    if (documents.isEmpty) return const [];
    final col = await getOrCreateCollection(collectionName);
    final now = DateTime.now().toUtc();

    final prepared = <DocumentRecord>[];
    final batchIds = <String>{};
    final uniqueIndexes = [
      for (final idx in col.indexes.values)
        if (idx.definition.unique) idx,
    ];
    final batchSeenKeys = <String, Map<String, String>>{
      for (final idx in uniqueIndexes) idx.definition.name: <String, String>{},
    };

    for (final item in documents) {
      final docId = item.id != null
          ? Validators.validateDocumentId(item.id!)
          : IdGenerator.generateDocumentId();
      if (col.documents.containsKey(docId) || !batchIds.add(docId)) {
        throw DuplicateDocumentException(
          'Document with ID "$docId" already exists in "$collectionName".',
        );
      }
      final cleanData = DocumentSerializer.prepareDocumentData(item.data);
      for (final idx in uniqueIndexes) {
        idx.validateConstraint(docId, cleanData);
        final lookup = lookupFieldPath(cleanData, idx.fieldSegments);
        if (lookup.present) {
          final key = CollectionIndex.canonicalKey(lookup.value);
          if (key != null) {
            final seen = batchSeenKeys[idx.definition.name]!;
            final prevId = seen[key];
            if (prevId != null && prevId != docId) {
              throw DuplicateDocumentException(
                'Unique index "${idx.definition.name}" on field "${idx.definition.field}" '
                'violated within batch by document "$docId".',
              );
            }
            seen[key] = docId;
          }
        }
      }
      prepared.add(
        DocumentRecord(
          id: docId,
          version: 1,
          createdAt: now,
          updatedAt: now,
          data: cleanData,
        ),
      );
    }

    var seq = col.metadata.lastSeq;
    final frames = <CollectionWalFrame>[];
    for (final rec in prepared) {
      seq++;
      frames.add(
        CollectionWalFrame(
          seq: seq,
          op: WalOperationType.put,
          docId: rec.id,
          record: rec,
        ),
      );
    }

    await journalEngine.appendCollectionFrames(
      walPath: files.collectionWalFile(collectionName),
      collectionName: collectionName,
      frames: frames,
    );

    for (final rec in prepared) {
      col.documents[rec.id] = rec;
      for (final idx in col.indexes.values) {
        idx.indexDocument(rec.id, rec.data);
      }
    }

    await _postMutationUpdate(
      collectionName: collectionName,
      col: col,
      newLastSeq: seq,
      addedFrames: frames.length,
      now: now,
    );

    return prepared.map((r) => r.toSnapshot()).toList();
  }

  /// Reads a single document by ID, or returns `null` if absent.
  Future<DocumentSnapshot?> getById({
    required String collectionName,
    required String id,
  }) async {
    Validators.validateDocumentId(id);
    if (!hasCollection(collectionName)) return null;
    final col = await loadCollection(collectionName);
    return col.documents[id]?.toSnapshot();
  }

  /// Checks whether document [id] exists in [collectionName].
  Future<bool> exists({
    required String collectionName,
    required String id,
  }) async {
    Validators.validateDocumentId(id);
    if (!hasCollection(collectionName)) return false;
    final col = await loadCollection(collectionName);
    return col.documents.containsKey(id);
  }

  /// Counts documents matching optional [filter] in [collectionName].
  Future<int> count({
    required String collectionName,
    QueryPredicate? filter,
  }) async {
    if (!hasCollection(collectionName)) return 0;
    final col = await loadCollection(collectionName);
    return QueryEngine.count(
      filter: filter,
      documents: col.documents,
      indexes: col.indexes,
    );
  }

  /// Executes [spec] against [collectionName].
  Future<List<DocumentSnapshot>> query({
    required String collectionName,
    required QuerySpec spec,
  }) async {
    if (!hasCollection(collectionName)) return const [];
    final col = await loadCollection(collectionName);
    return QueryEngine.execute(
      spec: spec,
      documents: col.documents,
      indexes: col.indexes,
    );
  }

  /// Partially updates an existing document (merging top-level keys of [patch]).
  /// Throws [DocumentNotFoundException] if missing.
  Future<DocumentSnapshot> update({
    required String collectionName,
    required String id,
    required Map<String, dynamic> patch,
  }) async {
    Validators.validateDocumentId(id);
    if (!hasCollection(collectionName)) {
      throw DocumentNotFoundException(
        'Document "$id" not found: collection "$collectionName" does not exist.',
      );
    }
    final col = await loadCollection(collectionName);
    final existing = col.documents[id];
    if (existing == null) {
      throw DocumentNotFoundException(
        'Document "$id" not found in collection "$collectionName".',
      );
    }

    final cleanPatch = DocumentSerializer.prepareDocumentData(patch);
    final merged = Validators.sanitizeDocumentMap(existing.data)
      ..addAll(cleanPatch);

    for (final idx in col.indexes.values) {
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

    final seq = col.metadata.lastSeq + 1;
    final frame = CollectionWalFrame(
      seq: seq,
      op: WalOperationType.put,
      docId: id,
      record: updated,
    );

    await journalEngine.appendCollectionFrames(
      walPath: files.collectionWalFile(collectionName),
      collectionName: collectionName,
      frames: [frame],
    );

    col.documents[id] = updated;
    for (final idx in col.indexes.values) {
      idx.indexDocument(id, updated.data);
    }

    await _postMutationUpdate(
      collectionName: collectionName,
      col: col,
      newLastSeq: seq,
      addedFrames: 1,
      now: now,
    );

    return updated.toSnapshot();
  }

  /// Updates all documents matching [filter] (or all documents if [filter] is null).
  Future<int> updateMany({
    required String collectionName,
    QueryPredicate? filter,
    required Map<String, dynamic> patch,
  }) async {
    if (!hasCollection(collectionName)) return 0;
    final col = await loadCollection(collectionName);
    final cleanPatch = DocumentSerializer.prepareDocumentData(patch);

    final targets = <DocumentRecord>[];
    for (final rec in col.documents.values) {
      if (filter == null || QueryEngine.matchesPredicate(rec.data, filter)) {
        targets.add(rec);
      }
    }
    if (targets.isEmpty) return 0;

    final now = DateTime.now().toUtc();
    final uniqueIndexes = [
      for (final idx in col.indexes.values)
        if (idx.definition.unique) idx,
    ];
    final updatingIds = {for (final r in targets) r.id};
    final batchSeenKeys = <String, Map<String, String>>{
      for (final idx in uniqueIndexes) idx.definition.name: <String, String>{},
    };
    final updatedRecords = <DocumentRecord>[];

    for (final existing in targets) {
      final merged = Validators.sanitizeDocumentMap(existing.data)
        ..addAll(DocumentSerializer.prepareDocumentData(cleanPatch));
      for (final idx in uniqueIndexes) {
        final lookup = lookupFieldPath(merged, idx.fieldSegments);
        if (lookup.present) {
          final key = CollectionIndex.canonicalKey(lookup.value);
          if (key != null) {
            final conflictingOutside = idx
                .lookupEquals(lookup.value)
                .any((otherId) => !updatingIds.contains(otherId));
            if (conflictingOutside) {
              throw DuplicateDocumentException(
                'Unique index "${idx.definition.name}" on field "${idx.definition.field}" '
                'violated by document "${existing.id}".',
              );
            }
            final seen = batchSeenKeys[idx.definition.name]!;
            final prevId = seen[key];
            if (prevId != null && prevId != existing.id) {
              throw DuplicateDocumentException(
                'Unique index "${idx.definition.name}" on field "${idx.definition.field}" '
                'violated within batch by document "${existing.id}".',
              );
            }
            seen[key] = existing.id;
          }
        }
      }
      updatedRecords.add(
        DocumentRecord(
          id: existing.id,
          version: existing.version + 1,
          createdAt: existing.createdAt,
          updatedAt: now,
          data: merged,
        ),
      );
    }

    var seq = col.metadata.lastSeq;
    final frames = <CollectionWalFrame>[];
    for (final rec in updatedRecords) {
      seq++;
      frames.add(
        CollectionWalFrame(
          seq: seq,
          op: WalOperationType.put,
          docId: rec.id,
          record: rec,
        ),
      );
    }

    await journalEngine.appendCollectionFrames(
      walPath: files.collectionWalFile(collectionName),
      collectionName: collectionName,
      frames: frames,
    );

    for (final rec in updatedRecords) {
      col.documents[rec.id] = rec;
      for (final idx in col.indexes.values) {
        idx.indexDocument(rec.id, rec.data);
      }
    }

    await _postMutationUpdate(
      collectionName: collectionName,
      col: col,
      newLastSeq: seq,
      addedFrames: frames.length,
      now: now,
    );
    return updatedRecords.length;
  }

  /// Completely replaces an existing document's data.
  /// Throws [DocumentNotFoundException] if missing.
  Future<DocumentSnapshot> replace({
    required String collectionName,
    required String id,
    required Map<String, dynamic> data,
  }) async {
    Validators.validateDocumentId(id);
    if (!hasCollection(collectionName)) {
      throw DocumentNotFoundException(
        'Document "$id" not found: collection "$collectionName" does not exist.',
      );
    }
    final col = await loadCollection(collectionName);
    final existing = col.documents[id];
    if (existing == null) {
      throw DocumentNotFoundException(
        'Document "$id" not found in collection "$collectionName".',
      );
    }

    final cleanData = DocumentSerializer.prepareDocumentData(data);
    for (final idx in col.indexes.values) {
      idx.validateConstraint(id, cleanData);
    }

    final now = DateTime.now().toUtc();
    final replaced = DocumentRecord(
      id: id,
      version: existing.version + 1,
      createdAt: existing.createdAt,
      updatedAt: now,
      data: cleanData,
    );

    final seq = col.metadata.lastSeq + 1;
    await journalEngine.appendCollectionFrames(
      walPath: files.collectionWalFile(collectionName),
      collectionName: collectionName,
      frames: [
        CollectionWalFrame(
          seq: seq,
          op: WalOperationType.put,
          docId: id,
          record: replaced,
        ),
      ],
    );

    col.documents[id] = replaced;
    for (final idx in col.indexes.values) {
      idx.indexDocument(id, replaced.data);
    }

    await _postMutationUpdate(
      collectionName: collectionName,
      col: col,
      newLastSeq: seq,
      addedFrames: 1,
      now: now,
    );
    return replaced.toSnapshot();
  }

  /// Inserts or replaces document [id] with [data].
  Future<DocumentSnapshot> upsert({
    required String collectionName,
    required String id,
    required Map<String, dynamic> data,
  }) async {
    Validators.validateDocumentId(id);
    final col = await getOrCreateCollection(collectionName);
    final existing = col.documents[id];
    final cleanData = DocumentSerializer.prepareDocumentData(data);

    for (final idx in col.indexes.values) {
      idx.validateConstraint(id, cleanData);
    }

    final now = DateTime.now().toUtc();
    final record = DocumentRecord(
      id: id,
      version: existing != null ? existing.version + 1 : 1,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
      data: cleanData,
    );

    final seq = col.metadata.lastSeq + 1;
    await journalEngine.appendCollectionFrames(
      walPath: files.collectionWalFile(collectionName),
      collectionName: collectionName,
      frames: [
        CollectionWalFrame(
          seq: seq,
          op: WalOperationType.put,
          docId: id,
          record: record,
        ),
      ],
    );

    col.documents[id] = record;
    for (final idx in col.indexes.values) {
      idx.indexDocument(id, record.data);
    }

    await _postMutationUpdate(
      collectionName: collectionName,
      col: col,
      newLastSeq: seq,
      addedFrames: 1,
      now: now,
    );
    return record.toSnapshot();
  }

  /// Deletes document [id]. Throws [DocumentNotFoundException] if missing.
  Future<void> delete({
    required String collectionName,
    required String id,
  }) async {
    final deleted = await deleteIfExists(
      collectionName: collectionName,
      id: id,
    );
    if (!deleted) {
      throw DocumentNotFoundException(
        'Document "$id" not found in collection "$collectionName".',
      );
    }
  }

  /// Deletes document [id] if it exists; returns `true` if deleted.
  Future<bool> deleteIfExists({
    required String collectionName,
    required String id,
  }) async {
    Validators.validateDocumentId(id);
    if (!hasCollection(collectionName)) return false;
    final col = await loadCollection(collectionName);
    if (!col.documents.containsKey(id)) return false;

    final now = DateTime.now().toUtc();
    final seq = col.metadata.lastSeq + 1;
    await journalEngine.appendCollectionFrames(
      walPath: files.collectionWalFile(collectionName),
      collectionName: collectionName,
      frames: [
        CollectionWalFrame(seq: seq, op: WalOperationType.delete, docId: id),
      ],
    );

    col.documents.remove(id);
    for (final idx in col.indexes.values) {
      idx.removeDocument(id);
    }

    await _postMutationUpdate(
      collectionName: collectionName,
      col: col,
      newLastSeq: seq,
      addedFrames: 1,
      now: now,
    );
    return true;
  }

  /// Deletes all documents matching [filter] (or all documents if null).
  Future<int> deleteMany({
    required String collectionName,
    QueryPredicate? filter,
  }) async {
    if (!hasCollection(collectionName)) return 0;
    final col = await loadCollection(collectionName);
    final idsToDelete = <String>[];
    for (final rec in col.documents.values) {
      if (filter == null || QueryEngine.matchesPredicate(rec.data, filter)) {
        idsToDelete.add(rec.id);
      }
    }
    if (idsToDelete.isEmpty) return 0;

    final now = DateTime.now().toUtc();
    var seq = col.metadata.lastSeq;
    final frames = <CollectionWalFrame>[];
    for (final id in idsToDelete) {
      seq++;
      frames.add(
        CollectionWalFrame(seq: seq, op: WalOperationType.delete, docId: id),
      );
    }

    await journalEngine.appendCollectionFrames(
      walPath: files.collectionWalFile(collectionName),
      collectionName: collectionName,
      frames: frames,
    );

    for (final id in idsToDelete) {
      col.documents.remove(id);
      for (final idx in col.indexes.values) {
        idx.removeDocument(id);
      }
    }

    await _postMutationUpdate(
      collectionName: collectionName,
      col: col,
      newLastSeq: seq,
      addedFrames: frames.length,
      now: now,
    );
    return idsToDelete.length;
  }

  /// Removes all documents from [collectionName] while preserving the collection
  /// and its index definitions.
  Future<void> clearCollection(String collectionName) async {
    if (!hasCollection(collectionName)) {
      throw CollectionNotFoundException(
        'Collection "$collectionName" does not exist.',
      );
    }
    final col = await loadCollection(collectionName);
    if (col.documents.isEmpty && col.walFramesSinceCheckpoint == 0) return;

    final now = DateTime.now().toUtc();
    final seq = col.metadata.lastSeq + 1;
    await journalEngine.appendCollectionFrames(
      walPath: files.collectionWalFile(collectionName),
      collectionName: collectionName,
      frames: [CollectionWalFrame(seq: seq, op: WalOperationType.clear)],
    );

    col.documents.clear();
    for (final idx in col.indexes.values) {
      idx.clear();
    }

    await _postMutationUpdate(
      collectionName: collectionName,
      col: col,
      newLastSeq: seq,
      addedFrames: 1,
      now: now,
    );
    await checkpointCollection(collectionName);
  }

  /// Creates and persists a secondary index on [collectionName].
  Future<void> createIndex({
    required String collectionName,
    required String name,
    required String field,
    bool unique = false,
  }) async {
    Validators.validateIndexName(name);
    Validators.validateFieldPath(field);
    final col = await getOrCreateCollection(collectionName);

    if (col.indexes.containsKey(name)) {
      throw InvalidQueryException(
        'Index "$name" already exists on collection "$collectionName".',
      );
    }

    final def = IndexDefinition(
      name: name,
      field: field,
      unique: unique,
      createdAt: DateTime.now().toUtc(),
    );
    final index = CollectionIndex(def);
    index.rebuildFromDocuments(
      col.documents,
    ); // Validates uniqueness on existing docs.

    await indexEngine.persistIndex(collectionName, index);
    col.indexes[name] = index;

    final now = DateTime.now().toUtc();
    col.metadata = col.metadata.copyWith(
      updatedAt: now,
      indexDefinitions: [...col.metadata.indexDefinitions, def],
    );
    await AtomicWriter.writeStringAtomic(
      files.collectionMetaFile(collectionName),
      DyutiJsonEncoder.encodePretty(col.metadata.toJson()),
    );

    final entry = manifest.collections[collectionName]!;
    final updatedCollections = Map<String, CollectionRegistryEntry>.from(
      manifest.collections,
    );
    updatedCollections[collectionName] = entry.copyWith(
      updatedAt: now,
      indexes: [...entry.indexes, name],
    );
    await saveManifest(
      manifest.copyWith(updatedAt: now, collections: updatedCollections),
    );
  }

  /// Drops an existing secondary index from [collectionName].
  Future<void> dropIndex({
    required String collectionName,
    required String name,
  }) async {
    Validators.validateIndexName(name);
    final col = await loadCollection(collectionName);
    if (!col.indexes.containsKey(name)) {
      throw InvalidQueryException(
        'Index "$name" does not exist on collection "$collectionName".',
      );
    }
    col.indexes.remove(name);
    await indexEngine.deleteIndexFile(collectionName, name);

    final now = DateTime.now().toUtc();
    col.metadata = col.metadata.copyWith(
      updatedAt: now,
      indexDefinitions: col.metadata.indexDefinitions
          .where((d) => d.name != name)
          .toList(),
    );
    await AtomicWriter.writeStringAtomic(
      files.collectionMetaFile(collectionName),
      DyutiJsonEncoder.encodePretty(col.metadata.toJson()),
    );

    final entry = manifest.collections[collectionName]!;
    final updatedCollections = Map<String, CollectionRegistryEntry>.from(
      manifest.collections,
    );
    updatedCollections[collectionName] = entry.copyWith(
      updatedAt: now,
      indexes: entry.indexes.where((i) => i != name).toList(),
    );
    await saveManifest(
      manifest.copyWith(updatedAt: now, collections: updatedCollections),
    );
  }

  /// Rebuilds all indexes for [collectionName] from ground-truth documents.
  Future<void> rebuildIndexes(String collectionName) async {
    final col = await loadCollection(collectionName);
    for (final def in col.metadata.indexDefinitions) {
      col.indexes.putIfAbsent(def.name, () => CollectionIndex(def));
    }
    for (final idx in col.indexes.values) {
      idx.rebuildFromDocuments(col.documents);
      await indexEngine.persistIndex(collectionName, idx);
    }
  }

  /// Validates that all indexes on [collectionName] match collection documents.
  Future<bool> validateIndexes(String collectionName) async {
    final col = await loadCollection(collectionName);
    for (final idx in col.indexes.values) {
      if (!idx.isConsistentWith(col.documents)) return false;
    }
    return true;
  }

  /// Compacts [collectionName]'s snapshot and truncates its WAL atomically.
  Future<void> checkpointCollection(String collectionName) async {
    final col = await loadCollection(collectionName);
    final now = DateTime.now().toUtc();
    final updatedMeta = col.metadata.copyWith(
      checkpointSeq: col.metadata.lastSeq,
      documentCount: col.documents.length,
      updatedAt: now,
    );

    await _writeSnapshotFile(
      collectionName: collectionName,
      metadata: updatedMeta,
      documents: col.documents,
    );
    await AtomicWriter.writeStringAtomic(
      files.collectionMetaFile(collectionName),
      DyutiJsonEncoder.encodePretty(updatedMeta.toJson()),
    );
    await AtomicWriter.writeBytesAtomic(
      files.collectionWalFile(collectionName),
      const [],
    );

    for (final idx in col.indexes.values) {
      await indexEngine.persistIndex(collectionName, idx);
    }

    col.metadata = updatedMeta;
    col.walFramesSinceCheckpoint = 0;
  }

  /// Checkpoints all collections in the database.
  Future<void> checkpointAll() async {
    for (final colName in listCollections()) {
      await checkpointCollection(colName);
    }
  }

  /// Rotates the database encryption key to version `N + 1`, re-encrypting all
  /// snapshots, indexes, and clearing WALs safely before deleting key `N`.
  Future<int> rotateKey() async {
    if (!encryptionEnabled || encryptionManager == null) {
      throw const EncryptionException(
        'Cannot rotate key: encryption is disabled on this database.',
      );
    }

    final oldVersion = manifest.keyVersion;
    final newVersion = oldVersion + 1;

    // 1. Ensure all pending WAL frames are compacted first.
    await checkpointAll();

    // 2. Generate new key version without deleting old key yet.
    await encryptionManager!.keyManager.generateKey(
      databaseId,
      keyVersion: newVersion,
    );

    // 3. Load all collections under oldVersion first into memory.
    final loadedMap = <String, LoadedCollection>{};
    for (final name in listCollections()) {
      loadedMap[name] = await loadCollection(name);
    }

    // 4. Switch engines to newVersion and rewrite snapshots + indexes atomically.
    final previousJournal = journalEngine;
    final previousIndex = indexEngine;
    journalEngine = journalEngine.withKeyVersion(newVersion);
    indexEngine = indexEngine.withKeyVersion(newVersion);

    try {
      final now = DateTime.now().toUtc();
      for (final entry in loadedMap.entries) {
        final name = entry.key;
        final col = entry.value;
        await _writeSnapshotFile(
          collectionName: name,
          metadata: col.metadata,
          documents: col.documents,
          overrideKeyVersion: newVersion,
        );
        await AtomicWriter.writeBytesAtomic(
          files.collectionWalFile(name),
          const [],
        );
        for (final idx in col.indexes.values) {
          await indexEngine.persistIndex(name, idx);
        }
      }

      // 5. Atomically update manifest keyVersion (commit point for rotation).
      await saveManifest(
        manifest.copyWith(keyVersion: newVersion, updatedAt: now),
      );
    } catch (e) {
      // Rollback keyVersion pointers on failure so database remains readable with oldVersion.
      journalEngine = previousJournal;
      indexEngine = previousIndex;
      rethrow;
    }

    // 6. Delete old key version only after new manifest is persisted.
    await encryptionManager!.keyManager.deleteKey(databaseId, oldVersion);
    return newVersion;
  }

  /// Applies already-committed multi-collection transaction operations to in-memory
  /// state, collection WALs, and indexes.
  Future<void> applyTransactionOperations(
    List<TxStagedOperation> operations, {
    required String txId,
  }) async {
    final grouped = <String, List<CollectionWalFrame>>{};
    for (final op in operations) {
      grouped.putIfAbsent(op.collection, () => []).add(op.frame);
    }

    final now = DateTime.now().toUtc();
    for (final entry in grouped.entries) {
      final colName = entry.key;
      final frames = entry.value;
      final col = await getOrCreateCollection(colName);

      // Filter out any already-applied seq (idempotency during crash recovery).
      final pending = frames
          .where((f) => f.seq > col.metadata.lastSeq)
          .toList();
      if (pending.isEmpty) continue;

      await journalEngine.appendCollectionFrames(
        walPath: files.collectionWalFile(colName),
        collectionName: colName,
        frames: pending,
      );

      var maxSeq = col.metadata.lastSeq;
      for (final frame in pending) {
        _applyFrameInMemory(col.documents, frame);
        _applyFrameToIndexes(col.indexes, frame);
        if (frame.seq > maxSeq) maxSeq = frame.seq;
      }

      await _postMutationUpdate(
        collectionName: colName,
        col: col,
        newLastSeq: maxSeq,
        addedFrames: pending.length,
        now: now,
      );
    }
  }

  /// Exposes cached collections count for diagnostics/testing.
  int get cachedCollectionCount => _cache.length;

  /// Clears in-memory cache cleanly (after checkpointing if needed).
  Future<void> close() async {
    for (final name in _cache.keys.toList()) {
      final col = _cache[name]!;
      if (col.walFramesSinceCheckpoint > 0) {
        await checkpointCollection(name);
      }
    }
    _cache.clear();
  }

  Future<void> _postMutationUpdate({
    required String collectionName,
    required LoadedCollection col,
    required int newLastSeq,
    required int addedFrames,
    required DateTime now,
  }) async {
    col.metadata = col.metadata.copyWith(
      lastSeq: newLastSeq,
      documentCount: col.documents.length,
      updatedAt: now,
    );
    col.walFramesSinceCheckpoint += addedFrames;

    await AtomicWriter.writeStringAtomic(
      files.collectionMetaFile(collectionName),
      DyutiJsonEncoder.encodePretty(col.metadata.toJson()),
    );

    final walBytes = await FileReader.fileSize(
      files.collectionWalFile(collectionName),
    );
    if (col.walFramesSinceCheckpoint >= cacheConfig.walCheckpointThreshold ||
        walBytes >= cacheConfig.walMaxBytes) {
      await checkpointCollection(collectionName);
    }
  }

  Future<void> _putInCache(String name, LoadedCollection col) async {
    _cache.remove(name);
    _cache[name] = col;

    while (_cache.length > cacheConfig.maxCachedCollections) {
      final lruName = _cache.keys.first;
      if (lruName == name) break;
      final lruCol = _cache[lruName]!;
      if (lruCol.walFramesSinceCheckpoint > 0) {
        await checkpointCollection(lruName);
      }
      _cache.remove(lruName);
    }
  }

  static void _applyFrameInMemory(
    Map<String, DocumentRecord> documents,
    CollectionWalFrame frame,
  ) {
    switch (frame.op) {
      case WalOperationType.put:
        final rec = frame.record!;
        documents[rec.id] = rec;
      case WalOperationType.delete:
        if (frame.docId != null) {
          documents.remove(frame.docId);
        }
      case WalOperationType.clear:
        documents.clear();
    }
  }

  static void _applyFrameToIndexes(
    Map<String, CollectionIndex> indexes,
    CollectionWalFrame frame,
  ) {
    switch (frame.op) {
      case WalOperationType.put:
        final rec = frame.record!;
        for (final idx in indexes.values) {
          idx.indexDocument(rec.id, rec.data);
        }
      case WalOperationType.delete:
        if (frame.docId != null) {
          for (final idx in indexes.values) {
            idx.removeDocument(frame.docId!);
          }
        }
      case WalOperationType.clear:
        for (final idx in indexes.values) {
          idx.clear();
        }
    }
  }

  Future<void> _writeSnapshotFile({
    required String collectionName,
    required CollectionMetadata metadata,
    required Map<String, DocumentRecord> documents,
    int? overrideKeyVersion,
  }) async {
    final serialized = DocumentSerializer.serializeCollectionSnapshot(
      collection: collectionName,
      formatVersion: metadata.formatVersion,
      version: metadata.version,
      checkpointSeq: metadata.checkpointSeq,
      documents: documents,
    );

    if (encryptionEnabled) {
      final aad = EncryptionManager.buildAadContext(
        databaseId: databaseId,
        scope: 'snapshot',
        detail: collectionName,
      );
      final envelopeJson = await encryptionManager!.encryptToEnvelopeJson(
        databaseId: databaseId,
        keyVersion: overrideKeyVersion ?? manifest.keyVersion,
        aadContext: aad,
        plaintext: serialized,
      );
      await AtomicWriter.writeStringAtomic(
        files.collectionDataFile(collectionName),
        envelopeJson,
      );
    } else {
      await AtomicWriter.writeStringAtomic(
        files.collectionDataFile(collectionName),
        serialized,
      );
    }
  }

  Future<
    ({
      String collection,
      int formatVersion,
      int version,
      int checkpointSeq,
      Map<String, DocumentRecord> documents,
    })
  >
  _readSnapshotFile(String collectionName) async {
    final raw = await FileReader.readString(
      files.collectionDataFile(collectionName),
    );
    if (encryptionEnabled) {
      final aad = EncryptionManager.buildAadContext(
        databaseId: databaseId,
        scope: 'snapshot',
        detail: collectionName,
      );
      final map = DyutiJsonDecoder.decodeMap(
        raw,
        context: 'encrypted snapshot ($collectionName)',
      );
      final envelope = EncryptedEnvelope.fromJson(map);
      final decrypted = await encryptionManager!.decryptString(
        databaseId: databaseId,
        envelope: envelope,
        expectedAadContext: aad,
      );
      return DocumentSerializer.deserializeCollectionSnapshot(decrypted);
    } else {
      return DocumentSerializer.deserializeCollectionSnapshot(raw);
    }
  }
}
