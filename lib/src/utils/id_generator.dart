import 'dart:math';

/// Generates collision-resistant unique identifiers for databases,
/// documents, and transactions using `Random.secure()`.
class IdGenerator {
  static final Random _random = Random.secure();
  static int _counter = 0;

  IdGenerator._();

  /// Generates a standard UUID v4 string using a cryptographically secure PRNG.
  static String uuidV4() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;

    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20, 32)}';
  }

  /// Generates a sortable, collision-resistant document identifier.
  static String generateDocumentId() {
    final micros = DateTime.now().toUtc().microsecondsSinceEpoch;
    _counter = (_counter + 1) & 0xFFFF;
    final randA = _random.nextInt(0x10000);
    final randB = _random.nextInt(0x10000);
    return 'doc_${micros.toRadixString(36)}_'
        '${_counter.toRadixString(36).padLeft(3, '0')}_'
        '${randA.toRadixString(16).padLeft(4, '0')}'
        '${randB.toRadixString(16).padLeft(4, '0')}';
  }

  /// Generates a unique transaction identifier.
  static String generateTransactionId() {
    final micros = DateTime.now().toUtc().microsecondsSinceEpoch;
    _counter = (_counter + 1) & 0xFFFF;
    final rand = _random.nextInt(0x1000000);
    return 'tx_${micros.toRadixString(36)}_${_counter.toRadixString(36)}_'
        '${rand.toRadixString(16).padLeft(6, '0')}';
  }

  /// Generates a unique random token for temporary filenames.
  static String randomHex([int byteCount = 8]) {
    final bytes = List<int>.generate(byteCount, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}
