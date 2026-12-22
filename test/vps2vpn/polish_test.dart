import 'package:fl_clash/common/service_probe.dart';
import 'package:fl_clash/providers/routed_probe.dart';
import 'package:fl_clash/vps2vpn/home.dart';
import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

Future<VpsPalette> _pump(
  WidgetTester tester,
  Widget Function(BuildContext) build,
) async {
  late VpsPalette palette;
  await tester.pumpWidget(
    TestApp(
      includeNavigatorKey: false,
      child: Center(
        child: SizedBox(
          width: 300,
          child: Builder(
            builder: (context) {
              palette = VpsPalette.of(context);
              return build(context);
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return palette;
}

Color? _barColor(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(
      of: find.byType(FractionallySizedBox),
      matching: find.byType(DecoratedBox),
    ),
  );
  return (box.decoration as ShapeDecoration).color;
}

void main() {
  testWidgets('a usage bar warns as the plan runs out', (tester) async {
    var p = await _pump(tester, (_) => const VpsBar(value: 0.5));
    expect(_barColor(tester), p.accent);
    p = await _pump(tester, (_) => const VpsBar(value: 0.8));
    expect(_barColor(tester), p.warn);
    p = await _pump(tester, (_) => const VpsBar(value: 0.95));
    expect(_barColor(tester), p.bad);
    p = await _pump(tester, (_) => VpsBar(value: 0.95, color: p.good));
    expect(_barColor(tester), p.good);
  });

  testWidgets('a usage bar stays inside its track', (tester) async {
    await _pump(tester, (_) => const VpsBar(value: 3));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(FractionallySizedBox)).width, 300);
  });

  testWidgets('a usage bar fills from the start of a full-width track', (
    tester,
  ) async {
    await _pump(
      tester,
      (_) => const Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [VpsBar(value: 0.4)],
      ),
    );
    final bar = tester.getRect(find.byType(VpsBar));
    final fill = tester.getRect(
      find.descendant(
        of: find.byType(FractionallySizedBox),
        matching: find.byType(DecoratedBox),
      ),
    );
    expect(bar.width, 300);
    expect(fill.left, bar.left);
    expect(fill.width, closeTo(120, 0.01));
  });

  testWidgets('a service chip spells out anything but a plain pass', (
    tester,
  ) async {
    final target = ServiceTarget.values.first;
    Future<void> show(ProbeEntry<ServiceCheck> entry) =>
        _pump(tester, (context) => serviceChip(context, target, entry));

    await show(
      const ProbeEntry(
        phase: ProbePhase.fresh,
        value: ServiceCheck(ServiceProbeStatus.available),
      ),
    );
    expect(find.text(target.label), findsOneWidget);

    await show(
      const ProbeEntry(
        phase: ProbePhase.fresh,
        value: ServiceCheck(ServiceProbeStatus.timeout),
      ),
    );
    expect(find.textContaining('${target.label} · '), findsOneWidget);

    await show(const ProbeEntry(phase: ProbePhase.failed));
    expect(find.textContaining('${target.label} · '), findsOneWidget);
  });

  testWidgets('a button answers the mouse only while it can be pressed', (
    tester,
  ) async {
    Color? fill() =>
        (tester
                    .widget<AnimatedContainer>(
                      find.descendant(
                        of: find.byType(VpsButton),
                        matching: find.byType(AnimatedContainer),
                      ),
                    )
                    .decoration!
                as ShapeDecoration)
            .color;

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (final VoidCallback? onTap in [() {}, null]) {
      await mouse.moveTo(Offset.zero);
      await _pump(tester, (_) => VpsButton(label: 'Go', onTap: onTap));
      final rest = fill();
      await mouse.moveTo(tester.getCenter(find.text('Go')));
      await tester.pumpAndSettle();
      expect(fill(), onTap == null ? rest : isNot(rest));
    }
  });
}
