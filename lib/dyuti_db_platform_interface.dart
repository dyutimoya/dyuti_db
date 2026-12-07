import 'dart:typed_data';

import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'src/encryption/cipher_interface.dart';
import 'src/platform/default_platform_stub.dart'
    if (dart.library.ui) 'dyuti_db_method_channel.dart';

/// Platform interface for native OS security & storage operations.
abstract class DyutiDbPlatform extends PlatformInterface {
  /// Constructs a [DyutiDbPlatform].
  DyutiDbPlatform() : super(token: _token);

  static final Object _token = Object();

  static DyutiDbPlatform _instance = createDefaultPlatform();

  /// The default instance of [DyutiDbPlatform] to use.
  static DyutiDbPlatform get instance => _instance;

  /// Platform-specific implementations should set this with their own
  /// platform-specific class that extends [DyutiDbPlatform].
  static set instance(DyutiDbPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  Future<String?> getPlatformVersion() {
    throw UnimplementedError('getPlatformVersion() has not been implemented.');
  }

  /// Returns the application-private root storage directory for DyutiDB.
  Future<String> getDefaultStorageDirectory() {
    throw UnimplementedError(
      'getDefaultStorageDirectory() has not been implemented.',
    );
  }

  Future<void> generateKey(String keyAlias) {
    throw UnimplementedError('generateKey() has not been implemented.');
  }

  Future<bool> keyExists(String keyAlias) {
    throw UnimplementedError('keyExists() has not been implemented.');
  }

  Future<void> deleteKey(String keyAlias) {
    throw UnimplementedError('deleteKey() has not been implemented.');
  }

  Future<CipherOutput> encrypt({
    required String keyAlias,
    required Uint8List plaintext,
    required Uint8List aad,
  }) {
    throw UnimplementedError('encrypt() has not been implemented.');
  }

  Future<Uint8List> decrypt({
    required String keyAlias,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List tag,
    required Uint8List aad,
  }) {
    throw UnimplementedError('decrypt() has not been implemented.');
  }

  Future<PassphraseCipherOutput> encryptWithPassphrase({
    required String passphrase,
    required Uint8List plaintext,
    required Uint8List aad,
    int iterations = 120000,
  }) {
    throw UnimplementedError(
      'encryptWithPassphrase() has not been implemented.',
    );
  }

  Future<Uint8List> decryptWithPassphrase({
    required String passphrase,
    required Uint8List salt,
    required int iterations,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List tag,
    required Uint8List aad,
  }) {
    throw UnimplementedError(
      'decryptWithPassphrase() has not been implemented.',
    );
  }
}
