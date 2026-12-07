# Contributing to DyutiDB

Thank you for contributing to DyutiDB!

## Development Rules

1. **Zero external database or crypto dependencies**: Do not introduce SQLite, Hive, Isar, ObjectBox, Sembast, Realm, or third-party encryption packages.
2. **Native platform crypto only**: All cryptographic algorithms and key storage must remain delegated to Android Keystore / `javax.crypto` (Kotlin) and iOS Keychain / `CryptoKit` (Swift).
3. **Never compromise data integrity**: Always write through atomic file replacement or flushed WAL records; never silently discard corrupted databases.
4. **Never log sensitive data**: Keys, nonces paired with plaintexts, and decrypted documents must never appear in logs or exception messages.

## Running Checks Locally

```bash
dart format lib test example benchmark
flutter analyze
(cd example && flutter analyze)
flutter test
(cd example && flutter test)
```

## Platform Testing

- **Android**: Run `./gradlew testDebugUnitTest` inside `example/android/` or run `flutter test integration_test/plugin_integration_test.dart` inside `example/` on an Android emulator/device.
- **iOS**: On macOS with Xcode installed, run `flutter test integration_test/plugin_integration_test.dart` inside `example/` on an iOS simulator or physical iOS device.
