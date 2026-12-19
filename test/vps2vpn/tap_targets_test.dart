import 'dart:ui' show Tristate;

import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

Future<void> _show(WidgetTester tester, Widget child) async {
  await tester.pumpWidget(
    TestApp(
      includeNavigatorKey: false,
      child: Center(child: SizedBox(width: 340, child: child)),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('one switch action for the entire row, except its help button', (
    tester,
  ) async {
    final changes = <bool>[];
    await _show(
      tester,
      StatefulBuilder(
        builder: (context, setState) => VpsRow(
          icon: VpsIcon.shield,
          title: 'Compatibility',
          subtitle: 'When local devices stop working',
          info: 'More details',
          trailing: VpsSwitch(
            value: changes.lastOrNull ?? false,
            onChanged: (v) => setState(() => changes.add(v)),
          ),
        ),
      ),
    );
    final row = tester.getRect(find.byType(VpsRow));
    await tester.tap(find.text('Compatibility'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('When local devices stop working'));
    await tester.pumpAndSettle();
    await tester.tapAt(row.topLeft + const Offset(2, 3));
    await tester.pumpAndSettle();
    await tester.tapAt(row.centerRight - const Offset(15, 0));
    await tester.pumpAndSettle();
    expect(changes, [true, false, true, false]);
    await tester.tap(find.byType(VpsInfoTip));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('More details'), findsOneWidget);
    expect(changes, hasLength(4));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(changes, [true, false, true, false, true, false]);
    expect(find.byType(VpsPressable), findsOneWidget);
    final node = tester.getSemantics(find.byType(MergeSemantics));
    expect(node.label, contains('Compatibility'));
    expect(node.flagsCollection.isToggled, Tristate.isFalse);
  });

  testWidgets('scrolling from a switch row does not change it', (tester) async {
    var changes = 0;
    await _show(
      tester,
      SizedBox(
        height: 180,
        child: ListView(
          children: [
            VpsRow(
              icon: VpsIcon.gear,
              title: 'Setting',
              trailing: VpsSwitch(value: false, onChanged: (_) => changes++),
            ),
            const SizedBox(height: 500),
          ],
        ),
      ),
    );
    await tester.drag(find.text('Setting'), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
      greaterThan(0),
    );
    expect(changes, 0);
  });

  testWidgets('a busy action cannot select its enclosing card', (tester) async {
    var selections = 0;
    await _show(
      tester,
      VpsPressable(
        onTap: () => selections++,
        child: const Row(
          children: [
            Expanded(child: Text('Select')),
            VpsPressable(
              onTap: null,
              child: SizedBox(
                width: 52,
                height: 40,
                child: Center(child: Text('Busy')),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.text('Busy'));
    expect(selections, 0);
    await tester.tap(find.text('Select'));
    expect(selections, 1);
  });

  testWidgets('the entire segmented track accepts taps including its rim', (
    tester,
  ) async {
    final taps = <String>[];
    await _show(
      tester,
      VpsSegmented<String>(
        items: const ['A', 'B', 'C'],
        value: 'B',
        labelOf: (v) => v,
        onChanged: taps.add,
      ),
    );
    final box = tester.getRect(find.byType(VpsSegmented<String>));
    for (final point in [
      box.centerLeft + const Offset(1, 0),
      box.topCenter + const Offset(0, 1),
      box.bottomRight - const Offset(20, 1),
      box.centerRight - const Offset(1, 0),
    ]) {
      await tester.tapAt(point);
    }
    expect(taps, ['A', 'B', 'C', 'C']);
  });
}
