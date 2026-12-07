import 'dart:convert';
import 'dart:typed_data';

import '../exceptions/dyuti_db_exception.dart';

/// Current authenticated envelope format version.
const int kCurrentEnvelopeVersion = 1;

/// Standard cipher identifier stored in manifests and envelopes.
const String kAes256GcmAlgorithm = 'AES-256-GCM';

/// Authenticated JSON envelope stored on disk whenever encryption is enabled.
///
/// Contains version, algorithm, key version, base64-encoded 96-bit nonce,
/// ciphertext, 128-bit GCM authentication tag, and the AAD context string.
class EncryptedEnvelope {
  final int envelopeVersion;
  final String algorithm;
  final int keyVersion;
  final String nonce;
  final String ciphertext;
  final String tag;
  final String aadContext;

  const EncryptedEnvelope({
    this.envelopeVersion = kCurrentEnvelopeVersion,
    this.algorithm = kAes256GcmAlgorithm,
    required this.keyVersion,
    required this.nonce,
    required this.ciphertext,
    required this.tag,
    required this.aadContext,
  });

  Uint8List decodeNonce() => _decodeBase64(nonce, 'nonce');
  Uint8List decodeCiphertext() => _decodeBase64(ciphertext, 'ciphertext');
  Uint8List decodeTag() => _decodeBase64(tag, 'tag');

  static Uint8List _decodeBase64(String value, String fieldName) {
    try {
      return Uint8List.fromList(base64Decode(value));
    } catch (e) {
      throw DatabaseCorruptedException(
        'Invalid base64 encoding in encrypted envelope field "$fieldName".',
        cause: e,
      );
    }
  }

  Map<String, dynamic> toJson() => {
    'envelopeVersion': envelopeVersion,
    'algorithm': algorithm,
    'keyVersion': keyVersion,
    'nonce': nonce,
    'ciphertext': ciphertext,
    'tag': tag,
    'aadContext': aadContext,
  };

  factory EncryptedEnvelope.fromJson(Map<String, dynamic> json) {
    try {
      final version = (json['envelopeVersion'] as num).toInt();
      if (version != kCurrentEnvelopeVersion) {
        throw DatabaseCorruptedException(
          'Unsupported encrypted envelope version: $version.',
        );
      }
      final algorithm = json['algorithm'] as String;
      if (algorithm != kAes256GcmAlgorithm) {
        throw DatabaseCorruptedException(
          'Unsupported encryption algorithm: $algorithm.',
        );
      }
      return EncryptedEnvelope(
        envelopeVersion: version,
        algorithm: algorithm,
        keyVersion: (json['keyVersion'] as num).toInt(),
        nonce: json['nonce'] as String,
        ciphertext: json['ciphertext'] as String,
        tag: json['tag'] as String,
        aadContext: json['aadContext'] as String,
      );
    } on DyutiDBException {
      rethrow;
    } catch (e) {
      throw DatabaseCorruptedException(
        'Malformed encrypted envelope structure.',
        cause: e,
      );
    }
  }
}
