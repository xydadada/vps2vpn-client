// A subscription link as a QR code, for a phone to scan.

import 'dart:math' as math;

import 'package:fl_clash/vps2vpn/kit.dart';
import 'package:flutter/widgets.dart';
import 'package:qr/qr.dart';

/// Dark modules on white with a quiet zone, whatever the theme: scanners
/// read dark-on-light.
class VpsQrCode extends StatelessWidget {
  const VpsQrCode(this.data, {super.key, this.size = 200});

  final String data;
  final double size;

  @override
  Widget build(BuildContext context) {
    final QrImage image;
    try {
      image = QrImage(
        QrCode(
          payload: QrPayload.fromString(data),
          errorCorrectLevel: QrErrorCorrectLevel.low,
        ),
      );
    } catch (_) {
      final p = VpsPalette.of(context);
      return Text(
        tr(
          context,
          '链接太长，放不进二维码：请直接复制链接',
          'The link is too long for a QR code; copy the link instead',
        ),
        style: vpsText(p, size: 13, color: p.soft),
      );
    }
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final count = image.moduleCount + 8;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wanted = math.max(size, count * 2 / ratio);
        final side = math.min(
          wanted,
          math.min(constraints.maxWidth, constraints.maxHeight),
        );
        if ((side * ratio).floor() ~/ count < 2) {
          final p = VpsPalette.of(context);
          return Text(
            tr(
              context,
              '二维码显示空间不足，请放大窗口或直接复制链接',
              'Not enough room to display this code; enlarge the window or copy the link',
            ),
            style: vpsText(p, size: 13, color: p.soft),
          );
        }
        return SizedBox.square(
          dimension: side,
          child: CustomPaint(painter: _QrPainter(image, ratio)),
        );
      },
    );
  }
}

class _QrPainter extends CustomPainter {
  _QrPainter(this.image, this.pixelRatio);

  final QrImage image;
  final double pixelRatio;

  @override
  void paint(Canvas canvas, Size size) {
    const quiet = 4;
    final count = image.moduleCount + quiet * 2;
    final modulePixels = (size.shortestSide * pixelRatio).floor() ~/ count;
    final cell = modulePixels / pixelRatio;
    final x =
        ((size.width * pixelRatio - count * modulePixels) / 2).floor() /
        pixelRatio;
    final y =
        ((size.height * pixelRatio - count * modulePixels) / 2).floor() /
        pixelRatio;
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFFFFFFFF),
    );
    final dark = Paint()
      ..color = const Color(0xFF000000)
      ..isAntiAlias = false;
    for (var row = 0; row < image.moduleCount; row++) {
      for (var col = 0; col < image.moduleCount; col++) {
        if (!image.isDark(row, col)) continue;
        canvas.drawRect(
          Rect.fromLTWH(
            x + (col + quiet) * cell,
            y + (row + quiet) * cell,
            cell,
            cell,
          ),
          dark,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_QrPainter old) =>
      old.image != image || old.pixelRatio != pixelRatio;
}

/// "QR code" under a subscription: shown only when tapped, hidden again on
/// the next tap.
/// A subscription's link as a code a phone scans, with the warning it needs.
class VpsQrPanel extends StatelessWidget {
  const VpsQrPanel({super.key, required this.link});

  final String link;

  @override
  Widget build(BuildContext context) {
    final p = VpsPalette.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Center(child: VpsQrCode(link)),
        const SizedBox(height: 8),
        Text(
          tr(
            context,
            '二维码等同于你的订阅链接，请勿截图分享给他人。',
            'This code is your subscription link; do not share a picture of it.',
          ),
          style: vpsText(p, size: 12, color: p.warn),
        ),
      ],
    );
  }
}
