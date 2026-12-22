import 'package:fl_clash/vps2vpn/exit_check.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

void main() {
  testWidgets('findings are headed by what they are about', (tester) async {
    await tester.pumpWidget(
      TestApp(
        includeNavigatorKey: false,
        locale: const Locale('zh'),
        child: SingleChildScrollView(
          child: VpsFindingCard(
            settled: true,
            copyText: () => '',
            rows: const [
              VpsFinding(
                'Claude 能否打开',
                '可用',
                VpsFindingLevel.good,
                about: VpsFindingAbout.service,
              ),
              VpsFinding('出口地区', '日本', VpsFindingLevel.good),
              VpsFinding('DNS', '日本', VpsFindingLevel.good),
              VpsFinding(
                '系统时区',
                'UTC+9',
                VpsFindingLevel.good,
                about: VpsFindingAbout.device,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    double y(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(find.text('出口'), findsOneWidget);
    expect(find.text('本机'), findsOneWidget);
    expect(y('Claude 能否打开'), lessThan(y('出口')));
    expect(y('出口'), lessThan(y('出口地区')));
    expect(y('DNS'), lessThan(y('本机')));
    expect(y('本机'), lessThan(y('系统时区')));
  });
}
