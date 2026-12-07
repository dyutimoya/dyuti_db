import 'package:dyuti_db/dyuti_db.dart';
import 'package:dyuti_db/dyuti_db_method_channel.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DyutiDbPlatform defaults to MethodChannelDyutiDb', () {
    expect(DyutiDbPlatform.instance, isA<MethodChannelDyutiDb>());
  });

  test('PlatformCipherProvider constructs cleanly', () {
    const provider = PlatformCipherProvider();
    expect(provider, isA<CipherProvider>());
  });
}
