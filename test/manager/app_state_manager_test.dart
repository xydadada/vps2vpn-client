import 'package:fl_clash/manager/app_manager.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _TickProbe extends StatefulWidget {
  const _TickProbe({required this.onTick});

  final VoidCallback onTick;

  @override
  State<_TickProbe> createState() => _TickProbeState();
}

class _TickProbeState extends State<_TickProbe>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  )..addListener(widget.onTick);

  @override
  void initState() {
    super.initState();
    _controller.repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: TickerMode.valuesOf(context).enabled ? 10 : 5,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'AppStateManager pauses TickerMode on hidden and paused lifecycle states',
    (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );

      var ticks = 0;
      bool? tickerEnabled;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: AppStateManager(
              child: Builder(
                builder: (context) {
                  tickerEnabled = TickerMode.valuesOf(context).enabled;
                  return _TickProbe(onTick: () => ticks++);
                },
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(container.read(appVisibleProvider), isTrue);
      expect(tickerEnabled, isTrue);

      await tester.pump(const Duration(milliseconds: 50));
      expect(ticks, greaterThan(0));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(container.read(appVisibleProvider), isFalse);
      expect(tickerEnabled, isFalse);

      final ticksWhileHidden = ticks;
      await tester.pump(const Duration(milliseconds: 100));
      expect(ticks, ticksWhileHidden);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(container.read(appVisibleProvider), isFalse);
      expect(tickerEnabled, isFalse);

      await tester.pump(const Duration(milliseconds: 100));
      expect(ticks, ticksWhileHidden);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(container.read(appVisibleProvider), isTrue);
      expect(tickerEnabled, isTrue);

      await tester.pump(const Duration(milliseconds: 50));
      expect(ticks, greaterThan(ticksWhileHidden));
    },
  );
}
