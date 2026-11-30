import 'package:fl_clash/vps2vpn/crash_restart.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a Core that keeps dying is restarted only a few times', () {
    var elapsed = Duration.zero;
    final restarts = VpsCrashRestarts(elapsed: () => elapsed);
    for (var minute = 0; minute < 3; minute++) {
      elapsed = Duration(minutes: minute);
      expect(restarts.take(), isTrue, reason: 'crash at minute $minute');
    }
    expect(restarts.take(), isFalse);
    elapsed = const Duration(minutes: 4, seconds: 59);
    expect(restarts.take(), isFalse);
    // Once the first crash is five minutes old, one more restart fits.
    elapsed = const Duration(minutes: 5);
    expect(restarts.take(), isTrue);
    expect(restarts.take(), isFalse);
  });

  test('a regressing injected clock cannot release the restart budget', () {
    var elapsed = const Duration(hours: 1);
    final restarts = VpsCrashRestarts(elapsed: () => elapsed);
    for (var i = 0; i < 3; i++) {
      expect(restarts.take(), isTrue);
    }
    expect(restarts.take(), isFalse);
    elapsed = Duration.zero;
    expect(restarts.take(), isFalse);
    elapsed = const Duration(hours: 1, minutes: 4, seconds: 59);
    expect(restarts.take(), isFalse);
    elapsed = const Duration(hours: 1, minutes: 5);
    expect(restarts.take(), isTrue);
  });

  test('wall-clock corrections leave elapsed-time accounting unchanged', () {
    var elapsed = Duration.zero;
    var wallClock = DateTime.utc(2026, 1, 1);
    final restarts = VpsCrashRestarts(elapsed: () => elapsed);
    for (var i = 0; i < 3; i++) {
      expect(restarts.take(), isTrue);
    }
    for (final shift in [const Duration(days: 30), const Duration(days: -60)]) {
      wallClock = wallClock.add(shift);
      expect(restarts.take(), isFalse, reason: wallClock.toIso8601String());
    }
    elapsed = const Duration(minutes: 5);
    expect(restarts.take(), isTrue);
  });
}
