import 'dart:typed_data';

import '../../dyuti_db_platform_interface.dart';
import '../encryption/cipher_interface.dart';

/// Default [CipherProvider] delegating all cryptographic operations and key
/// lifecycle calls to [DyutiDbPlatform.instance].
class PlatformCipherProvider implements CipherProvider {
  const PlatformCipherProvider();

  @override
  Future<void> generateKey(String keyAlias) =>
      DyutiDbPlatform.instance.generateKey(keyAlias);

  @override
  Future<bool> keyExists(String keyAlias) =>
      DyutiDbPlatform.instance.keyExists(keyAlias);

  @override
  Future<void> deleteKey(String keyAlias) =>
      DyutiDbPlatform.instance.deleteKey(keyAlias);

  @override
  Future<CipherOutput> encrypt({
    required String keyAlias,
    required Uint8List plaintext,
    required Uint8List aad,
  }) => DyutiDbPlatform.instance.encrypt(
    keyAlias: keyAlias,
    plaintext: plaintext,
    aad: aad,
  );

  @override
  Future<Uint8List> decrypt({
    required String keyAlias,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List tag,
    required Uint8List aad,
  }) => DyutiDbPlatform.instance.decrypt(
    keyAlias: keyAlias,
    nonce: nonce,
    ciphertext: ciphertext,
    tag: tag,
    aad: aad,
  );

  @override
  Future<PassphraseCipherOutput> encryptWithPassphrase({
    required String passphrase,
    required Uint8List plaintext,
    required Uint8List aad,
    int iterations = 120000,
  }) => DyutiDbPlatform.instance.encryptWithPassphrase(
    passphrase: passphrase,
    plaintext: plaintext,
    aad: aad,
    iterations: iterations,
  );

  @override
  Future<Uint8List> decryptWithPassphrase({
    required String passphrase,
    required Uint8List salt,
    required int iterations,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List tag,
    required Uint8List aad,
  }) => DyutiDbPlatform.instance.decryptWithPassphrase(
    passphrase: passphrase,
    salt: salt,
    iterations: iterations,
    nonce: nonce,
    ciphertext: ciphertext,
    tag: tag,
    aad: aad,
  );
}
