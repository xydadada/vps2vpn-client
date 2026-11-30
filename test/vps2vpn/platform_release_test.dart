import 'package:fl_clash/vps2vpn/panel.dart';
import 'package:fl_clash/vps2vpn/auto_update.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, Object?> _mixed({Object? versions}) => {
  'version': '1.0.9',
  'url': 'https://example.com/download',
  'notes': 'Notes for the global release',
  'files': {
    'windows': 'https://example.com/vps2vpn-1.0.9-windows-amd64-setup.exe',
    'android': 'https://example.com/vps2vpn-1.0.8-android-arm64-v8a.apk',
  },
  'versions': ?versions,
};

void main() {
  test(
    'orders actual platform versions and preserves source priority on ties',
    () {
      VpsClientRelease build(String version, String source) => VpsClientRelease(
        version: version,
        url: Uri.parse(
          'https://example.com/$source/vps2vpn-$version-android-arm64-v8a.apk',
        ),
      );
      final mirror = VpsClientRelease.fromJson(_mixed())!;
      final newer = build('1.0.10', 'primary');
      final same = build('1.0.8', 'primary');
      final choices = vpsPlatformReleases(
        [same, mirror, newer],
        current: '1.0.7',
        platform: 'android',
      );
      expect(choices.map((r) => r.version), ['1.0.10', '1.0.8', '1.0.8']);
      expect(choices[1].url, same.url);
      expect(
        vpsPlatformReleases([mirror], current: '1.0.8', platform: 'android'),
        isEmpty,
      );
    },
  );

  for (final versioned in [false, true]) {
    test('uses each platform build version, versions field: $versioned', () {
      final release = VpsClientRelease.fromJson(
        _mixed(
          versions: versioned ? {'windows': '1.0.9', 'android': '1.0.8'} : null,
        ),
      )!;
      final android = release.forPlatform('android')!;
      expect(android.version, '1.0.8');
      expect(android.newerThan('1.0.7'), isTrue);
      expect(android.newerThan('1.0.8'), isFalse);
      expect(android.newerThan('1.0.9'), isFalse);
      expect(android.notes, isNull);
      expect(android.installerFor('android')!.path, contains('1.0.8'));
      final windows = release.forPlatform('windows')!;
      expect(windows.version, '1.0.9');
      expect(windows.newerThan('1.0.8'), isTrue);
      expect(windows.notes, 'Notes for the global release');
      expect(release.version, '1.0.9');
    });
  }

  test(
    'rejects invalid or mismatched platform metadata without a page bypass',
    () {
      for (final version in ['1.0.9', 'invalid', 108, null]) {
        final release = VpsClientRelease.fromJson(
          _mixed(versions: {'android': version}),
        )!;
        expect(release.installerFor('android'), isNull);
        expect(release.forPlatform('android'), isNull);
        expect(release.forPlatform('windows')!.version, '1.0.9');
      }
    },
  );

  test('does not turn a wrong-platform file into a release page', () {
    final json = _mixed();
    json['url'] = 'https://example.com/vps2vpn-1.0.9-windows-amd64-setup.exe';
    final release = VpsClientRelease.fromJson(json)!;
    expect(release.forPlatform('linux'), isNull);
    expect(release.forPlatform('android')!.version, '1.0.8');
  });

  test('preserves legacy webpage releases without platform files', () {
    final release = VpsClientRelease.fromJson({
      'version': '1.0.9',
      'url': 'https://example.com/download',
      'unknown_future_field': [],
    })!;
    expect(release.forPlatform('android'), same(release));
    expect(
      release.pageFor('android'),
      Uri.parse('https://example.com/download'),
    );
  });

  test('legacy direct links use the version in the signed filename', () {
    final release = VpsClientRelease.fromJson({
      'version': '1.0.9',
      'url': 'https://example.com/vps2vpn-1.0.8-android-arm64-v8a.apk',
    })!;
    expect(release.forPlatform('android')!.version, '1.0.8');
    expect(release.forPlatform('windows'), isNull);
  });
}
