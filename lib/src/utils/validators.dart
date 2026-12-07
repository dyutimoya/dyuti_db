import '../exceptions/dyuti_db_exception.dart';

/// Input validation helpers for names, document IDs, field paths, and JSON values.
class Validators {
  Validators._();

  static final RegExp _identifierPattern = RegExp(r'^[a-zA-Z0-9_-]{1,64}$');
  static final RegExp _docIdDisallowed = RegExp(r'[/\\\x00-\x1f]');

  /// Validates a database name (`^[a-zA-Z0-9_-]{1,64}$`).
  static String validateDatabaseName(String name) {
    if (!_identifierPattern.hasMatch(name)) {
      throw StorageException(
        'Invalid database name "$name". '
        'Only 1-64 alphanumeric characters, underscores, and hyphens are allowed.',
      );
    }
    return name;
  }

  /// Validates a collection name (`^[a-zA-Z0-9_-]{1,64}$`).
  static String validateCollectionName(String name) {
    if (!_identifierPattern.hasMatch(name)) {
      throw InvalidDocumentException(
        'Invalid collection name "$name". '
        'Only 1-64 alphanumeric characters, underscores, and hyphens are allowed.',
      );
    }
    return name;
  }

  /// Validates an index name (`^[a-zA-Z0-9_-]{1,64}$`).
  static String validateIndexName(String name) {
    if (!_identifierPattern.hasMatch(name)) {
      throw InvalidQueryException(
        'Invalid index name "$name". '
        'Only 1-64 alphanumeric characters, underscores, and hyphens are allowed.',
      );
    }
    return name;
  }

  /// Validates a document ID. Rejects empty strings, whitespace-only IDs,
  /// path traversal sequences, path separators, and control characters.
  static String validateDocumentId(String id) {
    if (id.isEmpty || id.trim().isEmpty) {
      throw InvalidDocumentException('Document ID must not be empty.');
    }
    if (id.length > 256) {
      throw InvalidDocumentException(
        'Document ID exceeds maximum length of 256 characters.',
      );
    }
    if (id == '.' || id == '..' || id.contains('..')) {
      throw InvalidDocumentException(
        'Document ID must not contain relative path segments.',
      );
    }
    if (_docIdDisallowed.hasMatch(id)) {
      throw InvalidDocumentException(
        'Document ID contains disallowed path separators or control characters.',
      );
    }
    return id;
  }

  /// Validates a dotted field path used in queries or indexes.
  static List<String> validateFieldPath(String field) {
    if (field.isEmpty || field.trim().isEmpty) {
      throw InvalidQueryException('Field path must not be empty.');
    }
    final segments = field.split('.');
    for (final segment in segments) {
      if (segment.isEmpty) {
        throw InvalidQueryException(
          'Invalid field path "$field": contains empty segment.',
        );
      }
    }
    return segments;
  }

  /// Validates and deep-clones a JSON document map so mutations by the caller
  /// never leak into cached storage structures.
  static Map<String, dynamic> sanitizeDocumentMap(Map<String, dynamic> input) {
    final result = <String, dynamic>{};
    for (final entry in input.entries) {
      result[entry.key] = sanitizeJsonValue(entry.value, path: entry.key);
    }
    return result;
  }

  /// Recursively validates and deep-clones a JSON-compatible value.
  ///
  /// Rejects `double.nan`, `double.infinity`, `double.negativeInfinity`,
  /// non-string map keys, and unsupported Dart objects.
  static dynamic sanitizeJsonValue(dynamic value, {String path = 'root'}) {
    if (value == null || value is String || value is bool || value is int) {
      return value;
    }
    if (value is double) {
      if (value.isNaN || value.isInfinite) {
        throw InvalidDocumentException(
          'Invalid numeric value at "$path": NaN and Infinity are not valid JSON.',
        );
      }
      return value;
    }
    if (value is List) {
      return List<dynamic>.generate(
        value.length,
        (i) => sanitizeJsonValue(value[i], path: '$path[$i]'),
      );
    }
    if (value is Map) {
      final cloned = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key;
        if (key is! String) {
          throw InvalidDocumentException(
            'Invalid map key type ${key.runtimeType} at "$path": JSON object keys must be Strings.',
          );
        }
        cloned[key] = sanitizeJsonValue(entry.value, path: '$path.$key');
      }
      return cloned;
    }
    throw InvalidDocumentException(
      'Unsupported value type ${value.runtimeType} at "$path". '
      'Only JSON primitives, Lists, and Map<String, dynamic> are supported.',
    );
  }
}
