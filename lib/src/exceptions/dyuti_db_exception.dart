/// Base exception for all errors raised by DyutiDB.
///
/// Exceptions never include sensitive cryptographic material or decrypted
/// document payloads in their messages.
class DyutiDBException implements Exception {
  /// Human-readable description of the error.
  final String message;

  /// Optional structured error code for programmatic handling.
  final String? code;

  /// Optional underlying cause.
  final Object? cause;

  const DyutiDBException(this.message, {this.code, this.cause});

  @override
  String toString() {
    final codeSuffix = code != null ? ' [$code]' : '';
    return '$runtimeType$codeSuffix: $message';
  }
}

/// Thrown when an operation targets a database that does not exist.
class DatabaseNotFoundException extends DyutiDBException {
  const DatabaseNotFoundException(
    super.message, {
    super.code = 'DATABASE_NOT_FOUND',
    super.cause,
  });
}

/// Thrown when creating a database whose name already exists on disk.
class DatabaseAlreadyExistsException extends DyutiDBException {
  const DatabaseAlreadyExistsException(
    super.message, {
    super.code = 'DATABASE_ALREADY_EXISTS',
    super.cause,
  });
}

/// Thrown when an operation targets a collection that does not exist.
class CollectionNotFoundException extends DyutiDBException {
  const CollectionNotFoundException(
    super.message, {
    super.code = 'COLLECTION_NOT_FOUND',
    super.cause,
  });
}

/// Thrown when explicitly creating a collection that already exists.
class CollectionAlreadyExistsException extends DyutiDBException {
  const CollectionAlreadyExistsException(
    super.message, {
    super.code = 'COLLECTION_ALREADY_EXISTS',
    super.cause,
  });
}

/// Thrown when updating, replacing, or deleting a document ID that is missing.
class DocumentNotFoundException extends DyutiDBException {
  const DocumentNotFoundException(
    super.message, {
    super.code = 'DOCUMENT_NOT_FOUND',
    super.cause,
  });
}

/// Thrown when inserting a duplicate document ID or violating a unique index.
class DuplicateDocumentException extends DyutiDBException {
  const DuplicateDocumentException(
    super.message, {
    super.code = 'DUPLICATE_DOCUMENT',
    super.cause,
  });
}

/// Thrown when an encryption operation fails.
class EncryptionException extends DyutiDBException {
  const EncryptionException(
    super.message, {
    super.code = 'ENCRYPTION_FAILED',
    super.cause,
  });
}

/// Thrown when a decryption operation fails due to format or key mismatch.
class DecryptionException extends DyutiDBException {
  const DecryptionException(
    super.message, {
    super.code = 'DECRYPTION_FAILED',
    super.cause,
  });
}

/// Thrown when AES-GCM authentication tag or integrity verification fails.
class AuthenticationException extends DyutiDBException {
  const AuthenticationException(
    super.message, {
    super.code = 'AUTHENTICATION_FAILED',
    super.cause,
  });
}

/// Thrown when database files, manifests, or logs fail structural integrity checks.
class DatabaseCorruptedException extends DyutiDBException {
  const DatabaseCorruptedException(
    super.message, {
    super.code = 'DATABASE_CORRUPTED',
    super.cause,
  });
}

/// Thrown when a database transaction fails, conflicts, or is used after completion.
class TransactionException extends DyutiDBException {
  const TransactionException(
    super.message, {
    super.code = 'TRANSACTION_ERROR',
    super.cause,
  });
}

/// Thrown when an underlying filesystem or lock operation fails.
class StorageException extends DyutiDBException {
  const StorageException(
    super.message, {
    super.code = 'STORAGE_ERROR',
    super.cause,
  });
}

/// Thrown when a query contains invalid fields, operators, or parameters.
class InvalidQueryException extends DyutiDBException {
  const InvalidQueryException(
    super.message, {
    super.code = 'INVALID_QUERY',
    super.cause,
  });
}

/// Thrown when a document contains unsupported types, invalid IDs, or invalid fields.
class InvalidDocumentException extends DyutiDBException {
  const InvalidDocumentException(
    super.message, {
    super.code = 'INVALID_DOCUMENT',
    super.cause,
  });
}

/// Thrown when the encryption key required to unlock a database is missing.
class KeyNotFoundException extends DyutiDBException {
  const KeyNotFoundException(
    super.message, {
    super.code = 'KEY_NOT_FOUND',
    super.cause,
  });
}

/// Thrown when native security or storage operations are invoked on an unsupported platform.
class UnsupportedPlatformException extends DyutiDBException {
  const UnsupportedPlatformException(
    super.message, {
    super.code = 'UNSUPPORTED_PLATFORM',
    super.cause,
  });
}
