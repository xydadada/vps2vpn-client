import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _first = Profile(
  id: 1,
  url: 'https://panel.example/s/AbCdEf0123456789xyzQ',
  autoUpdateDuration: Duration(hours: 1),
);
const _second = Profile(
  id: 2,
  url: 'https://other.example/s/ZyXwVu9876543210abcD',
  autoUpdateDuration: Duration(hours: 1),
);

void main() {
  Future<AsyncValue<VpsMemberResult?>> seen(Profile current) async {
    final container = ProviderContainer(
      overrides: [
        currentProfileProvider.overrideWithValue(current),
        vpsMemberProvider.overrideWith(
          (ref) async => VpsMemberResult(
            member: const VpsMember(name: 'Ann', enabled: false),
            owner: (_first.id, _first.url),
          ),
        ),
      ],
    );
    addTearDown(container.dispose);
    final keep = container.listen(vpsMemberNowProvider, (_, _) {});
    addTearDown(keep.close);
    await container.read(vpsMemberProvider.future);
    return container.read(vpsMemberNowProvider);
  }

  test('the answer for the subscription in use is passed on', () async {
    expect((await seen(_first)).value?.member?.name, 'Ann');
  });

  test('another subscription\'s answer is not known yet, not borrowed', () async {
    final state = await seen(_second);
    expect(state.isLoading, isTrue);
    expect(state.value, isNull);
  });
}
