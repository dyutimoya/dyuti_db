import 'package:dyuti_db/dyuti_db.dart';
import 'package:dyuti_db/dyuti_db_method_channel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final platform = MethodChannelDyutiDb();
  const channel = MethodChannel('dyuti_db');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test(
    'getPlatformVersion and getDefaultStorageDirectory invoke channel',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            if (call.method == 'getPlatformVersion') return 'Android 15';
            if (call.method == 'getDefaultStorageDirectory') {
              return '/data/dyuti';
            }
            if (call.method == 'keyExists') return true;
            return null;
          });

      expect(await platform.getPlatformVersion(), 'Android 15');
      expect(await platform.getDefaultStorageDirectory(), '/data/dyuti');
      expect(await platform.keyExists('k1'), isTrue);
    },
  );

  test(
    'maps native PlatformException codes to structured DyutiDBExceptions',
    () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            if (call.method == 'decrypt') {
              throw PlatformException(
                code: 'AUTHENTICATION_FAILED',
                message: 'Bad GCM tag',
              );
            }
            if (call.method == 'keyExists') {
              throw PlatformException(
                code: 'KEY_NOT_FOUND',
                message: 'Missing key',
              );
            }
            return null;
          });

      expect(
        () => platform.decrypt(
          keyAlias: 'a',
          nonce: Uint8List(12),
          ciphertext: Uint8List(4),
          tag: Uint8List(16),
          aad: Uint8List(0),
        ),
        throwsA(isA<AuthenticationException>()),
      );
      expect(
        () => platform.keyExists('a'),
        throwsA(isA<KeyNotFoundException>()),
      );
    },
  );
}
