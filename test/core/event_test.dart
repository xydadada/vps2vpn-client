import 'package:fl_clash/core/event.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';

class _RecordingListener with CoreEventListener {
  _RecordingListener({this.onLoadedCallback});

  final void Function()? onLoadedCallback;
  final List<String> loaded = [];
  final List<String> dialerLoops = [];
  final List<Map<String, RequestTraffic>> requestTraffic = [];

  @override
  void onLoaded(String providerName) {
    loaded.add(providerName);
    onLoadedCallback?.call();
  }

  @override
  void onDialerLoop(String proxyName) {
    dialerLoops.add(proxyName);
  }

  @override
  void onRequestTraffic(Map<String, RequestTraffic> traffic) {
    requestTraffic.add(traffic);
  }
}

void main() {
  test('malformed event logs omit values from the rejected payload', () {
    final logs = <String>[];
    final previousDebugPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
    addTearDown(() => debugPrint = previousDebugPrint);

    final events = coreEventsFromData([
      {'type': 'REDACTED_PAYLOAD', 'data': 'REDACTED_DATA'},
      {'type': 'loaded', 'data': 'provider-a'},
    ]);

    expect(events, hasLength(1));
    expect(events.single.type, CoreEventType.loaded);
    expect(logs.single, contains('Unable to parse Core event: ArgumentError'));
    expect(logs.join(), isNot(contains('REDACTED')));
  });

  test(
    'listener error logs omit details and remaining listeners run',
    () async {
      final logs = <String>[];
      final previousDebugPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
      addTearDown(() => debugPrint = previousDebugPrint);
      final first = _RecordingListener(
        onLoadedCallback: () =>
            throw const FormatException('REDACTED_MESSAGE', 'REDACTED_SOURCE'),
      );
      final second = _RecordingListener();
      coreEventManager.addListener(first);
      coreEventManager.addListener(second);
      addTearDown(() {
        coreEventManager.removeListener(first);
        coreEventManager.removeListener(second);
      });

      coreEventManager.sendEvent(
        const CoreEvent(type: CoreEventType.loaded, data: 'provider-a'),
      );
      await pumpEventQueue();

      expect(second.loaded, ['provider-a']);
      expect(logs.single, contains('loaded: FormatException'));
      expect(logs.join(), isNot(contains('REDACTED')));
    },
  );

  test(
    'a listener may unregister itself while an event is dispatched',
    () async {
      late _RecordingListener first;
      final second = _RecordingListener();
      first = _RecordingListener(
        onLoadedCallback: () => coreEventManager.removeListener(first),
      );

      coreEventManager.addListener(first);
      coreEventManager.addListener(second);
      addTearDown(() {
        coreEventManager.removeListener(first);
        coreEventManager.removeListener(second);
      });

      coreEventManager.sendEvent(
        const CoreEvent(type: CoreEventType.loaded, data: 'provider-a'),
      );
      await pumpEventQueue();

      expect(first.loaded, ['provider-a']);
      expect(second.loaded, ['provider-a']);

      coreEventManager.sendEvent(
        const CoreEvent(type: CoreEventType.loaded, data: 'provider-b'),
      );
      await pumpEventQueue();

      expect(first.loaded, ['provider-a']);
      expect(second.loaded, ['provider-a', 'provider-b']);
    },
  );

  test('a dialer loop the core stopped reaches the listeners', () async {
    final listener = _RecordingListener();
    coreEventManager.addListener(listener);
    addTearDown(() => coreEventManager.removeListener(listener));

    coreEventsFromData({
      'type': 'dialerLoop',
      'data': 'Front',
    }).forEach(coreEventManager.sendEvent);
    await pumpEventQueue();

    expect(listener.dialerLoops, ['Front']);
  });

  test('the traffic of requests reaches the listeners by id', () async {
    final listener = _RecordingListener();
    coreEventManager.addListener(listener);
    addTearDown(() => coreEventManager.removeListener(listener));

    coreEventsFromData({
      'type': 'requestTraffic',
      'data': [
        {'id': 'a', 'upload': 460, 'download': 257835},
        {'id': 'b', 'upload': 0, 'download': 12},
      ],
    }).forEach(coreEventManager.sendEvent);
    await pumpEventQueue();

    expect(listener.requestTraffic, [
      {'a': (upload: 460, download: 257835), 'b': (upload: 0, download: 12)},
    ]);
  });

  test(
    'multiple listeners receive the same parsed payload once per event',
    () async {
      final first = _RecordingListener();
      final second = _RecordingListener();
      coreEventManager.addListener(first);
      coreEventManager.addListener(second);
      addTearDown(() {
        coreEventManager.removeListener(first);
        coreEventManager.removeListener(second);
      });

      coreEventsFromData({
        'type': 'requestTraffic',
        'data': [
          {'id': 'conn-1', 'upload': 128, 'download': 512},
        ],
      }).forEach(coreEventManager.sendEvent);
      await pumpEventQueue();

      expect(first.requestTraffic, hasLength(1));
      expect(second.requestTraffic, hasLength(1));
      expect(
        identical(first.requestTraffic.single, second.requestTraffic.single),
        isTrue,
      );
    },
  );
}
