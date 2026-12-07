import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dyuti_db/dyuti_db.dart';

/// Host-only test [CipherProvider] backed by Python's `cryptography` library
/// (`AESGCM` and `PBKDF2HMAC` with SHA-256) so automated tests on Linux
/// exercise genuine AES-256-GCM authenticated encryption without implementing
/// cryptographic primitives manually in Dart.
class HostAesGcmTestCipherProvider implements CipherProvider {
  final Map<String, Uint8List> _keys = {};
  Process? _worker;
  StreamIterator<String>? _lines;
  Future<void> _serial = Future.value();

  /// Exposes keys map only for negative tests (e.g. simulating key loss or wrong key).
  void removeKeyForTest(String keyAlias) => _keys.remove(keyAlias);

  void corruptKeyForTest(String keyAlias, Uint8List replacementKey) {
    _keys[keyAlias] = replacementKey;
  }

  Future<void> _ensureWorker() async {
    if (_worker != null) return;
    const script = r'''
import sys, json, os, base64
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.pbkdf2 import PBKDF2HMAC
from cryptography.hazmat.primitives import hashes
from cryptography.exceptions import InvalidTag

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    req = json.loads(line)
    op = req["op"]
    try:
        if op == "encrypt":
            key = base64.b64decode(req["key"])
            pt = base64.b64decode(req["pt"])
            aad = base64.b64decode(req["aad"])
            nonce = os.urandom(12)
            combined = AESGCM(key).encrypt(nonce, pt, aad if aad else None)
            ct, tag = combined[:-16], combined[-16:]
            print(json.dumps({
                "ok": True,
                "nonce": base64.b64encode(nonce).decode(),
                "ct": base64.b64encode(ct).decode(),
                "tag": base64.b64encode(tag).decode(),
            }), flush=True)
        elif op == "decrypt":
            key = base64.b64decode(req["key"])
            nonce = base64.b64decode(req["nonce"])
            ct = base64.b64decode(req["ct"])
            tag = base64.b64decode(req["tag"])
            aad = base64.b64decode(req["aad"])
            pt = AESGCM(key).decrypt(nonce, ct + tag, aad if aad else None)
            print(json.dumps({
                "ok": True,
                "pt": base64.b64encode(pt).decode(),
            }), flush=True)
        elif op == "enc_pass":
            pw = req["pw"].encode("utf-8")
            pt = base64.b64decode(req["pt"])
            aad = base64.b64decode(req["aad"])
            iters = int(req["iters"])
            salt = os.urandom(16)
            kdf = PBKDF2HMAC(algorithm=hashes.SHA256(), length=32, salt=salt, iterations=iters)
            key = kdf.derive(pw)
            nonce = os.urandom(12)
            combined = AESGCM(key).encrypt(nonce, pt, aad if aad else None)
            ct, tag = combined[:-16], combined[-16:]
            print(json.dumps({
                "ok": True,
                "salt": base64.b64encode(salt).decode(),
                "nonce": base64.b64encode(nonce).decode(),
                "ct": base64.b64encode(ct).decode(),
                "tag": base64.b64encode(tag).decode(),
            }), flush=True)
        elif op == "dec_pass":
            pw = req["pw"].encode("utf-8")
            salt = base64.b64decode(req["salt"])
            iters = int(req["iters"])
            nonce = base64.b64decode(req["nonce"])
            ct = base64.b64decode(req["ct"])
            tag = base64.b64decode(req["tag"])
            aad = base64.b64decode(req["aad"])
            kdf = PBKDF2HMAC(algorithm=hashes.SHA256(), length=32, salt=salt, iterations=iters)
            key = kdf.derive(pw)
            pt = AESGCM(key).decrypt(nonce, ct + tag, aad if aad else None)
            print(json.dumps({
                "ok": True,
                "pt": base64.b64encode(pt).decode(),
            }), flush=True)
    except InvalidTag:
        print(json.dumps({"ok": False, "code": "AUTH"}), flush=True)
    except Exception as e:
        print(json.dumps({"ok": False, "code": "ERR", "msg": str(e)}), flush=True)
''';
    _worker = await Process.start('python3', ['-u', '-c', script]);
    _lines = StreamIterator(
      _worker!.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
  }

  Future<Map<String, dynamic>> _callWorker(Map<String, dynamic> req) {
    final completer = Completer<Map<String, dynamic>>();
    _serial = _serial.then((_) async {
      await _ensureWorker();
      _worker!.stdin.writeln(jsonEncode(req));
      await _worker!.stdin.flush();
      if (!await _lines!.moveNext()) {
        throw const EncryptionException('Test crypto worker terminated.');
      }
      final resp = jsonDecode(_lines!.current) as Map<String, dynamic>;
      completer.complete(resp);
    });
    return completer.future;
  }

  Future<void> dispose() async {
    await _serial;
    await _lines?.cancel();
    _worker?.kill();
    _worker = null;
  }

  @override
  Future<void> generateKey(String keyAlias) async {
    // Use Python os.urandom via a simple 32-byte random key via /dev/urandom.
    final random = await File('/dev/urandom').open();
    try {
      final bytes = await random.read(32);
      _keys[keyAlias] = Uint8List.fromList(bytes);
    } finally {
      await random.close();
    }
  }

  @override
  Future<bool> keyExists(String keyAlias) async => _keys.containsKey(keyAlias);

  @override
  Future<void> deleteKey(String keyAlias) async {
    _keys.remove(keyAlias);
  }

  @override
  Future<CipherOutput> encrypt({
    required String keyAlias,
    required Uint8List plaintext,
    required Uint8List aad,
  }) async {
    final key = _keys[keyAlias];
    if (key == null) {
      throw KeyNotFoundException('Missing test key "$keyAlias".');
    }
    final resp = await _callWorker({
      'op': 'encrypt',
      'key': base64Encode(key),
      'pt': base64Encode(plaintext),
      'aad': base64Encode(aad),
    });
    if (resp['ok'] != true) {
      throw EncryptionException(resp['msg'] as String? ?? 'Encrypt failed');
    }
    return CipherOutput(
      nonce: Uint8List.fromList(base64Decode(resp['nonce'] as String)),
      ciphertext: Uint8List.fromList(base64Decode(resp['ct'] as String)),
      tag: Uint8List.fromList(base64Decode(resp['tag'] as String)),
    );
  }

  @override
  Future<Uint8List> decrypt({
    required String keyAlias,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List tag,
    required Uint8List aad,
  }) async {
    final key = _keys[keyAlias];
    if (key == null) {
      throw KeyNotFoundException('Missing test key "$keyAlias".');
    }
    final resp = await _callWorker({
      'op': 'decrypt',
      'key': base64Encode(key),
      'nonce': base64Encode(nonce),
      'ct': base64Encode(ciphertext),
      'tag': base64Encode(tag),
      'aad': base64Encode(aad),
    });
    if (resp['ok'] != true) {
      if (resp['code'] == 'AUTH') {
        throw const AuthenticationException('AES-GCM tag verification failed.');
      }
      throw DecryptionException(resp['msg'] as String? ?? 'Decrypt failed');
    }
    return Uint8List.fromList(base64Decode(resp['pt'] as String));
  }

  @override
  Future<PassphraseCipherOutput> encryptWithPassphrase({
    required String passphrase,
    required Uint8List plaintext,
    required Uint8List aad,
    int iterations = 120000,
  }) async {
    final resp = await _callWorker({
      'op': 'enc_pass',
      'pw': passphrase,
      'pt': base64Encode(plaintext),
      'aad': base64Encode(aad),
      'iters': iterations,
    });
    if (resp['ok'] != true) {
      throw EncryptionException(resp['msg'] as String? ?? 'Encrypt failed');
    }
    return PassphraseCipherOutput(
      salt: Uint8List.fromList(base64Decode(resp['salt'] as String)),
      iterations: iterations,
      nonce: Uint8List.fromList(base64Decode(resp['nonce'] as String)),
      ciphertext: Uint8List.fromList(base64Decode(resp['ct'] as String)),
      tag: Uint8List.fromList(base64Decode(resp['tag'] as String)),
    );
  }

  @override
  Future<Uint8List> decryptWithPassphrase({
    required String passphrase,
    required Uint8List salt,
    required int iterations,
    required Uint8List nonce,
    required Uint8List ciphertext,
    required Uint8List tag,
    required Uint8List aad,
  }) async {
    final resp = await _callWorker({
      'op': 'dec_pass',
      'pw': passphrase,
      'salt': base64Encode(salt),
      'iters': iterations,
      'nonce': base64Encode(nonce),
      'ct': base64Encode(ciphertext),
      'tag': base64Encode(tag),
      'aad': base64Encode(aad),
    });
    if (resp['ok'] != true) {
      if (resp['code'] == 'AUTH') {
        throw const AuthenticationException('Passphrase AES-GCM tag failed.');
      }
      throw DecryptionException(resp['msg'] as String? ?? 'Decrypt failed');
    }
    return Uint8List.fromList(base64Decode(resp['pt'] as String));
  }
}
