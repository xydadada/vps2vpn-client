import 'dart:io';

import 'package:test/test.dart';

import 'sources.dart';

/// Implicit animations in simple mode. Flutter does not shorten them when
/// the system asks for less motion, so each passes its duration through
/// `vpsTime`, which makes it zero then.
final _implicit = RegExp(
  r'\b(Animated(Switcher|Container|Opacity|Size|Align|Padding|'
  r'DefaultTextStyle|Scale|Slide|Rotation|Positioned|CrossFade)|'
  r'TweenAnimationBuilder)\b(<[^>]*>)?\(',
);
final _duration = RegExp(r'\b(reverseD|d)uration:\s*(.*)');

void main() {
  test('simple-mode implicit animations honour reduced motion', () {
    final offenders = <String>[];

    for (final entity in listSources('lib/vps2vpn')) {
      if (entity is! File || !entity.path.endsWith('.dart')) continue;
      final lines = entity.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (!_implicit.hasMatch(lines[i])) continue;
        // The widget's own arguments: this line and the next few.
        for (var j = i; j < lines.length && j < i + 4; j++) {
          final m = _duration.firstMatch(lines[j]);
          if (m != null && !m.group(2)!.startsWith('vpsTime(')) {
            offenders.add(
              '${entity.path}:${j + 1} — wrap the duration in '
              'vpsTime(context, …) so reduced motion skips it.',
            );
          }
        }
      }
    }

    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
