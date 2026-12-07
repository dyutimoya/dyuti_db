/// DyutiDB — An encrypted, offline-first, JSON-based document database for
/// Flutter and Dart.
///
/// *Your data. Your device. Your control.*
library;

export 'dyuti_db_platform_interface.dart' show DyutiDbPlatform;
export 'src/platform/platform_cipher_provider.dart' show PlatformCipherProvider;
export 'src/core/collection.dart' show DyutiCollection;
export 'src/core/database.dart' show DyutiDatabase;
export 'src/core/database_manager.dart' show DyutiDB;
export 'src/core/document.dart' show DocumentReference;
export 'src/core/transaction.dart'
    show TransactionCollection, TransactionContext;
export 'src/encryption/cipher_interface.dart'
    show CipherOutput, CipherProvider, PassphraseCipherOutput;
export 'src/encryption/encryption_metadata.dart' show EncryptedEnvelope;
export 'src/exceptions/dyuti_db_exception.dart';
export 'src/models/backup_metadata.dart'
    show BackupMetadata, BackupVerificationResult;
export 'src/models/collection_metadata.dart' show CollectionMetadata;
export 'src/models/database_config.dart'
    show
        CacheConfig,
        DatabaseConfig,
        EncryptionConfig,
        Migration,
        MigrationCallback,
        MigrationContext;
export 'src/models/database_metadata.dart'
    show CollectionRegistryEntry, DatabaseMetadata;
export 'src/models/document_metadata.dart' show DocumentSnapshot;
export 'src/models/index_metadata.dart' show IndexDefinition;
export 'src/query/query_builder.dart' show FieldConditionBuilder, QueryBuilder;
export 'src/query/query_filter.dart'
    show
        AndPredicate,
        FieldPredicate,
        OrderByClause,
        OrPredicate,
        QueryOperator,
        QueryPredicate,
        QuerySpec;
export 'src/query/query_result.dart' show QueryResult;
