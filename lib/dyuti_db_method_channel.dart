import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'dyuti_db_platform_interface.dart';
import 'src/encryption/cipher_interface.dart';
import 'src/exceptions/dyuti_db_exception.dart';

/// MethodChannel implementation of [DyutiDbPlatform] communicating with native
/// Kotlin (Android) and Swift (iOS) security modules.
class MethodChannelDyutiDb extends DyutiDbPlatform {
  @visibleForTesting
  final methodChannel = const MethodChannel('dyuti_db');

  Never _mapPlatformException(PlatformException e) {
    final msg = e.message ?? 'Native platform error.';
    switch (e.code) {
      case 'KEY_NOT_FOUND':
        throw KeyNotFoundException(msg, cause: e);
      case 'AUTHENTICATION_FAILED':
        throw AuthenticationException(msg, cause: e);
      case 'DECRYPTION_FAILED':
        throw DecryptionException(msg, cause: e);
      case 'ENCRYPTION_FAILED':
        throw EncryptionException(msg, cause: e);
      case 'UNSUPPORTED_PLATFORM':
        throw UnsupportedPlatformException(msg, cause: e);
      case 'STORAGE_ERROR':
        throw StorageException(msg, cause: e);
      default:
        throw DyutiDBException(msg, code: e.code, cause: e);
    }
  }

  Future<T> _invoke<T>(String method, [Map<String, dynamic>? args]) async {
    try {
      final result = await methodChannel.invokeMethod<T>(method, args);
      if (result == null) {
        throw DyutiDBException('Platform method "$method" returned null.');
      }
      return result;
    } on PlatformException catch (e) {
      _mapPlatformException(e);
    } on MissingPluginException catch (e) {
      throw UnsupportedPlatformException(
        'Native DyutiDB security plugin is not available on this platform. '
        'Only Android and iOS native security plugins are built in; '
        'provide a custom storage directory or run on Android/iOS.',
        cause: e,
      );
    }
  }

  @override
  Future<String?> getPlatformVersion() async {
    try {
      return await methodChannel.invokeMethod<String>('getPlatformVersion');
    } on PlatformException catch (e) {
      _mapPlatformException(e);
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<String> getDefaultStorageDirectory() {
    return _invoke<String>('getDefaultStorageDirectory');
  }

  @override
  Future<void> generateKey(String keyAlias) async {
    try {
      await methodChannel.invokeMethod<void>('generateKey', {
        'keyAlias': keyAlias,
      });
    } on PlatformException catch (e) {
      _mapPlatformException(e);
    } on MissingPluginException catch (e) {
      throw UnsupportedPlatformException(
        'Native key generation is unavailable on this platform.',
        cause: e,
      );
    }
  }

  @override
  Future<bool> keyExists(String keyAlias) {
    return _invoke<bool>('keyExists', {'keyAlias': keyAlias});
  }

  @override
  Future<void> deleteKey(String keyAlias) async {
    try {
      await methodChannel.invokeMethod<void>('deleteKey', {
        'keyAlias': keyAlias,
      });
    } on PlatformException catch (e) {
      _mapPlatformException(e);
    } on MissingPluginException catch (e) {
      throw UnsupportedPlatformException(
        'Native key deletion is unavailable on this platform.',
        cause: e,
      );
    }
  }

  @override
  Future<CipherOutput> encrypt({
    required String keyAlias,
    required Uint8List plaintext,
    required Uint8List aad,
  }) async {
    final result = await _invoke<Map<Object?, Object?>>('encrypt', {
      'keyAlias': keyAlias,
      'plaintext': plaintext,
      'aad': aad,
    });
    return CipherOutput(
      nonce: result['nonce'] as Uint8List,
      ciphertext: result['ciphertext'] as Uint8List,
      tag: result['tag'] as Uint8List,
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
    return _invoke<Uint8List>('decrypt', {
      'keyAlias': keyAlias,
      'nonce': nonce,
      'ciphertext': ciphertext,
      'tag': tag,
      'aad': aad,
    });
  }

  @override
  Future<PassphraseCipherOutput> encryptWithPassphrase({
    required String passphrase,
    required Uint8List plaintext,
    required Uint8List aad,
    int iterations = 120000,
  }) async {
    final result = await _invoke<Map<Object?, Object?>>(
      'encryptWithPassphrase',
      {
        'passphrase': passphrase,
        'plaintext': plaintext,
        'aad': aad,
        'iterations': iterations,
      },
    );
    return PassphraseCipherOutput(
      salt: result['salt'] as Uint8List,
      iterations: (result['iterations'] as num).toInt(),
      nonce: result['nonce'] as Uint8List,
      ciphertext: result['ciphertext'] as Uint8List,
      tag: result['tag'] as Uint8List,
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
    return _invoke<Uint8List>('decryptWithPassphrase', {
      'passphrase': passphrase,
      'salt': salt,
      'iterations': iterations,
      'nonce': nonce,
      'ciphertext': ciphertext,
      'tag': tag,
      'aad': aad,
    });
  }
}

DyutiDbPlatform createDefaultPlatform() => MethodChannelDyutiDb();
