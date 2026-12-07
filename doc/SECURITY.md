# DyutiDB Security Documentation

## 1. Threat Model

DyutiDB is designed to protect sensitive application data stored on mobile devices against:
- **Offline filesystem extraction**: Reading raw database files from device backups, rooted/jailbroken filesystems, or extracted app containers.
- **Ciphertext tampering & bit-flipping**: Silent modification of stored documents, WAL frames, or indexes.
- **Ciphertext substitution / rollback**: Moving an encrypted collection or frame from one collection/database/sequence to another.
- **Sensitive data leakage via logs or exceptions**: Stack traces, exception messages, and debug logs never contain raw keys, nonces paired with plaintexts, or decrypted document contents.

### Out-of-Scope Threats
- Active runtime memory inspection by a compromised OS kernel or attached debugger while the database is unlocked in RAM.
- Malicious code executing inside the same app process.

---

## 2. Cryptographic Controls

| Control | Implementation |
| --- | --- |
| Cipher | AES-256-GCM (authenticated encryption) |
| Key Size | 256 bits |
| Nonce / IV | 96 bits (12 bytes), freshly generated CSPRNG per encryption |
| Auth Tag | 128 bits (16 bytes), verified before returning plaintext |
| Android Key Store | `AndroidKeyStore` hardware-backed when available (`AES/GCM/NoPadding`) |
| iOS Key Store | iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) + `CryptoKit` |
| Portable Export KDF | PBKDF2-HMAC-SHA256, 120,000 iterations, random 128-bit salt |
| AAD Binding | Every encrypted artifact binds database ID, artifact type, and scope/seq |

---

## 3. Input & Path Safety

- Database names, collection names, and index names are validated against strict allowlists (`^[a-zA-Z0-9_-]{1,64}$`).
- Document IDs reject path separators (`/`, `\`), `..`, null bytes, and empty strings.
- Canonical path checks verify all resolved file paths remain strictly inside the configured database root directory.

---

## 4. Platform Verification Status

- **Dart Engine & Security Orchestration**: Fully tested with automated unit and integration tests on Linux/Dart VM.
- **Android Native Plugin (`DyutiDbPlugin.kt`)**: Built against Android SDK API 24+ using `AndroidKeyStore` and `javax.crypto`. Requires Android emulator/device instrumentation run to verify Keystore behavior on target hardware.
- **iOS Native Plugin (`DyutiDbPlugin.swift`)**: Built against iOS 15+ `Security` (Keychain) and `CryptoKit` (`AES.GCM`). Requires macOS/Xcode/iOS Simulator or physical iOS device to compile and test natively.
