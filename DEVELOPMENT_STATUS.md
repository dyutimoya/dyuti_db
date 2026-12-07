# DyutiDB Development Status

## Current Phase
Phase 8: Testing, Benchmarking, Documentation & Release Validation

## Environment Inspection
- **Flutter SDK**: 3.47.6 (stable)
- **Dart SDK**: 3.13.5 (stable) on `linux_x64`
- **CPU / RAM**: AMD Ryzen 3 3250U (4 cores), 9.2 GiB RAM
- **Java**: OpenJDK 25.0.5.1
- **Android SDK**: Installed at `/home/dyutimoya/Android/Sdk`
- **iOS / macOS Toolchain**: Not available on Linux host (`xcodebuild` / `swift` not present).

## Completed Features
- [x] Phase 1: Flutter plugin project (`android`, `ios`, `example`, `test`) and full architecture/format/security/recovery documentation (`docs/`)
- [x] Phase 2: Storage engine, manifest management, directory layout, JSON serialization, LRU collection cache
- [x] Phase 3: Full document CRUD (`insert`, `insertMany`, `insertManyWithIds`, `get`, `getById`, `update`, `updateMany`, `replace`, `upsert`, `delete`, `deleteIfExists`, `deleteMany`, `clear`) & validation
- [x] Phase 4: Query engine (17 operators, nested dotted fields, `AND`/`OR` groups, sorting, offset/limit pagination, `count`, `first`, missing vs. explicit null handling)
- [x] Phase 5: Encryption engine (AES-256-GCM orchestration, AAD binding, nonce tracking, key rotation, portable PBKDF2-HMAC-SHA256 export/import, Android Keystore Kotlin plugin, iOS Keychain + CryptoKit Swift plugin)
- [x] Phase 6: Write-ahead logging (incremental collection WAL + multi-collection TX WAL), atomic write-flush-rename, crash recovery, single-process RW lock & session registry
- [x] Phase 7: Secondary indexing (unique/non-unique, nested fields, persistence, rebuild after corruption), ACID transactions, backup/restore/verify, schema migrations with auto-backup & rollback
- [x] Phase 8: Automated test suites (31 package tests + 1 example widget test), 1k/10k/100k benchmark suite, example Flutter app, `README.md`, `CHANGELOG.md`, `CONTRIBUTING.md`, `LICENSE`

## Test & Verification Results
- `flutter analyze` (root + example): **0 issues found**
- `flutter test` (root): **31/31 tests passed** (lifecycle, CRUD, query engine, encryption via host Python `cryptography` AES-256-GCM worker, WAL crash recovery, transactions, indexes, backup/restore, concurrency)
- `example`: `flutter test` **1/1 widget test passed**
- Android Gradle build (`flutter build apk --debug`): **Succeeded** (`app-debug.apk` built in 13.3s on incremental rebuild)
- Android Kotlin unit tests (`:dyuti_db:testDebugUnitTest`): **2/2 tests passed** (`DyutiDbPluginTest`)
- On-device Android Keystore integration test (`example/integration_test/plugin_integration_test.dart`): **Unverified** (requires physical Android device or emulator)
- iOS Swift compilation & Keychain/CryptoKit tests: **Unverified** (requires macOS + Xcode + iOS Simulator/device)

## Known Limitations & Unverified Items
1. **iOS Native Plugin (`DyutiDbPlugin.swift`)**: Cannot be compiled or tested on Linux; must be verified on macOS via `flutter build ios --no-codesign` and `flutter test integration_test/plugin_integration_test.dart`.
2. **Android Keystore Hardware Verification**: `AndroidKeyStore` operations require a physical Android device or Android emulator running `example/integration_test/plugin_integration_test.dart`.
3. **Single-Process Concurrency**: Multi-process concurrent access to the same database files is not supported.

## Architectural Decisions
1. **Hybrid Snapshot + Append-Only WAL**: Prevents rewriting large collection snapshots on small updates/deletes (~1 ms incremental updates/deletes on 100k-doc collections).
2. **Conditional Pure-Dart Platform Abstraction**: `lib/dyuti_db.dart` uses conditional import (`dart.library.ui`) so the same package works seamlessly in Flutter apps AND pure-Dart CLI/benchmark processes (`dart run`).
3. **Device-Bound Keys + Passphrase Export**: Keeps at-rest keys non-exportable inside OS Keystore/Keychain while supporting explicit passphrase PBKDF2-HMAC-SHA256 portable exports.
