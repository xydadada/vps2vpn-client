import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/vps2vpn/node_status.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/stale_refresh.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

const _a = Profile(
  id: 1,
  type: ProfileType.url,
  url: 'https://example.com/s/REDACTED_REDACTED_REDACTED',
  autoUpdateDuration: Duration.zero,
);
const _b = Profile(
  id: 2,
  type: ProfileType.url,
  url: 'https://example.com/third-party/REDACTED',
  autoUpdateDuration: Duration.zero,
);
const _down = VpsNodeStatus(
  group: 'Example',
  names: ['Example Reality'],
  state: VpsNodeState.maintenance,
);
const _member = VpsMemberResult(
  member: VpsMember(name: 'Example', enabled: true, nodes: [_down]),
);

class _Setups extends SetupAction {
  int calls = 0;
  @override
  void build() {}
  @override
  void applyProfileDebounce({bool silence = false, bool force = false}) {
    calls++;
  }
}

class _Transport extends HttpOverrides {
  final requests = <Completer<HttpClientResponse>>[];
  int closes = 0;
  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(this);
}

class _Client implements HttpClient {
  _Client(this.transport);
  final _Transport transport;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    final response = Completer<HttpClientResponse>();
    transport.requests.add(response);
    return _Request(response.future);
  }

  @override
  void close({bool force = false}) => transport.closes++;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Headers implements HttpHeaders {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.response);
  final Future<HttpClientResponse> response;
  @override
  final HttpHeaders headers = _Headers();
  @override
  Future<HttpClientResponse> close() => response;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(String body) : stream = Stream.value(utf8.encode(body));
  final Stream<List<int>> stream;
  @override
  int get statusCode => 200;
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _container() {
  final c = ProviderContainer(
    overrides: [
      profilesProvider.overrideWith(() => TestProfiles([_a, _b])),
      currentProfileIdProvider.overrideWithBuild((_, _) => 1),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

Future<void> _flush(WidgetTester tester) async {
  // Complete the response microtask, then the provider's next-frame refresh.
  await tester.pump(Duration.zero);
  await tester.pump(Duration.zero);
}

void main() {
  testWidgets('the real member provider rejects a response from before ABA', (
    tester,
  ) async {
    final transport = _Transport();
    final previous = HttpOverrides.current;
    HttpOverrides.global = transport;
    addTearDown(() => HttpOverrides.global = previous);
    final c = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([_a, _b])),
        currentProfileIdProvider.overrideWithBuild((_, _) => 1),
        isStartProvider.overrideWithValue(false),
        vpsNodeStatusSyncProvider.overrideWith(vpsSynchronizeNodeStatus),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(vpsNodeStatusSyncProvider, (_, _) {});
    addTearDown(sub.close);
    await _flush(tester);
    expect(transport.requests, hasLength(1));
    c.read(currentProfileIdProvider.notifier).value = 2;
    c.read(currentProfileIdProvider.notifier).value = 1;
    await _flush(tester);
    expect(transport.requests, hasLength(2));
    transport.requests[1].complete(
      _Response(
        '{"name":"Current","enabled":true,"features":{"node_status":true},"nodes":[]}',
      ),
    );
    await _flush(tester);
    expect(c.read(vpsMemberProvider).value?.member?.name, 'Current');
    transport.requests[0].complete(
      _Response(
        '{"name":"Old","enabled":true,"features":{"node_status":true},'
        '"nodes":[{"names":["Example Reality"],"state":"maintenance"}]}',
      ),
    );
    await _flush(tester);
    expect(c.read(vpsMemberProvider).value?.member?.name, 'Current');
    expect(c.read(vpsNodeStatusProvider), isEmpty);
    expect(c.read(coreOptionsProvider).downLines, isNull);
    expect(transport.closes, greaterThanOrEqualTo(1));
  });

  testWidgets('maintenance notices and reapply are scoped and deduplicated', (
    tester,
  ) async {
    final setup = _Setups();
    final c = ProviderContainer(
      overrides: [
        profilesProvider.overrideWith(() => TestProfiles([_a, _b])),
        currentProfileIdProvider.overrideWithBuild((_, _) => 1),
        isStartProvider.overrideWithValue(true),
        setupActionProvider.overrideWith(() => setup),
        groupsProvider.overrideWithBuild(
          (_, _) => const [
            Group(
              type: GroupType.Selector,
              name: 'Proxy',
              hidden: false,
              now: 'Example Reality',
              all: [Proxy(name: 'Example Reality', type: 'vless')],
            ),
          ],
        ),
        vpsMemberProvider.overrideWith((ref) async {
          ref.watch(vpsNodeStatusOwnerProvider);
          return _member;
        }),
        vpsNodeStatusSyncProvider.overrideWith(vpsSynchronizeNodeStatus),
      ],
    );
    addTearDown(c.dispose);
    globalState.container = c;
    final messages = <String>[];
    final previousPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      if (message?.startsWith('[APP] banner: ') ?? false) {
        messages.add(message!);
      }
    };
    addTearDown(() => debugPrint = previousPrint);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const TestApp(locale: Locale('en'), child: SizedBox()),
      ),
    );
    final sub = c.listen(vpsNodeStatusSyncProvider, (_, _) {});
    addTearDown(sub.close);
    await _flush(tester);
    expect(setup.calls, 1);
    expect(messages, hasLength(1));
    c.invalidate(vpsMemberProvider);
    await _flush(tester);
    expect(setup.calls, 1);
    expect(messages, hasLength(1));
    c.read(currentProfileIdProvider.notifier).value = 2;
    await _flush(tester);
    expect(setup.calls, 2);
    expect(messages, hasLength(2));
    expect(tester.takeException(), isNull);
  });
  test(
    'switching sources clears state before UI and CoreOptions can read it',
    () {
      final c = _container();
      final owner = c.read(vpsNodeStatusOwnerProvider);
      final statuses = c.read(vpsNodeStatusProvider.notifier);
      expect(statuses.set([_down], owner: owner), isTrue);
      expect(c.read(coreOptionsProvider).downLines, ['Example Reality']);
      expect(c.read(vpsNodeStatusIndexProvider)['Example Reality'], _down);
      c.read(currentProfileIdProvider.notifier).value = 2;
      expect(c.read(vpsNodeStatusProvider), isEmpty);
      expect(c.read(vpsNodeStatusIndexProvider), isEmpty);
      expect(c.read(coreOptionsProvider).downLines, isNull);
      expect(statuses.set([_down], owner: owner), isFalse);
      expect(c.read(vpsNodeStatusProvider), isEmpty);
    },
  );

  test('ABA and same-ID URL replacement invalidate captured owners', () {
    final c = _container();
    final original = c.read(vpsNodeStatusOwnerProvider);
    final statuses = c.read(vpsNodeStatusProvider.notifier);
    statuses.set([_down], owner: original);
    c.read(currentProfileIdProvider.notifier).value = 2;
    c.read(currentProfileIdProvider.notifier).value = 1;
    expect(statuses.set([_down], owner: original), isFalse);
    final fresh = c.read(vpsNodeStatusOwnerProvider);
    statuses.set([_down], owner: fresh);
    final profiles = c.read(profilesProvider.notifier) as TestProfiles;
    profiles.replace([
      _a.copyWith(label: 'Renamed', lastUpdateDate: DateTime(2026)),
      _b,
    ]);
    expect(c.read(vpsNodeStatusOwnerProvider), same(fresh));
    expect(c.read(vpsNodeStatusProvider), [_down]);
    profiles.replace([_a.copyWith(url: '${_a.url}_NEW'), _b]);
    expect(c.read(vpsNodeStatusProvider), isEmpty);
    expect(statuses.set([_down], owner: fresh), isFalse);
    final replaced = c.read(vpsNodeStatusOwnerProvider);
    profiles.replace([_b]);
    profiles.replace([_a.copyWith(url: '${_a.url}_NEW'), _b]);
    expect(statuses.set([_down], owner: replaced), isFalse);
  });

  test(
    'all consumers share one immutable index and preserve last-name precedence',
    () {
      final c = _container();
      final owner = c.read(vpsNodeStatusOwnerProvider);
      final statuses = c.read(vpsNodeStatusProvider.notifier);
      const crowded = VpsNodeStatus(
        group: 'Second',
        names: ['Example Reality'],
        state: VpsNodeState.congested,
      );
      statuses.set([_down, crowded], owner: owner);
      final index = c.read(vpsNodeStatusIndexProvider);
      for (var i = 0; i < 1000; i++) {
        expect(c.read(vpsNodeStatusIndexProvider), same(index));
      }
      expect(index['Example Reality'], crowded);
      expect(() => index.clear(), throwsUnsupportedError);
      expect(statuses.set([_down, crowded], owner: owner), isFalse);
      expect(c.read(vpsNodeStatusIndexProvider), same(index));
    },
  );

  testWidgets(
    'same-owner loading and failure retain status; explicit empty response clears it',
    (tester) async {
      var response = Future<VpsMemberResult?>.value(_member);
      final c = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([_a])),
          currentProfileIdProvider.overrideWithBuild((_, _) => 1),
          isStartProvider.overrideWithValue(false),
          vpsMemberProvider.overrideWith((ref) => response),
          vpsNodeStatusSyncProvider.overrideWith(vpsSynchronizeNodeStatus),
        ],
      );
      addTearDown(c.dispose);
      final sub = c.listen(vpsNodeStatusSyncProvider, (_, _) {});
      addTearDown(sub.close);
      await _flush(tester);
      expect(c.read(vpsNodeStatusProvider), [_down]);
      final wait = Completer<VpsMemberResult?>();
      response = wait.future;
      c.invalidate(vpsMemberProvider);
      await _flush(tester);
      expect(c.read(vpsMemberProvider).isLoading, isTrue);
      expect(c.read(vpsNodeStatusProvider), [_down]);
      wait.complete(
        const VpsMemberResult(problem: VpsPanelProblem.unreachable),
      );
      await _flush(tester);
      expect(c.read(vpsNodeStatusProvider), [_down]);
      response = Future.value(
        const VpsMemberResult(
          member: VpsMember(name: 'Example', enabled: true),
        ),
      );
      c.invalidate(vpsMemberProvider);
      await _flush(tester);
      expect(c.read(vpsNodeStatusProvider), isEmpty);
    },
  );

  testWidgets(
    'a queued panel update cannot reappear after switching to a third party',
    (tester) async {
      final response = Completer<VpsMemberResult?>();
      final c = ProviderContainer(
        overrides: [
          profilesProvider.overrideWith(() => TestProfiles([_a, _b])),
          currentProfileIdProvider.overrideWithBuild((_, _) => 1),
          isStartProvider.overrideWithValue(false),
          vpsMemberProvider.overrideWith((ref) {
            ref.watch(vpsNodeStatusOwnerProvider);
            return ref.read(currentProfileIdProvider) == 1
                ? response.future
                : Future.value(null);
          }),
          vpsNodeStatusSyncProvider.overrideWith(vpsSynchronizeNodeStatus),
        ],
      );
      addTearDown(c.dispose);
      final sub = c.listen(vpsMemberProvider, (_, next) {
        if (!next.isLoading && next.value?.member != null) {
          c.read(vpsNodeStatusSyncProvider);
          c.read(currentProfileIdProvider.notifier).value = 2;
        }
      });
      addTearDown(sub.close);
      response.complete(_member);
      await _flush(tester);
      expect(c.read(currentProfileIdProvider), 2);
      expect(c.read(vpsNodeStatusProvider), isEmpty);
      expect(c.read(coreOptionsProvider).downLines, isNull);
    },
  );
}
