// vps2vpn: a manual check (the diagnosis card, "Test all" on the sites card)
// belongs to the subscription, node and Core it started under. Switching any
// of them, even away and back, ends it: no more requests go out for it and
// its late answers are dropped (#178).

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/vps2vpn/home.dart' show vpsMainGroupProvider;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod/misc.dart' show ProviderListenable;

/// What a manual check is about. The subscription link is compared here
/// and never stored or sent anywhere.
typedef VpsProbeOwner = ({
  int? profileId,
  String? source,
  DateTime? content,
  bool on,
  String? node,
  CoreStatus core,
});

final vpsProbeOwnerProvider = Provider<VpsProbeOwner>((ref) {
  final profile = ref.watch(currentProfileProvider);
  final group = ref.watch(vpsMainGroupProvider);
  return (
    profileId: profile?.id,
    source: profile?.url,
    content: profile?.lastUpdateDate,
    on: ref.watch(isStartProvider) && !ref.watch(suspendProvider),
    node: group == null
        ? null
        : ref.watch(selectedProxyNameProvider(group.name)) ?? group.now,
    // A Core restart passes through a status other than connected.
    core: ref.watch(coreStatusProvider),
  );
});

/// Counts every change of [vpsProbeOwnerProvider], so A → B → A is a new
/// session although the owner looks the same again.
class VpsProbeSession extends Notifier<int> {
  @override
  int build() {
    ref.listen(vpsProbeOwnerProvider, (_, _) => state++);
    return 0;
  }
}

final vpsProbeSessionProvider = NotifierProvider<VpsProbeSession, int>(
  VpsProbeSession.new,
);

typedef VpsProbeTicket = ({int session, VpsProbeOwner owner});

/// `ref.read` of a widget, a provider or a container.
typedef VpsRead = T Function<T>(ProviderListenable<T> provider);

VpsProbeTicket vpsProbeTicket(VpsRead read) {
  // Reading the owner first brings the session count up to date.
  final owner = read(vpsProbeOwnerProvider);
  return (session: read(vpsProbeSessionProvider), owner: owner);
}

/// Whether nothing [ticket] depends on has changed since it was taken.
bool vpsProbeStill(VpsRead read, VpsProbeTicket ticket) {
  final owner = read(vpsProbeOwnerProvider);
  return owner == ticket.owner &&
      read(vpsProbeSessionProvider) == ticket.session;
}
