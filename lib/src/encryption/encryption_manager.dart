import 'dart:convert';
import 'dart:typed_data';

import '../exceptions/dyuti_db_exception.dart';
import '../serialization/json_decoder.dart';
import '../serialization/json_encoder.dart';
import 'cipher_interface.dart';
import 'encryption_metadata.dart';
import 'key_manager.dart';

/// High-level authenticated encryption orchestrator for DyutiDB artifacts.
///
/// Enforces AES-256-GCM parameters, AAD context binding, nonce uniqueness, and
/// fail-closed authentication verification.
class EncryptionManager {
  static const int expectedNonceLength = 12;
  static const int expectedTagLength = 16;

  final CipherProvider _provider;
  final KeyManager keyManager;

  /// Tracks seen nonces per key alias during the current process session as a
  /// defensive guard against provider RNG failures.
  final Map<String, Set<String>> _seenNonces = {};

  EncryptionManager(this._provider) : keyManager = KeyManager(_provider);

  /// Builds the canonical AAD context string binding ciphertext to its scope.
  static String buildAadContext({
    required String databaseId,
    required String scope,
    String? detail,
  }) {
    return detail == null
        ? 'dyutidb:v1:$databaseId:$scope'
        : 'dyutidb:v1:$databaseId:$scope:$detail';
  }

  /// Encrypts UTF-8 [plaintext] into an [EncryptedEnvelope].
  Future<EncryptedEnvelope> encryptString({
    required String databaseId,
    required int keyVersion,
    required String aadContext,
    required String plaintext,
  }) async {
    final alias = KeyManager.keyAliasFor(databaseId, keyVersion);
    final plaintextBytes = Uint8List.fromList(utf8.encode(plaintext));
    final aadBytes = Uint8List.fromList(utf8.encode(aadContext));

    final output = await _provider.encrypt(
      keyAlias: alias,
      plaintext: plaintextBytes,
      aad: aadBytes,
    );

    if (output.nonce.length != expectedNonceLength) {
      throw EncryptionException(
        'Invalid AES-GCM nonce length: expected $expectedNonceLength bytes, '
        'got ${output.nonce.length}.',
      );
    }
    if (output.tag.length != expectedTagLength) {
      throw EncryptionException(
        'Invalid AES-GCM tag length: expected $expectedTagLength bytes, '
        'got ${output.tag.length}.',
      );
    }

    final nonceB64 = base64Encode(output.nonce);
    final seenForKey = _seenNonces.putIfAbsent(alias, () => <String>{});
    if (!seenForKey.add(nonceB64)) {
      throw const EncryptionException(
        'Nonce reuse detected under active key; aborting encryption.',
      );
    }
    // Keep memory bounded while retaining strong recent-session collision detection.
    if (seenForKey.length > 50000) {
      seenForKey.remove(seenForKey.first);
    }

    return EncryptedEnvelope(
      keyVersion: keyVersion,
      nonce: nonceB64,
      ciphertext: base64Encode(output.ciphertext),
      tag: base64Encode(output.tag),
      aadContext: aadContext,
    );
  }

  /// Verifies [expectedAadContext] and decrypts [envelope] back to UTF-8 string.
  Future<String> decryptString({
    required String databaseId,
    required EncryptedEnvelope envelope,
    required String expectedAadContext,
  }) async {
    if (envelope.aadContext != expectedAadContext) {
      throw const AuthenticationException(
        'Encrypted envelope AAD context mismatch; possible ciphertext substitution.',
      );
    }

    final nonce = envelope.decodeNonce();
    final ciphertext = envelope.decodeCiphertext();
    final tag = envelope.decodeTag();

    if (nonce.length != expectedNonceLength ||
        tag.length != expectedTagLength) {
      throw const DatabaseCorruptedException(
        'Invalid nonce or authentication tag length in encrypted envelope.',
      );
    }

    final alias = KeyManager.keyAliasFor(databaseId, envelope.keyVersion);
    final exists = await _provider.keyExists(alias);
    if (!exists) {
      throw KeyNotFoundException(
        'Cannot decrypt database "$databaseId": missing key version v${envelope.keyVersion}.',
      );
    }

    final aadBytes = Uint8List.fromList(utf8.encode(expectedAadContext));
    final plaintextBytes = await _provider.decrypt(
      keyAlias: alias,
      nonce: nonce,
      ciphertext: ciphertext,
      tag: tag,
      aad: aadBytes,
    );

    try {
      return utf8.decode(plaintextBytes);
    } on FormatException catch (e) {
      throw DecryptionException(
        'Decrypted payload is not valid UTF-8.',
        cause: e,
      );
    }
  }

  /// Convenience helper to encrypt [plaintext] directly to serialized envelope JSON.
  Future<String> encryptToEnvelopeJson({
    required String databaseId,
    required int keyVersion,
    required String aadContext,
    required String plaintext,
  }) async {
    final envelope = await encryptString(
      databaseId: databaseId,
      keyVersion: keyVersion,
      aadContext: aadContext,
      plaintext: plaintext,
    );
    return DyutiJsonEncoder.encode(envelope.toJson());
  }

  /// Convenience helper to parse an envelope JSON string and decrypt it.
  Future<String> decryptFromEnvelopeJson({
    required String databaseId,
    required String envelopeJson,
    required String expectedAadContext,
  }) async {
    final map = DyutiJsonDecoder.decodeMap(
      envelopeJson,
      context: 'encrypted envelope',
    );
    final envelope = EncryptedEnvelope.fromJson(map);
    return decryptString(
      databaseId: databaseId,
      envelope: envelope,
      expectedAadContext: expectedAadContext,
    );
  }

  /// Encrypts portable export bytes using a user-supplied passphrase and PBKDF2.
  Future<Map<String, dynamic>> encryptPortableExport({
    required String passphrase,
    required String plaintext,
    required String aadContext,
  }) async {
    if (passphrase.isEmpty) {
      throw const EncryptionException('Export passphrase must not be empty.');
    }
    final result = await _provider.encryptWithPassphrase(
      passphrase: passphrase,
      plaintext: Uint8List.fromList(utf8.encode(plaintext)),
      aad: Uint8List.fromList(utf8.encode(aadContext)),
    );
    return {
      'envelopeVersion': kCurrentEnvelopeVersion,
      'algorithm': kAes256GcmAlgorithm,
      'kdf': 'PBKDF2-HMAC-SHA256',
      'iterations': result.iterations,
      'salt': base64Encode(result.salt),
      'nonce': base64Encode(result.nonce),
      'ciphertext': base64Encode(result.ciphertext),
      'tag': base64Encode(result.tag),
      'aadContext': aadContext,
    };
  }

  /// Decrypts a portable passphrase-encrypted export envelope.
  Future<String> decryptPortableExport({
    required String passphrase,
    required Map<String, dynamic> envelopeMap,
    required String expectedAadContext,
  }) async {
    if (passphrase.isEmpty) {
      throw const DecryptionException('Import passphrase must not be empty.');
    }
    try {
      final aad = envelopeMap['aadContext'] as String;
      if (aad != expectedAadContext) {
        throw const AuthenticationException(
          'Portable export AAD context mismatch.',
        );
      }
      final salt = Uint8List.fromList(
        base64Decode(envelopeMap['salt'] as String),
      );
      final iterations = (envelopeMap['iterations'] as num).toInt();
      final nonce = Uint8List.fromList(
        base64Decode(envelopeMap['nonce'] as String),
      );
      final ciphertext = Uint8List.fromList(
        base64Decode(envelopeMap['ciphertext'] as String),
      );
      final tag = Uint8List.fromList(
        base64Decode(envelopeMap['tag'] as String),
      );

      final bytes = await _provider.decryptWithPassphrase(
        passphrase: passphrase,
        salt: salt,
        iterations: iterations,
        nonce: nonce,
        ciphertext: ciphertext,
        tag: tag,
        aad: Uint8List.fromList(utf8.encode(expectedAadContext)),
      );
      return utf8.decode(bytes);
    } on DyutiDBException {
      rethrow;
    } catch (e) {
      throw DatabaseCorruptedException(
        'Malformed portable encrypted export payload.',
        cause: e,
      );
    }
  }
}
