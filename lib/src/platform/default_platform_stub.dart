import 'dart:typed_data';

import '../../dyuti_db_platform_interface.dart';
import '../encryption/cipher_interface.dart';
import '../exceptions/dyuti_db_exception.dart';

/// Pure-Dart fallback [DyutiDbPlatform] when running outside Flutter (`dart:ui` unavailable).
class DefaultDyutiDbPlatform extends DyutiDbPlatform {
  @override
  Future<String?> getPlatformVersion() async => null;

  @override
  Future<String> getDefaultStorageDirectory() {
    throw const UnsupportedPlatformException(
      'No default storage directory provider outside Flutter runtime; '
      'pass an explicit `directory` parameter.',
    );
  }

  @override
  Future<void> generateKey(String keyAlias) {
    throw const UnsupportedPlatformException(
      'Native key storage requires Flutter Android/iOS runtime or a custom CipherProvider.',
    );
  }

  @override
  Future<bool> keyExists(String keyAlias) {
    throw const UnsupportedPlatformException(
      'Native key storage requires Flutter Android/iOS runtime or a custom CipherProvider.',
    );
  }

  @override
  Future<void> deleteKey(String keyAlias) {
    throw const UnsupportedPlatformException(
      'Native key storage requires Flutter Android/iOS runtime or a custom CipherProvider.',
    );
  }

  @override
  Future<CipherOutput> encrypt({
    required String keyAlias,
    required Uint8List plaintext,
    required Uint8List aad,
  }) {
    throw const UnsupportedPlatformException(
      'Native AES-256-GCM encryption requires Flutter Android/iOS runtime or a custom CipherProvider.',
    );
  }

  @override
  Future<Uint8List> decrypt({
    required String keyAlias,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List tag,
    required Uint8List aad,
  }) {
    throw const UnsupportedPlatformException(
      'Native AES-256-GCM decryption requires Flutter Android/iOS runtime or a custom CipherProvider.',
    );
  }

  @override
  Future<PassphraseCipherOutput> encryptWithPassphrase({
    required String passphrase,
    required Uint8List plaintext,
    required Uint8List aad,
    int iterations = 120000,
  }) {
    throw const UnsupportedPlatformException(
      'Native PBKDF2/AES-GCM requires Flutter Android/iOS runtime or a custom CipherProvider.',
    );
  }

  @override
  Future<Uint8List> decryptWithPassphrase({
    required String passphrase,
    required Uint8List salt,
    required int iterations,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List tag,
    required Uint8List aad,
  }) {
    throw const UnsupportedPlatformException(
      'Native PBKDF2/AES-GCM requires Flutter Android/iOS runtime or a custom CipherProvider.',
    );
  }
}

DyutiDbPlatform createDefaultPlatform() => DefaultDyutiDbPlatform();
