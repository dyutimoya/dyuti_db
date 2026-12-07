import '../exceptions/dyuti_db_exception.dart';
import '../filesystem/atomic_writer.dart';
import '../filesystem/file_manager.dart';
import '../filesystem/file_reader.dart';
import '../filesystem/file_writer.dart';
import 'journal_engine.dart';
import 'storage_engine.dart';

/// Summary of actions taken during crash recovery and integrity validation.
class RecoveryReport {
  final int staleTempFilesRemoved;
  final int committedTransactionsReplayed;
  final int uncommittedTransactionsDiscarded;
  final int collectionWalsTrimmed;
  final int collectionsValidated;

  const RecoveryReport({
    required this.staleTempFilesRemoved,
    required this.committedTransactionsReplayed,
    required this.uncommittedTransactionsDiscarded,
    required this.collectionWalsTrimmed,
    required this.collectionsValidated,
  });
}

/// Performs idempotent crash recovery and structural integrity checks on
/// database open or explicit verification.
class RecoveryEngine {
  RecoveryEngine._();

  /// Runs full crash recovery and integrity validation on [storage].
  ///
  /// Never destroys or replaces corrupted databases with empty data; throws
  /// [DatabaseCorruptedException], [AuthenticationException], or
  /// [KeyNotFoundException] when unrecoverable tampering or corruption exists.
  static Future<RecoveryReport> recover(StorageEngine storage) async {
    final files = storage.files;

    // 1. Clean stale temporary files left by interrupted atomic replacements.
    final cleanedTemps = await FileManager.cleanStaleTempFiles(
      files.databaseDir,
    );

    // 2. Trim incomplete tail frames in collection WALs BEFORE replaying TX WAL.
    var walsTrimmed = 0;
    for (final colName in storage.listCollections()) {
      final walPath = files.collectionWalFile(colName);
      if (await FileReader.exists(walPath)) {
        final walRes = await storage.journalEngine.readCollectionWal(
          walPath: walPath,
          collectionName: colName,
        );
        if (walRes.hasIncompleteTail) {
          await FileWriter.truncateAndFlush(walPath, walRes.validByteLength);
          walsTrimmed++;
        }
      }
    }

    // 3. Recover multi-collection transaction WAL (`journal/tx_wal.log`).
    var replayedTxs = 0;
    var discardedTxs = 0;
    if (await FileReader.exists(files.txWalFile)) {
      final txRes = await storage.journalEngine.readTxWal(files.txWalFile);
      if (txRes.hasIncompleteTail) {
        await FileWriter.truncateAndFlush(
          files.txWalFile,
          txRes.validByteLength,
        );
      }

      final prepared = <String, TxWalEntry>{};
      final committed = <String>{};
      final done = <String>{};

      for (final entry in txRes.entries) {
        switch (entry.stage) {
          case TxWalStage.prepare:
            prepared[entry.txId] = entry;
          case TxWalStage.commit:
            committed.add(entry.txId);
          case TxWalStage.done:
            done.add(entry.txId);
        }
      }

      for (final entry in prepared.entries) {
        final txId = entry.key;
        if (!committed.contains(txId)) {
          // Crash occurred before commit point -> safely discarded.
          discardedTxs++;
          continue;
        }
        if (!done.contains(txId)) {
          // Crash occurred after commit point -> idempotently redo.
          await storage.applyTransactionOperations(
            entry.value.operations,
            txId: txId,
          );
          await storage.journalEngine.appendTxEntry(
            txWalPath: files.txWalFile,
            entry: TxWalEntry(
              stage: TxWalStage.done,
              txId: txId,
              timestamp: DateTime.now().toUtc(),
            ),
          );
          replayedTxs++;
        }
      }

      // All committed transactions are now durable in collection WALs; compact tx_wal.
      if (txRes.entries.isNotEmpty) {
        await AtomicWriter.writeBytesAtomic(files.txWalFile, const []);
      }
    }

    // 4. Validate every registered collection (snapshot, WAL, metadata, indexes).
    final collections = storage.listCollections();
    for (final colName in collections) {
      await storage.loadCollection(colName);
    }

    return RecoveryReport(
      staleTempFilesRemoved: cleanedTemps,
      committedTransactionsReplayed: replayedTxs,
      uncommittedTransactionsDiscarded: discardedTxs,
      collectionWalsTrimmed: walsTrimmed,
      collectionsValidated: collections.length,
    );
  }

  /// Verifies integrity of all collections and indexes without discarding errors.
  static Future<void> verifyIntegrity(StorageEngine storage) async {
    for (final colName in storage.listCollections()) {
      final col = await storage.loadCollection(colName);
      for (final idx in col.indexes.values) {
        if (!idx.isConsistentWith(col.documents)) {
          throw DatabaseCorruptedException(
            'Index "${idx.definition.name}" on "$colName" is out of sync.',
          );
        }
      }
    }
  }
}
