import 'dart:io';

import 'package:fl_clash/vps2vpn/takeover.dart';
import 'package:fl_clash/vps2vpn/win_reads.dart';
import 'package:flutter_test/flutter_test.dart';

final _skip = Platform.isWindows ? null : 'Windows only';

Future<String> _reg(List<String> args) async {
  final r = await Process.run(vpsSystemTool('reg'), ['query', ...args]);
  return '${r.stdout}';
}

void main() {
  test('off Windows nothing is read in-process', () {
    if (Platform.isWindows) return;
    expect(vpsListProcesses(), isNull);
    expect(vpsRegQuery('Software', const ['x']), isNull);
  });

  test(
    'the snapshot sees this process and its parent as tasklist does',
    () async {
      final all = vpsListProcesses()!;
      final me = all.firstWhere((p) => p.pid == pid);
      final r = await Process.run(vpsSystemTool('tasklist'), [
        '/FO',
        'CSV',
        '/NH',
        '/FI',
        'PID eq $pid',
      ]);
      final image = RegExp('"([^"]*)"').firstMatch('${r.stdout}')![1]!;
      expect(me.image, image.toLowerCase());
      expect(all.any((p) => p.pid == me.parent), isTrue);
    },
    skip: _skip,
  );

  test('registry reads match reg.exe', () async {
    const key =
        r'HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings';
    final inProcess = await readSystemProxy();
    final tool = parseInternetSettings(await _reg([key]));
    expect(inProcess?.enabled, tool.enabled);
    expect(inProcess?.server, tool.server);
    expect(inProcess?.pac, tool.pac);
    final connection = await readConnectionProxy();
    final connectionTool = parseConnectionSettings(
      await _reg(['$key\\Connections', '/v', 'DefaultConnectionSettings']),
    );
    expect(connection?.enabled, connectionTool?.enabled);
    expect(connection?.server, connectionTool?.server);
    expect(connection?.pac, connectionTool?.pac);
  }, skip: _skip);

  test('a missing value is left out, not an error', () {
    expect(
      vpsRegQuery(r'Software\Microsoft\Windows\CurrentVersion', const [
        'vps2vpn-no-such-value',
      ]),
      '',
    );
  }, skip: _skip);
}
