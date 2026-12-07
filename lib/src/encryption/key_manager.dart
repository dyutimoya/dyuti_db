import '../exceptions/dyuti_db_exception.dart';
import 'cipher_interface.dart';

/// Manages database-scoped cryptographic key aliases and versions through
/// [CipherProvider].
///
/// Keys never leave secure OS storage (Android Keystore / iOS Keychain) and are
/// never persisted in database files or logs.
class KeyManager {
  final CipherProvider _provider;

  KeyManager(this._provider);

  /// Canonical key alias for a given [databaseId] and [keyVersion].
  static String keyAliasFor(String databaseId, int keyVersion) {
    if (databaseId.isEmpty || keyVersion < 1) {
      throw const EncryptionException('Invalid databaseId or keyVersion.');
    }
    return 'dyuti_db.$databaseId.v$keyVersion';
  }

  /// Generates initial key version `1` (or [keyVersion]) for [databaseId].
  Future<String> generateKey(String databaseId, {int keyVersion = 1}) async {
    final alias = keyAliasFor(databaseId, keyVersion);
    await _provider.generateKey(alias);
    return alias;
  }

  /// Ensures the key for [databaseId] at [keyVersion] is present in OS secure
  /// storage; throws [KeyNotFoundException] otherwise.
  Future<void> ensureKeyAvailable(String databaseId, int keyVersion) async {
    final alias = keyAliasFor(databaseId, keyVersion);
    final exists = await _provider.keyExists(alias);
    if (!exists) {
      throw KeyNotFoundException(
        'Encryption key for database "$databaseId" (v$keyVersion) is missing '
        'from secure key storage.',
      );
    }
  }

  /// Checks whether key version [keyVersion] exists for [databaseId].
  Future<bool> hasKey(String databaseId, int keyVersion) {
    return _provider.keyExists(keyAliasFor(databaseId, keyVersion));
  }

  /// Deletes a specific [keyVersion] for [databaseId].
  Future<void> deleteKey(String databaseId, int keyVersion) {
    return _provider.deleteKey(keyAliasFor(databaseId, keyVersion));
  }

  /// Deletes keys from version `1` up to [maxKeyVersion] (inclusive) when a
  /// database is permanently deleted.
  Future<void> deleteAllKeyVersions(
    String databaseId,
    int maxKeyVersion,
  ) async {
    for (var v = 1; v <= maxKeyVersion; v++) {
      final alias = keyAliasFor(databaseId, v);
      if (await _provider.keyExists(alias)) {
        await _provider.deleteKey(alias);
      }
    }
  }
}
