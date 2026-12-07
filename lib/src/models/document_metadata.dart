import '../exceptions/dyuti_db_exception.dart';
import '../utils/validators.dart';

/// Internal persisted representation of a document with system metadata.
///
/// Metadata fields (`version`, `createdAt`, `updatedAt`) live alongside `data`
/// so user JSON documents are never polluted with reserved fields.
class DocumentRecord {
  final String id;
  final int version;
  final DateTime createdAt;
  final DateTime updatedAt;
  final Map<String, dynamic> data;

  const DocumentRecord({
    required this.id,
    required this.version,
    required this.createdAt,
    required this.updatedAt,
    required this.data,
  });

  DocumentRecord copyWith({
    String? id,
    int? version,
    DateTime? createdAt,
    DateTime? updatedAt,
    Map<String, dynamic>? data,
  }) {
    return DocumentRecord(
      id: id ?? this.id,
      version: version ?? this.version,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      data: data ?? Validators.sanitizeDocumentMap(this.data),
    );
  }

  /// Converts to a public immutable-style [DocumentSnapshot] with deep-cloned data.
  DocumentSnapshot toSnapshot() {
    return DocumentSnapshot(
      id: id,
      data: Validators.sanitizeDocumentMap(data),
      version: version,
      createdAt: createdAt,
      updatedAt: updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'version': version,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'data': data,
  };

  factory DocumentRecord.fromJson(Map<String, dynamic> json) {
    try {
      return DocumentRecord(
        id: json['id'] as String,
        version: (json['version'] as num).toInt(),
        createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
        updatedAt: DateTime.parse(json['updatedAt'] as String).toUtc(),
        data: Map<String, dynamic>.from(json['data'] as Map),
      );
    } catch (e) {
      throw DatabaseCorruptedException(
        'Corrupted document record payload.',
        cause: e,
      );
    }
  }
}

/// Public snapshot of a document returned by read and query operations.
class DocumentSnapshot {
  /// Unique document identifier within its collection.
  final String id;

  /// Pure JSON payload of the document.
  final Map<String, dynamic> data;

  /// Monotonically increasing document revision number.
  final int version;

  /// UTC timestamp when the document was first inserted.
  final DateTime createdAt;

  /// UTC timestamp when the document was last modified.
  final DateTime updatedAt;

  const DocumentSnapshot({
    required this.id,
    required this.data,
    required this.version,
    required this.createdAt,
    required this.updatedAt,
  });

  /// Convenience operator to read a top-level field from [data].
  dynamic operator [](String key) => data[key];

  /// Reads a nested field path (e.g., `'address.city'`), returning `null` if absent.
  dynamic getField(String path) {
    final segments = path.split('.');
    dynamic current = data;
    for (final seg in segments) {
      if (current is Map<String, dynamic> && current.containsKey(seg)) {
        current = current[seg];
      } else {
        return null;
      }
    }
    return current;
  }

  @override
  String toString() =>
      'DocumentSnapshot(id: $id, version: $version, data: $data)';
}
