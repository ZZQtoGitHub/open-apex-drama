import 'package:apexduanju/services/update_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('共存构建禁用上游正式包更新入口', () async {
    const coexist = bool.fromEnvironment('APEX_COEXIST');
    expect(UpdateService.isSupported, !coexist);
    if (coexist) {
      expect(
        await UpdateService.check('0.0.0', useCache: false),
        isNull,
      );
    }
  });
}
