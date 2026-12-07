# DyutiDB Physical Storage Format (Format Version 1)

## 1. Directory Layout

```text
<root_storage_dir>/
└── databases/
    └── <database_name>/
        ├── manifest.json                 # Database manifest & collection registry
        ├── db.lock                       # Advisory single-process lock file
        ├── collections/
        │   ├── <col>.meta.json           # Collection metadata & checkpoint watermark
        │   ├── <col>.data.json           # Collection base snapshot (plain or encrypted envelope)
        │   └── <col>.wal                 # Append-only NDJSON incremental write-ahead frames
        ├── indexes/
        │   └── <col>__<idx>.idx.json     # Persisted secondary index (plain or encrypted envelope)
        ├── journal/
        │   └── tx_wal.log                # Database-wide multi-collection transaction WAL
        └── backups/
            └── <backup_name>/            # Local backups (manifest + checksums + data)
```

All names (`database_name`, `collection_name`, `index_name`, `document_id`) are strictly validated against path traversal (`..`, `/`, `\`, null bytes, control chars) before path construction.

---

## 2. Manifest Format (`manifest.json`)

The manifest tracks database identity, versioning, encryption configuration, and registered collections without storing sensitive document contents or keys:

```json
{
  "databaseId": "550e8400-e29b-41d4-a716-446655440000",
  "name": "my_app",
  "formatVersion": 1,
  "storageFormatVersion": 1,
  "schemaVersion": 1,
  "createdAt": "2026-12-07T18:23:32.000Z",
  "updatedAt": "2026-12-07T18:25:10.000Z",
  "encryptionEnabled": true,
  "encryptionAlgorithm": "AES-256-GCM",
  "keyVersion": 1,
  "collections": {
    "users": {
      "name": "users",
      "version": 1,
      "createdAt": "2026-12-07T18:23:32.000Z",
      "updatedAt": "2026-12-07T18:25:10.000Z",
      "indexes": ["email_index"]
    }
  }
}
```

---

## 3. Collection Metadata (`collections/<col>.meta.json`)

```json
{
  "collection": "users",
  "formatVersion": 1,
  "version": 1,
  "checkpointSeq": 120,
  "lastSeq": 125,
  "documentCount": 42,
  "createdAt": "2026-12-07T18:23:32.000Z",
  "updatedAt": "2026-12-07T18:25:10.000Z"
}
```

---

## 4. Collection Base Snapshot (`collections/<col>.data.json`)

### Unencrypted Logical Representation

```json
{
  "collection": "users",
  "formatVersion": 1,
  "version": 1,
  "checkpointSeq": 120,
  "checksum": "<sha256_or_fnv_integrity_digest>",
  "documents": {
    "user_001": {
      "id": "user_001",
      "version": 3,
      "createdAt": "2026-12-07T18:23:32.000Z",
      "updatedAt": "2026-12-07T18:24:00.000Z",
      "data": {
        "name": "John",
        "age": 25
      }
    }
  }
}
```

### Encrypted Physical Representation (JSON Envelope)

When encryption is enabled, the UTF-8 serialized snapshot JSON is encrypted with AES-256-GCM and stored inside an authenticated envelope:

```json
{
  "envelopeVersion": 1,
  "algorithm": "AES-256-GCM",
  "keyVersion": 1,
  "nonce": "<base64_12_bytes>",
  "ciphertext": "<base64_ciphertext>",
  "tag": "<base64_16_bytes>",
  "aadContext": "dyutidb:v1:<databaseId>:snapshot:<col>"
}
```

Note: The `aadContext` string is passed as Additional Authenticated Data (AAD) to AES-256-GCM so tampering with the envelope or moving a file between collections/databases immediately fails tag verification.

---

## 5. Incremental Collection WAL (`collections/<col>.wal`)

Each line in `<col>.wal` is a self-contained JSON frame terminated by `\n`:

- **Unencrypted mode**:
  ```json
  {"seq":121,"op":"put","docId":"user_002","record":{...},"checksum":"<hex>"}
  ```
- **Encrypted mode**:
  ```json
  {"seq":121,"envelope":{...EncryptedEnvelope...}}
  ```
  where the encrypted payload contains `{"seq":121,"op":"put","docId":"user_002","record":{...}}` authenticated with AAD `dyutidb:v1:<databaseId>:wal:<col>:<seq>`.

Supported WAL operations:
- `put`: Insert, update, replace, or upsert a document record.
- `delete`: Remove a document ID.
- `clear`: Remove all documents in the collection.

---

## 6. Multi-Collection Transaction WAL (`journal/tx_wal.log`)

Line-delimited JSON records (encrypted per frame when encryption is enabled):

1. `TX_PREPARE`: Contains `txId` and ordered list of collection operations (`col`, `op`, `docId`, `record`, `targetSeq`).
2. `TX_COMMIT`: Contains `txId` and `committedAt`. Marks the transaction durable.
3. `TX_DONE`: Contains `txId`. Indicates all collection WALs have been updated.

---

## 7. Index File (`indexes/<col>__<idx>.idx.json`)

Contains index definition (`name`, `field`, `unique`, `version`) and serialized index postings (`valueKey -> [docIds]`), wrapped in `EncryptedEnvelope` when encryption is enabled. Indexes are purely derived artifacts and can always be rebuilt from collection data.

---

## 8. Backward Compatibility

- Every file carries an explicit `formatVersion` / `envelopeVersion`.
- Future format changes increment `formatVersion` and provide non-destructive read/upgrade paths with automatic pre-upgrade backups.
- Older/unsupported future versions fail explicitly with `DatabaseCorruptedException` or `StorageException` instead of misparsing data.
