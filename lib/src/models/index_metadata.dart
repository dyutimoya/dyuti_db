import '../exceptions/dyuti_db_exception.dart';

/// Definition of a secondary index on a collection field.
class IndexDefinition {
  final String name;
  final String field;
  final bool unique;
  final int version;
  final DateTime createdAt;

  const IndexDefinition({
    required this.name,
    required this.field,
    required this.unique,
    this.version = 1,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
    'name': name,
    'field': field,
    'unique': unique,
    'version': version,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  factory IndexDefinition.fromJson(Map<String, dynamic> json) {
    try {
      return IndexDefinition(
        name: json['name'] as String,
        field: json['field'] as String,
        unique: json['unique'] as bool,
        version: (json['version'] as num?)?.toInt() ?? 1,
        createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
      );
    } catch (e) {
      throw DatabaseCorruptedException('Corrupted index definition.', cause: e);
    }
  }
}
