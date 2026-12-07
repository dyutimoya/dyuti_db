import '../exceptions/dyuti_db_exception.dart';

/// Metadata stored inside a database or collection backup bundle.
class BackupMetadata {
  final int backupFormatVersion;
  final String scope; // 'database' | 'collection' | 'encrypted_export'
  final String databaseId;
  final String databaseName;
  final String? collectionName;
  final int formatVersion;
  final int schemaVersion;
  final bool encryptionEnabled;
  final int keyVersion;
  final bool portablePassphraseProtected;
  final DateTime createdAt;
  final Map<String, String> fileChecksums;

  const BackupMetadata({
    this.backupFormatVersion = 1,
    required this.scope,
    required this.databaseId,
    required this.databaseName,
    this.collectionName,
    required this.formatVersion,
    required this.schemaVersion,
    required this.encryptionEnabled,
    required this.keyVersion,
    this.portablePassphraseProtected = false,
    required this.createdAt,
    required this.fileChecksums,
  });

  Map<String, dynamic> toJson() => {
    'backupFormatVersion': backupFormatVersion,
    'scope': scope,
    'databaseId': databaseId,
    'databaseName': databaseName,
    'collectionName': collectionName,
    'formatVersion': formatVersion,
    'schemaVersion': schemaVersion,
    'encryptionEnabled': encryptionEnabled,
    'keyVersion': keyVersion,
    'portablePassphraseProtected': portablePassphraseProtected,
    'createdAt': createdAt.toUtc().toIso8601String(),
    'fileChecksums': fileChecksums,
  };

  factory BackupMetadata.fromJson(Map<String, dynamic> json) {
    try {
      final rawChecksums = json['fileChecksums'] as Map<String, dynamic>? ?? {};
      return BackupMetadata(
        backupFormatVersion: (json['backupFormatVersion'] as num).toInt(),
        scope: json['scope'] as String,
        databaseId: json['databaseId'] as String,
        databaseName: json['databaseName'] as String,
        collectionName: json['collectionName'] as String?,
        formatVersion: (json['formatVersion'] as num).toInt(),
        schemaVersion: (json['schemaVersion'] as num).toInt(),
        encryptionEnabled: json['encryptionEnabled'] as bool,
        keyVersion: (json['keyVersion'] as num).toInt(),
        portablePassphraseProtected:
            json['portablePassphraseProtected'] as bool? ?? false,
        createdAt: DateTime.parse(json['createdAt'] as String).toUtc(),
        fileChecksums: {
          for (final e in rawChecksums.entries) e.key: e.value as String,
        },
      );
    } catch (e) {
      throw DatabaseCorruptedException(
        'Invalid or corrupted backup metadata.',
        cause: e,
      );
    }
  }
}

/// Result of validating a backup archive prior to restoration.
class BackupVerificationResult {
  final bool valid;
  final BackupMetadata? metadata;
  final List<String> errors;

  const BackupVerificationResult({
    required this.valid,
    this.metadata,
    this.errors = const [],
  });
}
