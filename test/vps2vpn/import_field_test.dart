import 'package:fl_clash/vps2vpn/clipboard_import.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

const _link = 'https://panel.example.com/s/AbCdEf0123456789xyzQ';

void main() {
  testWidgets('a replace that throws frees the button and keeps the link', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: TestApp(
          includeNavigatorKey: false,
          locale: const Locale('en'),
          child: VpsImportField(
            replace: (link) async {
              calls++;
              throw StateError('failed for $link');
            },
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(EditableText), _link);
    await tester.tap(find.text('Replace'));
    await tester.pump();
    await tester.pump();

    expect(calls, 1);
    expect(find.text('Replace'), findsOneWidget);
    expect(find.text('Replacing…'), findsNothing);
    expect(find.textContaining('Not imported'), findsOneWidget);
    expect(find.textContaining('AbCdEf0123456789xyzQ'), findsOneWidget);
    expect(find.textContaining('failed for'), findsNothing);

    await tester.tap(find.text('Replace'));
    await tester.pump();
    await tester.pump();
    expect(calls, 2);
  });
}
