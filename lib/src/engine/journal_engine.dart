import 'dart:convert';
import 'dart:io';

import '../encryption/encryption_manager.dart';
import '../encryption/encryption_metadata.dart';
import '../exceptions/dyuti_db_exception.dart';
import '../filesystem/file_writer.dart';
import '../models/document_metadata.dart';
import '../serialization/json_decoder.dart';
import '../serialization/json_encoder.dart';
import '../utils/checksum.dart';

/// Operation types recorded in collection WAL files.
enum WalOperationType {
  put,
  delete,
  clear;

  static WalOperationType fromString(String value) {
    switch (value) {
      case 'put':
        return WalOperationType.put;
      case 'delete':
        return WalOperationType.delete;
      case 'clear':
        return WalOperationType.clear;
      default:
        throw DatabaseCorruptedException('Unknown WAL operation "$value".');
    }
  }
}

/// A single incremental mutation record inside `collections/<col>.wal`.
class CollectionWalFrame {
  final int seq;
  final WalOperationType op;
  final String? docId;
  final DocumentRecord? record;
  final String? txId;

  const CollectionWalFrame({
    required this.seq,
    required this.op,
    this.docId,
    this.record,
    this.txId,
  });

  Map<String, dynamic> toPayloadJson() => {
    'seq': seq,
    'op': op.name,
    if (docId != null) 'docId': docId,
    if (record != null) 'record': record!.toJson(),
    if (txId != null) 'txId': txId,
  };

  factory CollectionWalFrame.fromPayloadJson(Map<String, dynamic> json) {
    try {
      final seq = (json['seq'] as num).toInt();
      final op = WalOperationType.fromString(json['op'] as String);
      final docId = json['docId'] as String?;
      final rawRecord = json['record'] as Map<String, dynamic>?;
      final txId = json['txId'] as String?;
      return CollectionWalFrame(
        seq: seq,
        op: op,
        docId: docId,
        record: rawRecord != null ? DocumentRecord.fromJson(rawRecord) : null,
        txId: txId,
      );
    } on DyutiDBException {
      rethrow;
    } catch (e) {
      throw DatabaseCorruptedException(
        'Malformed collection WAL frame payload.',
        cause: e,
      );
    }
  }
}

/// Result of reading a collection WAL, including any incomplete crash tail info.
class WalReadResult {
  final List<CollectionWalFrame> frames;
  final bool hasIncompleteTail;
  final int validByteLength;

  const WalReadResult({
    required this.frames,
    required this.hasIncompleteTail,
    required this.validByteLength,
  });
}

/// Stages in the multi-collection transaction WAL (`journal/tx_wal.log`).
enum TxWalStage {
  prepare,
  commit,
  done;

  static TxWalStage fromString(String value) {
    switch (value) {
      case 'prepare':
        return TxWalStage.prepare;
      case 'commit':
        return TxWalStage.commit;
      case 'done':
        return TxWalStage.done;
      default:
        throw DatabaseCorruptedException('Unknown TX WAL stage "$value".');
    }
  }
}

/// A staged operation inside a multi-collection transaction WAL entry.
class TxStagedOperation {
  final String collection;
  final CollectionWalFrame frame;

  const TxStagedOperation({required this.collection, required this.frame});

  Map<String, dynamic> toJson() => {
    'collection': collection,
    'frame': frame.toPayloadJson(),
  };

  factory TxStagedOperation.fromJson(Map<String, dynamic> json) {
    return TxStagedOperation(
      collection: json['collection'] as String,
      frame: CollectionWalFrame.fromPayloadJson(
        json['frame'] as Map<String, dynamic>,
      ),
    );
  }
}

/// Frame persisted in `journal/tx_wal.log`.
class TxWalEntry {
  final TxWalStage stage;
  final String txId;
  final DateTime timestamp;
  final List<TxStagedOperation> operations;

  const TxWalEntry({
    required this.stage,
    required this.txId,
    required this.timestamp,
    this.operations = const [],
  });

  Map<String, dynamic> toJson() => {
    'stage': stage.name,
    'txId': txId,
    'timestamp': timestamp.toUtc().toIso8601String(),
    if (operations.isNotEmpty)
      'operations': operations.map((op) => op.toJson()).toList(),
  };

  factory TxWalEntry.fromJson(Map<String, dynamic> json) {
    try {
      final rawOps = json['operations'] as List<dynamic>? ?? const [];
      return TxWalEntry(
        stage: TxWalStage.fromString(json['stage'] as String),
        txId: json['txId'] as String,
        timestamp: DateTime.parse(json['timestamp'] as String).toUtc(),
        operations: rawOps
            .map((e) => TxStagedOperation.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
    } on DyutiDBException {
      rethrow;
    } catch (e) {
      throw DatabaseCorruptedException(
        'Malformed transaction WAL entry.',
        cause: e,
      );
    }
  }
}

/// Reads and writes collection-level and transaction-level Write-Ahead Logs.
class JournalEngine {
  final String databaseId;
  final bool encryptionEnabled;
  final int keyVersion;
  final EncryptionManager? encryptionManager;

  JournalEngine({
    required this.databaseId,
    required this.encryptionEnabled,
    required this.keyVersion,
    this.encryptionManager,
  });

  /// Creates an updated copy when key rotation increments [newKeyVersion].
  JournalEngine withKeyVersion(int newKeyVersion) {
    return JournalEngine(
      databaseId: databaseId,
      encryptionEnabled: encryptionEnabled,
      keyVersion: newKeyVersion,
      encryptionManager: encryptionManager,
    );
  }

  /// Appends [frames] to the collection WAL at [walPath] and flushes to storage.
  Future<void> appendCollectionFrames({
    required String walPath,
    required String collectionName,
    required List<CollectionWalFrame> frames,
  }) async {
    if (frames.isEmpty) return;

    final lines = <String>[];
    for (final frame in frames) {
      final payloadMap = frame.toPayloadJson();
      final payloadJson = DyutiJsonEncoder.encode(payloadMap);

      if (encryptionEnabled) {
        final manager = encryptionManager!;
        final aad = EncryptionManager.buildAadContext(
          databaseId: databaseId,
          scope: 'wal',
          detail: '$collectionName:${frame.seq}',
        );
        final envelope = await manager.encryptString(
          databaseId: databaseId,
          keyVersion: keyVersion,
          aadContext: aad,
          plaintext: payloadJson,
        );
        lines.add(
          DyutiJsonEncoder.encode({
            'seq': frame.seq,
            'envelope': envelope.toJson(),
          }),
        );
      } else {
        final checksum = Crc32.hexOfString(payloadJson);
        lines.add(
          DyutiJsonEncoder.encode({
            'seq': frame.seq,
            'payload': payloadMap,
            'checksum': checksum,
          }),
        );
      }
    }

    await FileWriter.appendLinesAndFlush(walPath, lines);
  }

  /// Reads and verifies all frames from [walPath].
  ///
  /// Detects unacknowledged incomplete tail lines (crash mid-write) vs genuine
  /// mid-log corruption or tampering.
  Future<WalReadResult> readCollectionWal({
    required String walPath,
    required String collectionName,
  }) async {
    final file = File(walPath);
    if (!await file.exists()) {
      return const WalReadResult(
        frames: [],
        hasIncompleteTail: false,
        validByteLength: 0,
      );
    }

    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      return const WalReadResult(
        frames: [],
        hasIncompleteTail: false,
        validByteLength: 0,
      );
    }

    final lineSlices = _splitNewlineSlices(bytes);
    final frames = <CollectionWalFrame>[];
    var validByteLength = 0;
    var hasIncompleteTail = false;

    for (var i = 0; i < lineSlices.length; i++) {
      final slice = lineSlices[i];
      final isLast = i == lineSlices.length - 1;
      if (slice.bytes.isEmpty) {
        validByteLength = slice.endOffsetWithNewline;
        continue;
      }

      // A trailing slice without a newline was interrupted mid-append.
      if (isLast && !slice.terminatedByNewline) {
        hasIncompleteTail = true;
        break;
      }

      String lineText;
      try {
        lineText = utf8.decode(slice.bytes);
      } on FormatException catch (e) {
        if (isLast) {
          hasIncompleteTail = true;
          break;
        }
        throw DatabaseCorruptedException(
          'Corrupted UTF-8 in WAL for "$collectionName".',
          cause: e,
        );
      }

      Map<String, dynamic> wrapper;
      try {
        wrapper = DyutiJsonDecoder.decodeMap(
          lineText,
          context: 'WAL frame ($collectionName)',
        );
      } on DatabaseCorruptedException {
        if (isLast) {
          hasIncompleteTail = true;
          break;
        }
        rethrow;
      }

      if (encryptionEnabled) {
        if (!wrapper.containsKey('envelope') || !wrapper.containsKey('seq')) {
          throw DatabaseCorruptedException(
            'Expected encrypted WAL frame in "$collectionName".',
          );
        }
        final seq = (wrapper['seq'] as num).toInt();
        final envelope = EncryptedEnvelope.fromJson(
          wrapper['envelope'] as Map<String, dynamic>,
        );
        final expectedAad = EncryptionManager.buildAadContext(
          databaseId: databaseId,
          scope: 'wal',
          detail: '$collectionName:$seq',
        );
        final decryptedJson = await encryptionManager!.decryptString(
          databaseId: databaseId,
          envelope: envelope,
          expectedAadContext: expectedAad,
        );
        final payloadMap = DyutiJsonDecoder.decodeMap(
          decryptedJson,
          context: 'decrypted WAL frame',
        );
        final frame = CollectionWalFrame.fromPayloadJson(payloadMap);
        if (frame.seq != seq) {
          throw const DatabaseCorruptedException(
            'WAL sequence number mismatch inside decrypted frame.',
          );
        }
        frames.add(frame);
      } else {
        if (!wrapper.containsKey('payload') ||
            !wrapper.containsKey('checksum')) {
          throw DatabaseCorruptedException(
            'Corrupted unencrypted WAL frame in "$collectionName".',
          );
        }
        final payloadMap = wrapper['payload'] as Map<String, dynamic>;
        final storedChecksum = wrapper['checksum'] as String;
        final expectedChecksum = Crc32.hexOfString(
          DyutiJsonEncoder.encode(payloadMap),
        );
        if (storedChecksum != expectedChecksum) {
          throw DatabaseCorruptedException(
            'Checksum mismatch in WAL frame for "$collectionName".',
          );
        }
        frames.add(CollectionWalFrame.fromPayloadJson(payloadMap));
      }

      validByteLength = slice.endOffsetWithNewline;
    }

    return WalReadResult(
      frames: frames,
      hasIncompleteTail: hasIncompleteTail,
      validByteLength: validByteLength,
    );
  }

  /// Appends a transaction WAL entry to `journal/tx_wal.log` and flushes.
  Future<void> appendTxEntry({
    required String txWalPath,
    required TxWalEntry entry,
  }) async {
    final entryMap = entry.toJson();
    final entryJson = DyutiJsonEncoder.encode(entryMap);

    String line;
    if (encryptionEnabled) {
      final aad = EncryptionManager.buildAadContext(
        databaseId: databaseId,
        scope: 'tx_wal',
        detail: '${entry.txId}:${entry.stage.name}',
      );
      final envelope = await encryptionManager!.encryptString(
        databaseId: databaseId,
        keyVersion: keyVersion,
        aadContext: aad,
        plaintext: entryJson,
      );
      line = DyutiJsonEncoder.encode({
        'txId': entry.txId,
        'stage': entry.stage.name,
        'envelope': envelope.toJson(),
      });
    } else {
      line = DyutiJsonEncoder.encode({
        'txId': entry.txId,
        'stage': entry.stage.name,
        'payload': entryMap,
        'checksum': Crc32.hexOfString(entryJson),
      });
    }

    await FileWriter.appendLinesAndFlush(txWalPath, [line]);
  }

  /// Reads all valid entries from `journal/tx_wal.log`.
  Future<
    ({List<TxWalEntry> entries, bool hasIncompleteTail, int validByteLength})
  >
  readTxWal(String txWalPath) async {
    final file = File(txWalPath);
    if (!await file.exists()) {
      return (
        entries: <TxWalEntry>[],
        hasIncompleteTail: false,
        validByteLength: 0,
      );
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) {
      return (
        entries: <TxWalEntry>[],
        hasIncompleteTail: false,
        validByteLength: 0,
      );
    }

    final slices = _splitNewlineSlices(bytes);
    final entries = <TxWalEntry>[];
    var validByteLength = 0;
    var hasIncompleteTail = false;

    for (var i = 0; i < slices.length; i++) {
      final slice = slices[i];
      final isLast = i == slices.length - 1;
      if (slice.bytes.isEmpty) {
        validByteLength = slice.endOffsetWithNewline;
        continue;
      }
      if (isLast && !slice.terminatedByNewline) {
        hasIncompleteTail = true;
        break;
      }

      String lineText;
      try {
        lineText = utf8.decode(slice.bytes);
      } on FormatException catch (e) {
        if (isLast) {
          hasIncompleteTail = true;
          break;
        }
        throw DatabaseCorruptedException(
          'Corrupted UTF-8 in transaction WAL.',
          cause: e,
        );
      }

      Map<String, dynamic> wrapper;
      try {
        wrapper = DyutiJsonDecoder.decodeMap(
          lineText,
          context: 'transaction WAL',
        );
      } on DatabaseCorruptedException {
        if (isLast) {
          hasIncompleteTail = true;
          break;
        }
        rethrow;
      }

      if (encryptionEnabled) {
        final txId = wrapper['txId'] as String;
        final stage = wrapper['stage'] as String;
        final envelope = EncryptedEnvelope.fromJson(
          wrapper['envelope'] as Map<String, dynamic>,
        );
        final aad = EncryptionManager.buildAadContext(
          databaseId: databaseId,
          scope: 'tx_wal',
          detail: '$txId:$stage',
        );
        final decrypted = await encryptionManager!.decryptString(
          databaseId: databaseId,
          envelope: envelope,
          expectedAadContext: aad,
        );
        entries.add(
          TxWalEntry.fromJson(
            DyutiJsonDecoder.decodeMap(decrypted, context: 'decrypted tx WAL'),
          ),
        );
      } else {
        final payload = wrapper['payload'] as Map<String, dynamic>;
        final checksum = wrapper['checksum'] as String;
        final expected = Crc32.hexOfString(DyutiJsonEncoder.encode(payload));
        if (checksum != expected) {
          throw const DatabaseCorruptedException(
            'Checksum mismatch in transaction WAL entry.',
          );
        }
        entries.add(TxWalEntry.fromJson(payload));
      }

      validByteLength = slice.endOffsetWithNewline;
    }

    return (
      entries: entries,
      hasIncompleteTail: hasIncompleteTail,
      validByteLength: validByteLength,
    );
  }

  static List<_ByteSlice> _splitNewlineSlices(List<int> bytes) {
    final result = <_ByteSlice>[];
    var start = 0;
    for (var i = 0; i < bytes.length; i++) {
      if (bytes[i] == 0x0A) {
        result.add(
          _ByteSlice(
            bytes: bytes.sublist(start, i),
            terminatedByNewline: true,
            endOffsetWithNewline: i + 1,
          ),
        );
        start = i + 1;
      }
    }
    if (start < bytes.length) {
      result.add(
        _ByteSlice(
          bytes: bytes.sublist(start),
          terminatedByNewline: false,
          endOffsetWithNewline: bytes.length,
        ),
      );
    }
    return result;
  }
}

class _ByteSlice {
  final List<int> bytes;
  final bool terminatedByNewline;
  final int endOffsetWithNewline;

  const _ByteSlice({
    required this.bytes,
    required this.terminatedByNewline,
    required this.endOffsetWithNewline,
  });
}
