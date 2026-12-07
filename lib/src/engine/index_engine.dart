import 'dart:collection';
import 'dart:io';

import '../encryption/encryption_manager.dart';
import '../encryption/encryption_metadata.dart';
import '../exceptions/dyuti_db_exception.dart';
import '../filesystem/atomic_writer.dart';
import '../filesystem/database_files.dart';
import '../filesystem/file_reader.dart';
import '../models/document_metadata.dart';
import '../models/index_metadata.dart';
import '../serialization/json_decoder.dart';
import '../serialization/json_encoder.dart';
import '../utils/checksum.dart';
import '../utils/validators.dart';

/// Resolves a potentially dotted field path (e.g. `'address.city'`) within [data].
///
/// Distinguishes missing fields from explicit `null` values.
({bool present, dynamic value}) lookupFieldPath(
  Map<String, dynamic> data,
  List<String> segments,
) {
  dynamic current = data;
  for (final seg in segments) {
    if (current is Map<String, dynamic> && current.containsKey(seg)) {
      current = current[seg];
    } else {
      return (present: false, value: null);
    }
  }
  return (present: true, value: current);
}

/// In-memory & persisted secondary index for a single collection field.
class CollectionIndex {
  final IndexDefinition definition;
  final List<String> fieldSegments;

  /// Canonical key -> set of document IDs.
  final Map<String, Set<String>> _hashIndex = {};

  /// Ordered numeric index for fast range queries (`>`, `>=`, `<`, `<=`).
  final SplayTreeMap<num, Set<String>> _numRangeIndex = SplayTreeMap();

  /// Ordered string index for fast lexicographical range queries.
  final SplayTreeMap<String, Set<String>> _stringRangeIndex = SplayTreeMap();

  /// Reverse lookup: docId -> canonical key (for O(1) updates/deletes).
  final Map<String, _IndexedEntry> _docEntries = {};

  CollectionIndex(this.definition)
    : fieldSegments = Validators.validateFieldPath(definition.field);

  /// Clears and rebuilds the entire index from [documents].
  void rebuildFromDocuments(Map<String, DocumentRecord> documents) {
    _hashIndex.clear();
    _numRangeIndex.clear();
    _stringRangeIndex.clear();
    _docEntries.clear();

    for (final record in documents.values) {
      indexDocument(record.id, record.data);
    }
  }

  /// Validates that adding/updating [docId] with [data] does not violate a
  /// unique constraint. Throws [DuplicateDocumentException] on conflict.
  void validateConstraint(String docId, Map<String, dynamic> data) {
    if (!definition.unique) return;
    final lookup = lookupFieldPath(data, fieldSegments);
    if (!lookup.present) return;

    final key = canonicalKey(lookup.value);
    if (key == null) return;

    final existing = _hashIndex[key];
    if (existing != null && existing.any((existingId) => existingId != docId)) {
      throw DuplicateDocumentException(
        'Unique index "${definition.name}" on field "${definition.field}" '
        'violated by document "$docId".',
      );
    }
  }

  /// Updates the index for [docId] with [data] (replacing any prior entry).
  void indexDocument(String docId, Map<String, dynamic> data) {
    removeDocument(docId);

    final lookup = lookupFieldPath(data, fieldSegments);
    if (!lookup.present) return;

    final val = lookup.value;
    final key = canonicalKey(val);
    if (key == null) return;

    if (definition.unique) {
      final existing = _hashIndex[key];
      if (existing != null && existing.any((id) => id != docId)) {
        throw DuplicateDocumentException(
          'Unique index "${definition.name}" on field "${definition.field}" '
          'violated by document "$docId".',
        );
      }
    }

    _hashIndex.putIfAbsent(key, () => <String>{}).add(docId);

    if (val is num) {
      _numRangeIndex.putIfAbsent(val, () => <String>{}).add(docId);
    } else if (val is String) {
      _stringRangeIndex.putIfAbsent(val, () => <String>{}).add(docId);
    }

    _docEntries[docId] = _IndexedEntry(key: key, rawValue: val);
  }

  /// Removes [docId] from the index if present.
  void removeDocument(String docId) {
    final prev = _docEntries.remove(docId);
    if (prev == null) return;

    final hashSet = _hashIndex[prev.key];
    if (hashSet != null) {
      hashSet.remove(docId);
      if (hashSet.isEmpty) {
        _hashIndex.remove(prev.key);
      }
    }

    if (prev.rawValue is num) {
      final set = _numRangeIndex[prev.rawValue as num];
      if (set != null) {
        set.remove(docId);
        if (set.isEmpty) _numRangeIndex.remove(prev.rawValue as num);
      }
    } else if (prev.rawValue is String) {
      final set = _stringRangeIndex[prev.rawValue as String];
      if (set != null) {
        set.remove(docId);
        if (set.isEmpty) _stringRangeIndex.remove(prev.rawValue as String);
      }
    }
  }

  /// Clears all postings in this index.
  void clear() {
    _hashIndex.clear();
    _numRangeIndex.clear();
    _stringRangeIndex.clear();
    _docEntries.clear();
  }

  /// Returns candidate document IDs matching `field == value`, or empty set.
  Set<String> lookupEquals(dynamic value) {
    final key = canonicalKey(value);
    if (key == null) return const {};
    return Set<String>.from(_hashIndex[key] ?? const <String>{});
  }

  /// Returns candidate document IDs matching `field IN values`.
  Set<String> lookupIn(List<dynamic> values) {
    final out = <String>{};
    for (final v in values) {
      final key = canonicalKey(v);
      if (key != null) {
        final ids = _hashIndex[key];
        if (ids != null) out.addAll(ids);
      }
    }
    return out;
  }

  /// Returns candidate document IDs for a range predicate, or `null` if [value]
  /// is not index-range comparable.
  Set<String>? lookupRange({required String operator, required dynamic value}) {
    if (value is num) {
      return _rangeLookup(_numRangeIndex, operator, value);
    }
    if (value is String) {
      return _rangeLookup(_stringRangeIndex, operator, value);
    }
    return null;
  }

  Set<String> _rangeLookup<T extends Comparable<dynamic>>(
    SplayTreeMap<T, Set<String>> tree,
    String op,
    T target,
  ) {
    final result = <String>{};
    for (final entry in tree.entries) {
      final cmp = entry.key.compareTo(target);
      final matches = switch (op) {
        'gt' => cmp > 0,
        'gte' => cmp >= 0,
        'lt' => cmp < 0,
        'lte' => cmp <= 0,
        _ => false,
      };
      if (matches) {
        result.addAll(entry.value);
      } else if ((op == 'lt' || op == 'lte') && cmp > 0) {
        break;
      }
    }
    return result;
  }

  /// Verifies that the in-memory index matches the ground-truth [documents].
  bool isConsistentWith(Map<String, DocumentRecord> documents) {
    final expected = CollectionIndex(definition)
      ..rebuildFromDocuments(documents);
    if (_docEntries.length != expected._docEntries.length) return false;
    for (final entry in expected._hashIndex.entries) {
      final actual = _hashIndex[entry.key];
      if (actual == null ||
          actual.length != entry.value.length ||
          !actual.containsAll(entry.value)) {
        return false;
      }
    }
    return true;
  }

  /// Produces a canonical string key for scalar/null JSON values.
  /// Lists and maps are not hashed into scalar equality buckets (`null` returned).
  static String? canonicalKey(dynamic value) {
    if (value == null) return 'n:null';
    if (value is bool) return 'b:$value';
    if (value is num) {
      // Normalize 25 and 25.0 to the same canonical numeric key.
      if (value is int || value == value.toInt()) {
        return 'd:${value.toInt()}';
      }
      return 'd:$value';
    }
    if (value is String) return 's:$value';
    return null;
  }

  Map<String, dynamic> toJson() {
    final postings = <String, List<String>>{};
    for (final entry in _hashIndex.entries) {
      postings[entry.key] = entry.value.toList();
    }
    return {'definition': definition.toJson(), 'postings': postings};
  }
}

class _IndexedEntry {
  final String key;
  final dynamic rawValue;

  const _IndexedEntry({required this.key, required this.rawValue});
}

/// Manages persistence, loading, validation, and rebuilding of collection indexes.
class IndexEngine {
  final DatabaseFiles files;
  final String databaseId;
  final bool encryptionEnabled;
  final int keyVersion;
  final EncryptionManager? encryptionManager;

  IndexEngine({
    required this.files,
    required this.databaseId,
    required this.encryptionEnabled,
    required this.keyVersion,
    this.encryptionManager,
  });

  IndexEngine withKeyVersion(int newKeyVersion) {
    return IndexEngine(
      files: files,
      databaseId: databaseId,
      encryptionEnabled: encryptionEnabled,
      keyVersion: newKeyVersion,
      encryptionManager: encryptionManager,
    );
  }

  /// Persists an index to disk atomically (encrypted when encryption is enabled).
  Future<void> persistIndex(
    String collectionName,
    CollectionIndex index,
  ) async {
    final path = files.indexFile(collectionName, index.definition.name);
    final payloadMap = index.toJson();
    final payloadJson = DyutiJsonEncoder.encode(payloadMap);

    if (encryptionEnabled) {
      final aad = EncryptionManager.buildAadContext(
        databaseId: databaseId,
        scope: 'index',
        detail: '$collectionName:${index.definition.name}',
      );
      final envelope = await encryptionManager!.encryptString(
        databaseId: databaseId,
        keyVersion: keyVersion,
        aadContext: aad,
        plaintext: payloadJson,
      );
      await AtomicWriter.writeStringAtomic(
        path,
        DyutiJsonEncoder.encode(envelope.toJson()),
      );
    } else {
      final wrapper = {
        'payload': payloadMap,
        'checksum': Crc32.hexOfString(payloadJson),
      };
      await AtomicWriter.writeStringAtomic(
        path,
        DyutiJsonEncoder.encode(wrapper),
      );
    }
  }

  /// Loads and builds an index from disk, or rebuilds from [documents] if missing
  /// or corrupted (since indexes are derived artifacts, never source of truth).
  Future<CollectionIndex?> loadOrRebuildIndex({
    required String collectionName,
    required String indexName,
    required Map<String, DocumentRecord> documents,
  }) async {
    final path = files.indexFile(collectionName, indexName);
    if (!await FileReader.exists(path)) return null;

    final raw = await FileReader.readString(path);
    Map<String, dynamic> payloadMap;

    if (encryptionEnabled) {
      final map = DyutiJsonDecoder.decodeMap(raw, context: 'encrypted index');
      final envelope = EncryptedEnvelope.fromJson(map);
      final aad = EncryptionManager.buildAadContext(
        databaseId: databaseId,
        scope: 'index',
        detail: '$collectionName:$indexName',
      );
      final decrypted = await encryptionManager!.decryptString(
        databaseId: databaseId,
        envelope: envelope,
        expectedAadContext: aad,
      );
      payloadMap = DyutiJsonDecoder.decodeMap(decrypted, context: 'index');
    } else {
      final wrapper = DyutiJsonDecoder.decodeMap(raw, context: 'index');
      payloadMap = wrapper['payload'] as Map<String, dynamic>;
      final checksum = wrapper['checksum'] as String;
      final expected = Crc32.hexOfString(DyutiJsonEncoder.encode(payloadMap));
      if (checksum != expected) {
        throw DatabaseCorruptedException(
          'Checksum mismatch in index "$indexName" of "$collectionName".',
        );
      }
    }

    final def = IndexDefinition.fromJson(
      payloadMap['definition'] as Map<String, dynamic>,
    );
    final idx = CollectionIndex(def);
    // Rebuilding from ground-truth documents ensures 100% consistency even if
    // a prior crash occurred before index persistence completed.
    idx.rebuildFromDocuments(documents);
    return idx;
  }

  /// Deletes a persisted index file if present.
  Future<void> deleteIndexFile(String collectionName, String indexName) async {
    final path = files.indexFile(collectionName, indexName);
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }
}
