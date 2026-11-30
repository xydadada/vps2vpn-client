import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' show join;

/// A Store (UWP) app that loopback exemption can apply to.
typedef LoopbackApp = ({String name, String familyName});

/// A package family name: `Name_publisherhash`, the hash 13 base-32 letters.
/// Only such a name is handed to the elevated CheckNetIsolation call.
final _familyName = RegExp(r'^[A-Za-z0-9.\-]{1,100}_[a-z0-9]{13}$');

bool isPackageFamilyName(String value) => _familyName.hasMatch(value);

/// The family names `CheckNetIsolation LoopbackExempt -s` lists, lower case.
Set<String> parseLoopbackExempt(String output) => {
  for (final line in const LineSplitter().convert(output))
    if (RegExp(r'^\s*Name:\s*(\S+)\s*$').firstMatch(line) case final match?)
      match.group(1)!.toLowerCase(),
};

/// The apps in `Get-AppxPackage | ConvertTo-Json` output, one per family
/// name, sorted by name. PowerShell writes a lone package as an object.
List<LoopbackApp> parseAppxPackages(String json) {
  final decoded = json.trim().isEmpty ? const [] : jsonDecode(json);
  final items = decoded is List ? decoded : [decoded];
  final apps = <String, LoopbackApp>{};
  for (final item in items) {
    if (item is! Map) continue;
    final family = item['PackageFamilyName'];
    final name = item['Name'];
    if (family is! String || !isPackageFamilyName(family)) continue;
    apps[family.toLowerCase()] = (
      name: name is String && name.isNotEmpty ? name : family,
      familyName: family,
    );
  }
  return apps.values.toList()
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
}

/// Arguments for Windows' own CheckNetIsolation.exe that add or remove the
/// loopback exemption of one app (#122: replaces a bundled third-party tool).
String loopbackArguments(String familyName, bool exempt) {
  if (!isPackageFamilyName(familyName)) {
    throw ArgumentError.value(familyName, 'familyName');
  }
  return 'LoopbackExempt ${exempt ? '-a' : '-d'} -n=$familyName';
}

/// What the page needs from Windows, so tests can stand in for it.
abstract interface class LoopbackSystem {
  Future<List<LoopbackApp>> apps();

  Future<Set<String>> exempt();

  /// Starts the elevated change; false if it could not be started.
  bool set(String familyName, bool exempt);
}

const _listApps =
    '[Console]::OutputEncoding = [Text.Encoding]::UTF8; '
    r'Get-AppxPackage | Where-Object { -not $_.IsFramework } | '
    'Select-Object Name, PackageFamilyName | ConvertTo-Json -Compress';

class WindowsLoopbackSystem implements LoopbackSystem {
  const WindowsLoopbackSystem();

  String get _system32 =>
      join(Platform.environment['SystemRoot'] ?? r'C:\Windows', 'System32');

  @override
  Future<List<LoopbackApp>> apps() async {
    final result = await Process.run(
      join(_system32, 'WindowsPowerShell', 'v1.0', 'powershell.exe'),
      ['-NoProfile', '-NonInteractive', '-Command', _listApps],
      stdoutEncoding: utf8,
    );
    if (result.exitCode != 0) {
      throw ProcessException('powershell.exe', const [], '${result.stderr}');
    }
    return parseAppxPackages('${result.stdout}');
  }

  @override
  Future<Set<String>> exempt() async {
    final result = await Process.run(
      join(_system32, 'CheckNetIsolation.exe'),
      const ['LoopbackExempt', '-s'],
    );
    return parseLoopbackExempt('${result.stdout}');
  }

  @override
  bool set(String familyName, bool exempt) =>
      windows?.runas(
        join(_system32, 'CheckNetIsolation.exe'),
        loopbackArguments(familyName, exempt),
        showWindow: false,
      ) ??
      false;
}

final loopbackSystemProvider = Provider<LoopbackSystem>(
  (_) => const WindowsLoopbackSystem(),
);

final loopbackAppsProvider =
    FutureProvider.autoDispose<({List<LoopbackApp> apps, Set<String> exempt})>((
      ref,
    ) async {
      final system = ref.watch(loopbackSystemProvider);
      final (apps, exempt) = await (system.apps(), system.exempt()).wait;
      return (apps: apps, exempt: exempt);
    });

/// Store apps with a check each: checked ones may reach the local proxy.
/// Each change asks for elevation once and goes through CheckNetIsolation.
class LoopbackView extends ConsumerStatefulWidget {
  const LoopbackView({super.key});

  @override
  ConsumerState<LoopbackView> createState() => _LoopbackViewState();
}

class _LoopbackViewState extends ConsumerState<LoopbackView> {
  /// Changes started here; the elevated call does not report back, so they
  /// stand until the page reads the system again.
  final _pending = <String, bool>{};

  void _toggle(LoopbackApp app, bool exempt) {
    final started = ref
        .read(loopbackSystemProvider)
        .set(app.familyName, exempt);
    if (!started) return;
    setState(() => _pending[app.familyName.toLowerCase()] = exempt);
  }

  @override
  Widget build(BuildContext context) {
    final appLocalizations = context.appLocalizations;
    final state = ref.watch(loopbackAppsProvider);
    final data = state.value;
    final apps = data?.apps ?? const <LoopbackApp>[];
    return Scaffold(
      title: appLocalizations.loopback,
      body: NullStatusSwitcher(
        isLoading: state.isLoading && data == null,
        isEmpty: !state.isLoading && apps.isEmpty,
        nullStatus: NullStatus(
          illustration: NullStatusIllustration.apps,
          label: appLocalizations.loopbackNoApps,
        ),
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16).copyWith(
            top: context.sectionsTopPadding,
            bottom: 16 + context.bottomInset,
          ),
          children: [
            generateSection(
              items: [
                for (final app in apps)
                  ListItem.checkbox(
                    title: Text(
                      app.name,
                      style: const TextStyle(overflow: TextOverflow.ellipsis),
                      maxLines: 1,
                    ),
                    subtitle: Text(
                      app.familyName,
                      style: const TextStyle(overflow: TextOverflow.ellipsis),
                      maxLines: 1,
                    ),
                    value:
                        _pending[app.familyName.toLowerCase()] ??
                        data!.exempt.contains(app.familyName.toLowerCase()),
                    onChanged: (value) => _toggle(app, value ?? false),
                  ),
              ],
              footer: appLocalizations.loopbackDesc,
            ),
          ],
        ),
      ),
    );
  }
}
