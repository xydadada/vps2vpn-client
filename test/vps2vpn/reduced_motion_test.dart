import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

Widget _app({required bool still}) => TestApp(
  includeNavigatorKey: false,
  child: MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: const VpsEnter(index: 3, child: SizedBox(width: 10, height: 10)),
  ),
);

double _opacity(WidgetTester tester) => tester
    .widget<Opacity>(
      find.descendant(
        of: find.byType(VpsEnter),
        matching: find.byType(Opacity),
      ),
    )
    .opacity;

void main() {
  testWidgets('a page block fades in when motion is allowed', (tester) async {
    await tester.pumpWidget(_app(still: false));
    await tester.pump(const Duration(milliseconds: 50));
    expect(_opacity(tester), lessThan(1));
    await tester.pumpAndSettle();
    expect(_opacity(tester), 1);
  });

  testWidgets('reduced motion shows a page block at once', (tester) async {
    await tester.pumpWidget(_app(still: true));
    await tester.pump();
    expect(_opacity(tester), 1);
  });
}
