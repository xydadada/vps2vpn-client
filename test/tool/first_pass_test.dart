import 'package:test/test.dart';

import '../../tool/src/first_pass.dart';

void main() {
  test('a passing rerun is still reported as an unclean first pass', () {
    final text = describeFirstPass(
      failedTests: 78,
      files: ['test/a_test.dart', 'test/b_test.dart'],
      rerunPassed: true,
    );
    expect(text.log, contains('FIRST PASS NOT CLEAN'));
    expect(text.log, contains('78 test(s)'));
    expect(text.log, contains('not a clean first pass'));
    expect(text.annotation, startsWith('::warning title=First test pass'));
    expect(text.annotation, isNot(contains('\n')));
    expect(text.summary, contains('- `test/b_test.dart`'));
  });

  test('strict comes from the flag or the environment', () {
    expect(strictFirstPass(['--strict', 'test'], {}), isTrue);
    expect(strictFirstPass(['test'], {'VPS_TEST_STRICT': '1'}), isTrue);
    expect(strictFirstPass(['test'], {}), isFalse);
  });
}
