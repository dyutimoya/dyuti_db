import 'dart:typed_data';

/// Result of a native AES-256-GCM encryption call.
class CipherOutput {
  final Uint8List nonce;
  final Uint8List ciphertext;
  final Uint8List tag;

  const CipherOutput({
    required this.nonce,
    required this.ciphertext,
    required this.tag,
  });
}

/// Result of a passphrase-protected portable encryption operation.
class PassphraseCipherOutput {
  final Uint8List salt;
  final int iterations;
  final Uint8List nonce;
  final Uint8List ciphertext;
  final Uint8List tag;

  const PassphraseCipherOutput({
    required this.salt,
    required this.iterations,
    required this.nonce,
    required this.ciphertext,
    required this.tag,
  });
}

/// Abstraction over platform-native cryptographic operations and key lifecycle.
///
/// Production builds use [PlatformCipherProvider], which delegates exclusively
/// to Android Keystore / iOS Keychain + CryptoKit over Flutter method channels.
abstract class CipherProvider {
  /// Generates a new 256-bit AES key under [keyAlias] inside secure storage.
  Future<void> generateKey(String keyAlias);

  /// Returns `true` if a key with [keyAlias] exists in secure storage.
  Future<bool> keyExists(String keyAlias);

  /// Permanently deletes the key identified by [keyAlias].
  Future<void> deleteKey(String keyAlias);

  /// Encrypts [plaintext] using AES-256-GCM under [keyAlias] with [aad].
  Future<CipherOutput> encrypt({
    required String keyAlias,
    required Uint8List plaintext,
    required Uint8List aad,
  });

  /// Verifies [tag] + [aad] and decrypts [ciphertext] using AES-256-GCM.
  Future<Uint8List> decrypt({
    required String keyAlias,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List tag,
    required Uint8List aad,
  });

  /// Encrypts [plaintext] with a key derived from [passphrase] via PBKDF2-HMAC-SHA256.
  Future<PassphraseCipherOutput> encryptWithPassphrase({
    required String passphrase,
    required Uint8List plaintext,
    required Uint8List aad,
    int iterations = 120000,
  });

  /// Decrypts [ciphertext] using [passphrase], [salt], and [iterations].
  Future<Uint8List> decryptWithPassphrase({
    required String passphrase,
    required Uint8List salt,
    required int iterations,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List tag,
    required Uint8List aad,
  });
}
