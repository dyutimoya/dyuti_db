import 'package:dyuti_db/dyuti_db.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Native platform version & encrypted DB roundtrip', (
    WidgetTester tester,
  ) async {
    final version = await DyutiDbPlatform.instance.getPlatformVersion();
    expect(version?.isNotEmpty, true);

    final db = await DyutiDB.open(
      name: 'integration_test_db',
      encryption: EncryptionConfig.enabled(),
    );
    final users = db.collection('users');
    await users.insert({'name': 'Dyuti', 'role': 'admin'}, id: 'u_int_1');
    final fetched = await users.doc('u_int_1').get();
    expect(fetched?['name'], 'Dyuti');
    await db.close();
    await DyutiDB.deleteDatabase('integration_test_db');
  });
}
