import '../exceptions/dyuti_db_exception.dart';
import '../models/document_metadata.dart';
import '../utils/checksum.dart';
import '../utils/validators.dart';
import 'json_decoder.dart';
import 'json_encoder.dart';

/// Validates, clones, and serializes documents and collection snapshots.
class DocumentSerializer {
  DocumentSerializer._();

  /// Validates and deep-clones user-supplied document JSON.
  static Map<String, dynamic> prepareDocumentData(Map<String, dynamic> data) {
    return Validators.sanitizeDocumentMap(data);
  }

  /// Serializes a collection base snapshot with an integrity checksum.
  static String serializeCollectionSnapshot({
    required String collection,
    required int formatVersion,
    required int version,
    required int checkpointSeq,
    required Map<String, DocumentRecord> documents,
  }) {
    final docsJson = <String, dynamic>{};
    for (final entry in documents.entries) {
      docsJson[entry.key] = entry.value.toJson();
    }
    final payload = <String, dynamic>{
      'collection': collection,
      'formatVersion': formatVersion,
      'version': version,
      'checkpointSeq': checkpointSeq,
      'documents': docsJson,
    };
    final canonical = DyutiJsonEncoder.encode(payload);
    final checksum = Crc32.hexOfString(canonical);
    payload['checksum'] = checksum;
    return DyutiJsonEncoder.encode(payload);
  }

  /// Deserializes and verifies a collection base snapshot.
  static ({
    String collection,
    int formatVersion,
    int version,
    int checkpointSeq,
    Map<String, DocumentRecord> documents,
  })
  deserializeCollectionSnapshot(String raw, {bool verifyChecksum = true}) {
    final map = DyutiJsonDecoder.decodeMap(raw, context: 'collection snapshot');
    try {
      final storedChecksum = map['checksum'] as String?;
      final collection = map['collection'] as String;
      final formatVersion = (map['formatVersion'] as num).toInt();
      final version = (map['version'] as num).toInt();
      final checkpointSeq = (map['checkpointSeq'] as num).toInt();
      final rawDocs = map['documents'] as Map<String, dynamic>;

      if (verifyChecksum && storedChecksum != null) {
        final verificationPayload = <String, dynamic>{
          'collection': collection,
          'formatVersion': formatVersion,
          'version': version,
          'checkpointSeq': checkpointSeq,
          'documents': rawDocs,
        };
        final expected = Crc32.hexOfString(
          DyutiJsonEncoder.encode(verificationPayload),
        );
        if (expected != storedChecksum) {
          throw const DatabaseCorruptedException(
            'Collection snapshot integrity checksum mismatch.',
          );
        }
      }

      final documents = <String, DocumentRecord>{};
      for (final entry in rawDocs.entries) {
        final recMap = entry.value as Map<String, dynamic>;
        documents[entry.key] = DocumentRecord.fromJson(recMap);
      }

      return (
        collection: collection,
        formatVersion: formatVersion,
        version: version,
        checkpointSeq: checkpointSeq,
        documents: documents,
      );
    } on DyutiDBException {
      rethrow;
    } catch (e) {
      throw DatabaseCorruptedException(
        'Malformed collection snapshot structure.',
        cause: e,
      );
    }
  }
}
