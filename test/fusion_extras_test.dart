import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sonda/services/fusion/fusion_cover.dart';

Uint8List solid(int r, int g, int b, {int w = 300, int h = 300}) =>
    Uint8List.fromList(
      img.encodePng(
        img.Image(width: w, height: h)..clear(img.ColorRgb8(r, g, b)),
      ),
    );

void main() {
  test('fusion cover: the base on the left, the second on the right', () {
    final out = img.decodeJpg(
      fusionCoverBytes(solid(255, 0, 0), solid(0, 0, 255, w: 400, h: 240))!,
    )!;
    expect(out.width, 640);
    expect(out.height, 640);
    final left = out.getPixel(60, 320), right = out.getPixel(580, 320);
    expect(left.r, greaterThan(200));
    expect(left.b, lessThan(60));
    expect(right.b, greaterThan(200));
    expect(right.r, lessThan(60));
    // The line of light in the middle.
    final mid = out.getPixel(320, 320);
    expect(mid.r + mid.g + mid.b, greaterThan(600));
  });

  test('fusion cover with one or no covers', () {
    final one = img.decodeJpg(fusionCoverBytes(null, solid(0, 255, 0))!)!;
    expect(one.getPixel(10, 10).g, greaterThan(200));
    expect(fusionCoverBytes(null, null), isNull);
    expect(fusionCoverBytes(Uint8List.fromList([1, 2, 3]), null), isNull);
  });
}
