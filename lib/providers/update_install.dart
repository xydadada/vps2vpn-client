import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/plugins/app.dart';
import 'package:fl_clash/vps2vpn/auto_update.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class UpdateInstaller {
  const UpdateInstaller();

  bool get isAndroid => system.isAndroid;

  Future<bool> verify(String path) => vpsInstallerVerified(path);

  Future<int?> installPackage(String path) async => app?.installPackage(path);

  bool? runWindows(String path) =>
      windows?.runas(path, windowsUpdateArguments(pid));

  /// Keeps the installer from being replaced between its check and its
  /// launch. Null means it could not be held. Platforms without a native
  /// hold get a placeholder, since they launch nothing here.
  Object? hold(String path) {
    final host = windows;
    if (host == null) return const _NoHold();
    return host.holdForReading(path);
  }

  void release(Object held) {
    if (held is int) windows?.release(held);
  }
}

class _NoHold {
  const _NoHold();
}

final updateInstallerProvider = Provider<UpdateInstaller>(
  (ref) => const UpdateInstaller(),
);
