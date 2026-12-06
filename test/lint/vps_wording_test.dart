import 'dart:io';

import 'package:test/test.dart';

import 'sources.dart';

/// Words `docs/wording.md` in xydadada/vps2vpn retired from what users read,
/// each with the word that replaced it.
const _retired = {
  '连不上': '无法连接',
  '没连上': '连接失败 or 未连接',
  '会员页': '会员中心',
  '这台电脑': '本机',
  '服务提供者': '管理员 or 服务商',
  '本软件': 'vps2vpn',
  '尚未导入订阅': '未导入订阅',
  '您': '你',
  "'Test speed'": "'Test latency'",
  "'Timeout'": "'Timed out'",
  'member page': 'member center',
};

final _literal = RegExp(r"'(?:[^'\\]|\\.)*'");

void main() {
  test('vps2vpn pages keep to the shared word list', () {
    final offenders = <String>[];
    for (final entity in listSources('lib/vps2vpn')) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var index = 0; index < lines.length; index++) {
        final line = lines[index];
        if (line.trimLeft().startsWith('//')) continue;
        for (final literal in _literal.allMatches(line)) {
          final text = literal[0]!;
          for (final MapEntry(key: word, value: use) in _retired.entries) {
            final quoted = word.startsWith("'");
            if (quoted ? text == word : text.contains(word)) {
              offenders.add('${entity.path}:${index + 1} — $word; use $use.');
            }
          }
        }
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
