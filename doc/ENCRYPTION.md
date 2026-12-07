# DyutiDB Encryption & Key Management

## 1. Cryptographic Design

DyutiDB uses **AES-256-GCM** (Authenticated Encryption with Associated Data) implemented exclusively through native OS cryptographic APIs:

- **Android**: `javax.crypto.Cipher.getInstance("AES/GCM/NoPadding")` backed by `AndroidKeyStore` (`KeyProperties.KEY_ALGORITHM_AES`, `256`-bit key size, `BLOCK_MODE_GCM`, `ENCRYPTION_PADDING_NONE`, `randomizedEncryptionRequired = true`).
- **iOS**: Apple `CryptoKit` (`AES.GCM.seal` / `AES.GCM.open`) backed by keys stored in the iOS **Keychain** (`kSecClassGenericPassword` with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and `SecRandomCopyBytes` for 256-bit key generation).

No cryptographic primitive is re-implemented in Dart, and no third-party Dart/Flutter encryption package is used.

---

## 2. Key Lifecycle

1. **Key Alias Scheme**: Each encrypted database and key version maps to an isolated platform key alias:
   `dyuti_db.<databaseId>.v<keyVersion>`
2. **Generation**: When an encrypted database is created, a 256-bit AES key is generated directly inside Android Keystore or via `SecRandomCopyBytes` into iOS Keychain (`v1`).
3. **Retrieval & Unlock**: When opening an encrypted database, DyutiDB verifies key availability via `KeyManager.keyExists(databaseId, keyVersion)`. If the key is missing (e.g., app uninstalled/reinstalled with restored files, or Keystore cleared), DyutiDB throws `KeyNotFoundException` without modifying or destroying database files.
4. **Nonce Uniqueness**:
   - On Android, `randomizedEncryptionRequired = true` enforces OS-generated CSPRNG 12-byte (96-bit) IVs inside `Cipher.init(ENCRYPT_MODE)` so nonce reuse is prevented by the Keystore provider.
   - On iOS, `CryptoKit.AES.GCM.seal` generates a fresh random 12-byte `AES.GCM.Nonce()` per encryption call.
   - Additionally, `EncryptionManager` tracks used nonces per active session/key version to reject duplicate nonces defensively.
5. **Authentication & AAD**:
   - All ciphertexts use a 128-bit (16-byte) GCM authentication tag.
   - Associated Authenticated Data (`aadContext`) binds the ciphertext to its exact `databaseId`, scope (`snapshot`, `wal`, `tx_wal`, `index`, `backup`), and collection/sequence identifier.
   - Plaintext is never returned before GCM authentication tag verification succeeds.
   - Any tag mismatch or tampering throws `AuthenticationException`.
6. **Key Rotation**:
   - `db.rotateKey()`:
     1. Acquires an exclusive database write lock.
     2. Generates a new platform key version `v(N+1)`.
     3. Checkpoints all collections cleanly.
     4. Re-encrypts every collection snapshot, active WAL, and index with `v(N+1)` using atomic file replacement.
     5. Atomically updates `manifest.json` to `keyVersion = N+1`.
     6. Deletes old key version `vN` only after the new manifest is durably persisted.
   - If a crash occurs mid-rotation, recovery inspects both `vN` and `v(N+1)` and completes or rolls back safely without deleting either key prematurely.
7. **Key Deletion**:
   - `DyutiDB.deleteDatabase(name)` removes the database files first (or only deletes the key once files are removed) and deletes all associated key versions from Keystore/Keychain.

---

## 3. Backup, Export & Device-Bound Key Limitations

- **Device-bound local backups (`db.backup()`)**:
  - Backed-up files remain encrypted with the database's Keystore/Keychain key (`vN`).
  - Because Android Keystore keys and iOS `ThisDeviceOnly` Keychain items are non-exportable and bound to the device, **local device-bound backups cannot be decrypted on a different device or after a factory reset / OS key wipe**.
- **Portable Encrypted Export (`db.exportEncrypted(path, passphrase: ...)`)**:
  - For cross-device migration or off-device encrypted backups, DyutiDB uses a user-supplied passphrase with native **PBKDF2-HMAC-SHA256** (`120,000` iterations, random 16-byte salt) to derive a temporary 256-bit AES-GCM export key inside the native plugin and wraps the exported archive in an authenticated envelope.
  - On import (`DyutiDB.importEncrypted(path, targetName: ..., passphrase: ...)`), the native plugin derives the key from the passphrase + salt, verifies GCM authentication, and immediately re-encrypts the imported database under a fresh device-bound Keystore/Keychain key on the target device.
- **Missing-key recovery**:
  - If a device-bound key is permanently lost (e.g., Keystore invalidated after OS wipe) and no passphrase-encrypted export exists, the data is cryptographically unrecoverable by design. DyutiDB fails explicitly with `KeyNotFoundException` and never silently wipes the database.
