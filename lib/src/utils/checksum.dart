import 'dart:convert';
import 'dart:typed_data';

/// Standard IEEE 802.3 CRC-32 error-detecting checksum used for non-cryptographic
/// corruption detection in unencrypted storage files and backup verification.
///
/// Cryptographic integrity and tamper protection for encrypted databases are
/// handled exclusively by native AES-256-GCM authentication tags.
class Crc32 {
  Crc32._();

  static final Uint32List _table = _buildTable();

  static Uint32List _buildTable() {
    final table = Uint32List(256);
    for (var i = 0; i < 256; i++) {
      var c = i;
      for (var k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
      }
      table[i] = c;
    }
    return table;
  }

  /// Computes a 32-bit CRC checksum formatted as an 8-char lowercase hex string.
  static String hexOfBytes(List<int> bytes) {
    var crc = 0xFFFFFFFF;
    for (var i = 0; i < bytes.length; i++) {
      crc = _table[(crc ^ bytes[i]) & 0xFF] ^ (crc >>> 8);
    }
    return (crc ^ 0xFFFFFFFF).toRadixString(16).padLeft(8, '0');
  }

  /// Computes the CRC-32 hex digest of a UTF-8 string.
  static String hexOfString(String input) => hexOfBytes(utf8.encode(input));
}
