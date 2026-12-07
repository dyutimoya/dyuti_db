import '../exceptions/dyuti_db_exception.dart';

/// Current physical storage format version supported by this build of DyutiDB.
const int kCurrentFormatVersion = 1;
const int kCurrentStorageFormatVersion = 1;

/// Entry in the database manifest tracking a registered collection.
class CollectionRegistryEntry {
  final String name;
  final int version;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<String> indexes;

  const CollectionRegistryEntry({
    required this.name,
    required this.version,
    required this.createdAt,
    required this.updatedAt,
    this.indexes = const [],
  });

  CollectionRegistryEntry copyWith({
    String? name,
    int? version,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<String>? indexes,
  }) {
    return CollectionRegistryEntry(
      name: name ?? this.name,
      version: version ?? this.version,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      indexes: indexes ?? List<String>.from(this.indexes),
    );
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'version': version,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'indexes': indexes,
  };

  factory CollectionRegistryEntry.fromJson(Map<String, dynamic> json) {
    try {
      final rawIndexes = json['indexes'] as List<dynamic>? ?? const [];
      return CollectionRegistryEntry(
        name: json['name'] as String,
        version: (json['version'] as num).toInt(),
        createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
        updatedAt: DateTime.parse(json['updatedAt'] as String).toUtc(),
        indexes: rawIndexes.map((e) => e as String).toList(),
      );
    } catch (e) {
      throw DatabaseCorruptedException(
        'Corrupted collection registry entry in manifest.',
        cause: e,
      );
    }
  }
}

/// Database manifest persisted at `<db>/manifest.json`.
///
/// Contains structural metadata only—no cryptographic keys or sensitive
/// document values are ever stored here.
class DatabaseMetadata {
  final String databaseId;
  final String name;
  final int formatVersion;
  final int storageFormatVersion;
  final int schemaVersion;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool encryptionEnabled;
  final String encryptionAlgorithm;
  final int keyVersion;
  final Map<String, CollectionRegistryEntry> collections;

  const DatabaseMetadata({
    required this.databaseId,
    required this.name,
    required this.formatVersion,
    required this.storageFormatVersion,
    required this.schemaVersion,
    required this.createdAt,
    required this.updatedAt,
    required this.encryptionEnabled,
    required this.encryptionAlgorithm,
    required this.keyVersion,
    required this.collections,
  });

  DatabaseMetadata copyWith({
    String? databaseId,
    String? name,
    int? formatVersion,
    int? storageFormatVersion,
    int? schemaVersion,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? encryptionEnabled,
    String? encryptionAlgorithm,
    int? keyVersion,
    Map<String, CollectionRegistryEntry>? collections,
  }) {
    return DatabaseMetadata(
      databaseId: databaseId ?? this.databaseId,
      name: name ?? this.name,
      formatVersion: formatVersion ?? this.formatVersion,
      storageFormatVersion: storageFormatVersion ?? this.storageFormatVersion,
      schemaVersion: schemaVersion ?? this.schemaVersion,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      encryptionEnabled: encryptionEnabled ?? this.encryptionEnabled,
      encryptionAlgorithm: encryptionAlgorithm ?? this.encryptionAlgorithm,
      keyVersion: keyVersion ?? this.keyVersion,
      collections:
          collections ??
          Map<String, CollectionRegistryEntry>.from(this.collections),
    );
  }

  Map<String, dynamic> toJson() => {
    'databaseId': databaseId,
    'name': name,
    'formatVersion': formatVersion,
    'storageFormatVersion': storageFormatVersion,
    'schemaVersion': schemaVersion,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'encryptionEnabled': encryptionEnabled,
    'encryptionAlgorithm': encryptionAlgorithm,
    'keyVersion': keyVersion,
    'collections': {
      for (final entry in collections.entries) entry.key: entry.value.toJson(),
    },
  };

  factory DatabaseMetadata.fromJson(Map<String, dynamic> json) {
    try {
      final rawCollections = json['collections'] as Map<String, dynamic>? ?? {};
      final parsedCollections = <String, CollectionRegistryEntry>{};
      for (final entry in rawCollections.entries) {
        parsedCollections[entry.key] = CollectionRegistryEntry.fromJson(
          entry.value as Map<String, dynamic>,
        );
      }
      return DatabaseMetadata(
        databaseId: json['databaseId'] as String,
        name: json['name'] as String,
        formatVersion: (json['formatVersion'] as num).toInt(),
        storageFormatVersion: (json['storageFormatVersion'] as num).toInt(),
        schemaVersion: (json['schemaVersion'] as num).toInt(),
        createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
        updatedAt: DateTime.parse(json['updatedAt'] as String).toUtc(),
        encryptionEnabled: json['encryptionEnabled'] as bool,
        encryptionAlgorithm: json['encryptionAlgorithm'] as String,
        keyVersion: (json['keyVersion'] as num).toInt(),
        collections: parsedCollections,
      );
    } on DyutiDBException {
      rethrow;
    } catch (e) {
      throw DatabaseCorruptedException(
        'Corrupted database manifest format.',
        cause: e,
      );
    }
  }
}
