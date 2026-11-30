import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

/// #122: the elevated third-party utility is exactly the one documented in
/// windows/EnableLoopback.md.
void main() {
  const pinned =
      '0ccf6f4b2f6e89ddb50b3075fd6b604ef7c0d6b13ce377781d898dcd8f9c91d7';

  test('EnableLoopback.exe matches its documented hash', () {
    final bytes = File('windows/EnableLoopback.exe').readAsBytesSync();
    expect(sha256.convert(bytes).toString(), pinned);
  });

  test('the hash is in the notice and the provenance page', () {
    for (final path in [
      'windows/legal/NOTICE.txt',
      'windows/EnableLoopback.md',
    ]) {
      expect(File(path).readAsStringSync(), contains(pinned), reason: path);
    }
  });
}
