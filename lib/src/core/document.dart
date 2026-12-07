import '../models/document_metadata.dart';
import 'collection.dart';

/// Reference to a single document inside a [DyutiCollection] (`collection.doc(id)`).
class DocumentReference {
  final DyutiCollection collection;
  final String id;

  const DocumentReference(this.collection, this.id);

  /// Reads the document snapshot, or returns `null` if it does not exist.
  Future<DocumentSnapshot?> get() => collection.getById(id);

  /// Returns `true` if this document exists in the collection.
  Future<bool> exists() => collection.exists(id);

  /// Partially updates top-level fields of this document.
  /// Throws `DocumentNotFoundException` if missing.
  Future<DocumentSnapshot> update(Map<String, dynamic> patch) =>
      collection.update(id, patch);

  /// Completely replaces this document's payload.
  /// Throws `DocumentNotFoundException` if missing.
  Future<DocumentSnapshot> replace(Map<String, dynamic> data) =>
      collection.replace(id, data);

  /// Inserts or replaces this document with [data].
  Future<DocumentSnapshot> upsert(Map<String, dynamic> data) =>
      collection.upsert(id, data);

  /// Deletes this document. Throws `DocumentNotFoundException` if missing.
  Future<void> delete() => collection.delete(id);

  /// Deletes this document if it exists; returns `true` if deleted.
  Future<bool> deleteIfExists() => collection.deleteIfExists(id);
}
