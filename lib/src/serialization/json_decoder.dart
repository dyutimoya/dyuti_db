import 'dart:convert';

import '../exceptions/dyuti_db_exception.dart';

/// Strict JSON decoding helpers using `dart:convert`.
class DyutiJsonDecoder {
  DyutiJsonDecoder._();

  /// Decodes a JSON object string into a `Map<String, dynamic>`.
  static Map<String, dynamic> decodeMap(
    String raw, {
    String context = 'JSON payload',
  }) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        throw DatabaseCorruptedException(
          'Expected JSON object for $context, got ${decoded.runtimeType}.',
        );
      }
      return decoded;
    } on DyutiDBException {
      rethrow;
    } catch (e) {
      throw DatabaseCorruptedException('Malformed JSON in $context.', cause: e);
    }
  }

  /// Decodes UTF-8 bytes into a `Map<String, dynamic>`.
  static Map<String, dynamic> decodeBytesMap(
    List<int> bytes, {
    String context = 'JSON payload',
  }) {
    try {
      final text = utf8.decode(bytes);
      return decodeMap(text, context: context);
    } on FormatException catch (e) {
      throw DatabaseCorruptedException(
        'Invalid UTF-8 encoding in $context.',
        cause: e,
      );
    }
  }
}
