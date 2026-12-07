## 0.1.0

* Initial release of **DyutiDB**, an independent, encrypted, offline-first JSON document database for Flutter and Dart.
* Implemented hybrid snapshot + incremental append-only WAL storage engine with atomic file replacement and LRU collection caching.
* Implemented document CRUD (`insert`, `insertMany`, `insertManyWithIds`, `get`, `getById`, `update`, `updateMany`, `replace`, `upsert`, `delete`, `deleteIfExists`, `deleteMany`, `clear`) and validation.
* Implemented fluent query engine (`equals`, `notEquals`, `greaterThan`, `greaterThanOrEqual`, `lessThan`, `lessThanOrEqual`, `contains`, `startsWith`, `endsWith`, `isNull`, `isNotNull`, `isMissing`, `isPresent`, `isNullOrMissing`, `arrayContains`, `inList`, `notInList`, nested fields, `AND`/`OR` groups, sorting, offset/limit pagination, `count`, `first`).
* Implemented secondary indexing (single-field, nested-field, unique constraints, persistence, and automatic rebuild from documents).
* Implemented multi-collection ACID transactions via two-phase WAL (`TX_PREPARE`, `TX_COMMIT`, `TX_DONE`) and crash recovery.
* Implemented AES-256-GCM encryption orchestration with Android Keystore (`DyutiDbPlugin.kt`) and iOS Keychain + CryptoKit (`DyutiDbPlugin.swift`), key rotation, and portable PBKDF2-HMAC-SHA256 passphrase exports.
* Implemented full database and collection backup/restore with checksum verification, plus schema migrations with automatic pre-migration safety backups.
