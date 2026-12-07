import 'dart:convert';
import 'dart:typed_data';

import '../exceptions/dyuti_db_exception.dart';

/// Fast JSON encoding helpers using `dart:convert`.
class DyutiJsonEncoder {
  DyutiJsonEncoder._();

  static final Utf8Encoder _utf8Encoder = const Utf8Encoder();

  /// Encodes [value] to a compact JSON string.
  static String encode(Object? value) {
    try {
      return jsonEncode(value);
    } catch (e) {
      throw InvalidDocumentException(
        'Failed to serialize object to JSON.',
        cause: e,
      );
    }
  }

  /// Encodes [value] to pretty-printed JSON for human-readable metadata files.
  static String encodePretty(Object? value) {
    try {
      const encoder = JsonEncoder.withIndent('  ');
      return encoder.convert(value);
    } catch (e) {
      throw InvalidDocumentException(
        'Failed to serialize object to formatted JSON.',
        cause: e,
      );
    }
  }

  /// Encodes [value] directly to UTF-8 bytes.
  static Uint8List encodeBytes(Object? value) {
    return Uint8List.fromList(_utf8Encoder.convert(encode(value)));
  }
}
