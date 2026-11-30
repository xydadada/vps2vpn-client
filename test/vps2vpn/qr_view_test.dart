import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:fl_clash/vps2vpn/qr_view.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

void main() {
  for (final ratio in [1.0, 1.25, 1.5, 2.0, 3.0]) {
    for (final offset in [0.0, 0.3]) {
      testWidgets('binary QR raster at DPR $ratio, origin $offset', (
        tester,
      ) async {
        tester.view.devicePixelRatio = ratio;
        tester.view.physicalSize = ui.Size(900 * ratio, 900 * ratio);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        final payloads = [
          'https://example.com/s/REDACTED',
          'https://example.com/s/${'a' * 1400}',
        ];
        final records = <Map<String, Object>>[];
        for (final (i, data) in payloads.indexed) {
          final key = GlobalKey();
          await tester.pumpWidget(
            TestApp(
              includeNavigatorKey: false,
              locale: const Locale('en'),
              child: Center(
                child: RepaintBoundary(
                  key: key,
                  child: ColoredBox(
                    color: const Color(0xFFFFFFFF),
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        offset,
                        offset,
                        1 - offset,
                        1 - offset,
                      ),
                      child: VpsQrCode(data),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
          expect(tester.takeException(), isNull);
          final boundary =
              key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
          final image = (await tester.runAsync(
            () => boundary.toImage(pixelRatio: ratio),
          ))!;
          final bytes = (await tester.runAsync(
            () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
          ))!;
          final pixels = bytes.buffer.asUint8List();
          var badPixel = false;
          var left = image.width, top = image.height, right = -1, bottom = -1;
          for (var y = 0; y < image.height; y++) {
            for (var x = 0; x < image.width; x++) {
              final at = (y * image.width + x) * 4;
              if ((pixels[at + 3] == 255 &&
                      pixels[at] != 0 &&
                      pixels[at] != 255) ||
                  (pixels[at + 3] < 255 && pixels[at] != pixels[at + 3]) ||
                  pixels[at + 1] != pixels[at] ||
                  pixels[at + 2] != pixels[at]) {
                badPixel = true;
              }
              if (pixels[at] == 0 && pixels[at + 3] == 255) {
                if (x < left) left = x;
                if (x > right) right = x;
                if (y < top) top = y;
                if (y > bottom) bottom = y;
              }
            }
          }
          expect(badPixel, isFalse, reason: 'QR raster must be binary');
          expect(right, greaterThan(left));
          var run = 0;
          while (pixels[(top * image.width + left + run) * 4] == 0) {
            run++;
          }
          expect(
            run % 7,
            0,
            reason: 'finder modules must have an integer physical pitch',
          );
          final module = run ~/ 7;
          expect(module, greaterThanOrEqualTo(2));
          for (final gap in [
            left,
            top,
            image.width - right - 1,
            image.height - bottom - 1,
          ]) {
            expect(gap, greaterThanOrEqualTo(4 * module));
          }
          const directory = String.fromEnvironment('VPS_QR_ARTIFACT_DIR');
          if (directory.isNotEmpty) {
            final name = 'qr_${ratio}_${offset}_$i.png';
            await tester.runAsync(() async {
              final png = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              await Directory(directory).create(recursive: true);
              await File(
                '$directory/$name',
              ).writeAsBytes(png!.buffer.asUint8List());
            });
            records.add({
              'file': name,
              'payload': data,
              'modulePixels': module,
            });
          }
          image.dispose();
        }
        const directory = String.fromEnvironment('VPS_QR_ARTIFACT_DIR');
        if (directory.isNotEmpty) {
          await tester.runAsync(
            () => File(
              '$directory/qr_${ratio}_$offset.json',
            ).writeAsString(jsonEncode(records)),
          );
        }
      });
    }
  }

  testWidgets(
    'narrow layout offers copying without drawing an undersized code',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        const TestApp(
          includeNavigatorKey: false,
          locale: Locale('en'),
          child: Center(
            child: SizedBox(
              width: 30,
              child: VpsQrCode('https://example.com/s/REDACTED'),
            ),
          ),
        ),
      );
      expect(find.textContaining('Not enough room'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a link too long for a QR code says so instead of failing', (
    tester,
  ) async {
    await tester.pumpWidget(
      TestApp(
        includeNavigatorKey: false,
        locale: const Locale('en'),
        child: VpsQrCode('https://sub.example.com/${'x' * 5000}'),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.textContaining('too long for a QR code'), findsOneWidget);
  });

  testWidgets('an ordinary link draws a code', (tester) async {
    await tester.pumpWidget(
      const TestApp(
        includeNavigatorKey: false,
        locale: Locale('en'),
        child: VpsQrCode('https://sub.example.com/s/abc'),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.textContaining('too long'), findsNothing);
  });
}
