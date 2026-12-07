import '../exceptions/dyuti_db_exception.dart';
import 'index_metadata.dart';

/// Metadata for a single collection persisted at `collections/<name>.meta.json`.
class CollectionMetadata {
  final String collection;
  final int formatVersion;
  final int version;
  final int checkpointSeq;
  final int lastSeq;
  final int documentCount;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<IndexDefinition> indexDefinitions;

  const CollectionMetadata({
    required this.collection,
    required this.formatVersion,
    required this.version,
    required this.checkpointSeq,
    required this.lastSeq,
    required this.documentCount,
    required this.createdAt,
    required this.updatedAt,
    this.indexDefinitions = const [],
  });

  CollectionMetadata copyWith({
    String? collection,
    int? formatVersion,
    int? version,
    int? checkpointSeq,
    int? lastSeq,
    int? documentCount,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<IndexDefinition>? indexDefinitions,
  }) {
    return CollectionMetadata(
      collection: collection ?? this.collection,
      formatVersion: formatVersion ?? this.formatVersion,
      version: version ?? this.version,
      checkpointSeq: checkpointSeq ?? this.checkpointSeq,
      lastSeq: lastSeq ?? this.lastSeq,
      documentCount: documentCount ?? this.documentCount,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      indexDefinitions:
          indexDefinitions ?? List<IndexDefinition>.from(this.indexDefinitions),
    );
  }

  Map<String, dynamic> toJson() => {
    'collection': collection,
    'formatVersion': formatVersion,
    'version': version,
    'checkpointSeq': checkpointSeq,
    'lastSeq': lastSeq,
    'documentCount': documentCount,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    if (indexDefinitions.isNotEmpty)
      'indexDefinitions': indexDefinitions.map((d) => d.toJson()).toList(),
  };

  factory CollectionMetadata.fromJson(Map<String, dynamic> json) {
    try {
      final rawDefs = json['indexDefinitions'] as List<dynamic>? ?? const [];
      return CollectionMetadata(
        collection: json['collection'] as String,
        formatVersion: (json['formatVersion'] as num).toInt(),
        version: (json['version'] as num).toInt(),
        checkpointSeq: (json['checkpointSeq'] as num).toInt(),
        lastSeq: (json['lastSeq'] as num).toInt(),
        documentCount: (json['documentCount'] as num).toInt(),
        createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
        updatedAt: DateTime.parse(json['updatedAt'] as String).toUtc(),
        indexDefinitions: rawDefs
            .map((e) => IndexDefinition.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
    } catch (e) {
      throw DatabaseCorruptedException(
        'Corrupted collection metadata file.',
        cause: e,
      );
    }
  }
}
