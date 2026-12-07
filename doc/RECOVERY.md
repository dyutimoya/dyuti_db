# DyutiDB Write-Ahead Logging & Crash Recovery

## 1. Durability Guarantees

DyutiDB guarantees **Atomic, Durable Single-Collection Mutations** and **Atomic Multi-Collection Transactions** within a single process:

- **No silent data loss**: Every acknowledged write has been serialized, optionally encrypted, appended to the WAL, and flushed (`RandomAccessFile.flush()`) before the Future completes.
- **No partial/torn writes**:
  - Snapshots, manifests, metadata, and indexes are replaced exclusively via `AtomicWriter`: write to `<target>.tmp.<pid>.<rand>`, flush to OS storage, and atomically rename over `<target>`.
  - Incremental WAL frames are newline-delimited JSON with integrity verification (AES-256-GCM tag when encrypted; SHA-256 frame digest when unencrypted).

> **OS / Hardware Note**: `RandomAccessFile.flush()` in Dart calls OS buffer flush (`fflush` / `fsync` depending on Dart VM implementation); while it protects against process crashes and Dart isolate termination, power loss on hardware with volatile write-back disk caches depends on OS/filesystem write barriers.

---

## 2. Single-Collection Write Sequence

1. Acquire database write lock.
2. Validate document ID, JSON types, and unique index constraints.
3. Assign monotonic collection sequence number `seq`.
4. Build WAL frame (`put`, `delete`, or `clear`).
5. Encrypt frame (if encryption is enabled) using AES-256-GCM with AAD `dyutidb:v1:<dbId>:wal:<col>:<seq>`.
6. Append frame + `\n` to `collections/<col>.wal` and flush.
7. Update in-memory collection state & indexes.
8. Release write lock.
9. If WAL frame count exceeds `walCheckpointThreshold`, trigger crash-safe checkpointing.

---

## 3. Multi-Collection Transaction Write Sequence

1. Acquire exclusive database write lock.
2. Execute transaction callback against an isolated `TransactionContext` that reads current state + buffers staged mutations (performing conflict & unique-index checks).
3. If the callback throws, discard staged mutations cleanly—zero bytes written to disk.
4. On commit:
   - Write `TX_PREPARE` frame (containing all staged collection ops and assigned sequence numbers) to `journal/tx_wal.log` and flush.
   - Write `TX_COMMIT` frame to `journal/tx_wal.log` and flush. *(Commit Point)*
   - Apply each operation to its target collection `.wal` and flush.
   - Write `TX_DONE` frame to `journal/tx_wal.log` and flush.
   - Update in-memory caches and indexes.

---

## 4. Crash Recovery Algorithm (`RecoveryEngine`)

Executed automatically during `DyutiDB.open()` before any user reads or writes:

1. **Clean stale temporary files**: Remove leftover `*.tmp.*` files from interrupted atomic writes (original target files remain intact).
2. **Recover `journal/tx_wal.log`**:
   - Scan transaction records line by line.
   - If the tail line is truncated/malformed (crash during write before commit), discard only the incomplete tail line.
   - Any `TX_PREPARE` without a matching `TX_COMMIT` is **uncommitted** -> ignored (rolled back cleanly).
   - Any `TX_COMMIT` without a matching `TX_DONE` is **committed** -> idempotently replay its operations into the target collection `.wal` files (skipping any `seq` already present in snapshot or WAL) and write `TX_DONE`.
   - Compact `tx_wal.log` once all transactions are `TX_DONE`.
3. **Recover each collection (`<col>.data.json` + `<col>.wal`)**:
   - Load and verify `<col>.data.json` (verifying AES-GCM tag or snapshot checksum). If corrupt, throw `DatabaseCorruptedException` without overwriting!
   - Replay `<col>.wal` frames where `frame.seq > snapshot.checkpointSeq`.
   - If the very last line of `<col>.wal` is incomplete (missing newline / truncated JSON from crash mid-append), truncate only that unacknowledged incomplete tail frame and preserve all prior valid frames.
   - If a middle frame fails checksum or GCM authentication, throw `DatabaseCorruptedException` or `AuthenticationException` (tampering/corruption detected!).
4. **Rebuild/Verify Indexes**:
   - Verify persisted indexes against collection state or rebuild missing/stale indexes from collection documents.
5. **Repeatability**: Recovery is completely idempotent—if a crash occurs *during* recovery, re-running `DyutiDB.open()` produces the exact same consistent database state.
