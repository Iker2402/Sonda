import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sonda/services/cover_crop.dart';

/// A busy, colourful picture (stripes and a gradient), like real artwork.
void paintArt(img.Image im, int x0, int y0, int w, int h, {int seed = 1}) {
  final rnd = math.Random(seed);
  for (var y = y0; y < y0 + h; y++) {
    for (var x = x0; x < x0 + w; x++) {
      final u = (x - x0) / w, v = (y - y0) / h;
      final stripe = ((x - x0) ~/ 9 + (y - y0) ~/ 13).isEven ? 40 : 0;
      im.setPixelRgb(
        x,
        y,
        (60 + 150 * u + stripe + rnd.nextInt(10)).clamp(0, 255).toInt(),
        (180 - 120 * v + rnd.nextInt(10)).clamp(0, 255).toInt(),
        (90 + 100 * (1 - u) * v + stripe).clamp(0, 255).toInt(),
      );
    }
  }
}

img.Image jpegRoundTrip(img.Image im) =>
    img.decodeJpg(img.encodeJpg(im, quality: 80))!;

bool nearlyBlack(img.Pixel p) => p.r < 40 && p.g < 40 && p.b < 40;

void main() {
  test('album cover in the middle of a 16:9 thumbnail: the bars go', () {
    final im = img.Image(width: 1280, height: 720);
    img.fill(im, color: img.ColorRgb8(0, 0, 0));
    paintArt(im, 280, 0, 720, 720);
    final out = smartSquare(jpegRoundTrip(im));
    expect(out.width, out.height);
    expect(out.width, inInclusiveRange(700, 720));
    // No black left on the edges.
    for (final (x, y) in [
      (0, out.height ~/ 2),
      (out.width - 1, out.height ~/ 2),
      (out.width ~/ 2, 0),
    ]) {
      expect(nearlyBlack(out.getPixel(x, y)), isFalse, reason: '($x, $y)');
    }
  });

  test('4:3 video inside a 16:9 frame with bands: cut to the pixel', () {
    final im = img.Image(width: 1280, height: 720);
    img.fill(im, color: img.ColorRgb8(0, 0, 0));
    paintArt(im, 320, 120, 640, 480, seed: 9);
    final box = contentBox(jpegRoundTrip(im));
    expect(box.x, inInclusiveRange(320, 323));
    expect(box.y, inInclusiveRange(120, 123));
    expect(box.x + box.width, inInclusiveRange(957, 960));
    expect(box.y + box.height, inInclusiveRange(597, 600));
    // No dark line left on any edge of the cover.
    final out = smartSquare(jpegRoundTrip(im));
    bool darkRow(int y) =>
        [for (var x = 10; x < out.width; x += 37) out.getPixel(x, y)]
            .where(nearlyBlack)
            .length >
        2;
    expect(darkRow(0), isFalse);
    expect(darkRow(out.height - 1), isFalse);
  });

  test('film with black bands: the square comes from the picture', () {
    // 2.39:1 picture inside 16:9, with the subject on the right.
    final im = img.Image(width: 1280, height: 720);
    img.fill(im, color: img.ColorRgb8(0, 0, 0));
    img.fillRect(
      im,
      x1: 0,
      y1: 92,
      x2: 1279,
      y2: 627,
      color: img.ColorRgb8(70, 80, 95),
    );
    paintArt(im, 900, 200, 300, 330, seed: 3);
    final box = contentBox(jpegRoundTrip(im));
    expect(box.y, inInclusiveRange(92, 100));
    expect(box.y + box.height, inInclusiveRange(620, 628));
    expect(box.x, 0);
    final out = smartSquare(jpegRoundTrip(im));
    expect(out.width, out.height);
    expect(out.width, inInclusiveRange(520, 536));
    // The busy part on the right is inside the square.
    expect(nearlyBlack(out.getPixel(out.width ~/ 2, 2)), isFalse);
    final right = smartSquareOffsetOf(im);
    expect(right, greaterThan(1280 - 536 - 140));
  });

  test('vertical picture: the square stays near the top (faces)', () {
    final im = img.Image(width: 720, height: 1280);
    img.fill(im, color: img.ColorRgb8(30, 60, 90));
    // A skin-coloured face with detail in the upper part.
    img.fillCircle(
      im,
      x: 360,
      y: 380,
      radius: 170,
      color: img.ColorRgb8(224, 172, 140),
    );
    img.fillCircle(
      im,
      x: 300,
      y: 340,
      radius: 22,
      color: img.ColorRgb8(40, 30, 30),
    );
    img.fillCircle(
      im,
      x: 420,
      y: 340,
      radius: 22,
      color: img.ColorRgb8(40, 30, 30),
    );
    final box = contentBox(im);
    expect(box.height, 1280);
    final o = bestSquareOffset(im, box);
    expect(o, lessThan(260));
    final out = smartSquare(im);
    expect(out.width, 720);
    expect(out.height, 720);
  });

  test('one dark edge alone is part of the picture, not a bar', () {
    final im = img.Image(width: 800, height: 600);
    img.fill(im, color: img.ColorRgb8(0, 0, 0));
    // Night sky on top, the scene below.
    paintArt(im, 0, 220, 800, 380, seed: 5);
    final box = contentBox(jpegRoundTrip(im));
    expect(box.y, 0);
    expect(box.height, 600);
  });

  test('a square picture without bars stays as it is', () {
    final im = img.Image(width: 500, height: 500);
    paintArt(im, 0, 0, 500, 500, seed: 7);
    final out = smartSquare(im);
    expect(identical(out, im), isTrue);
  });

  test('a plain picture does not shrink to nothing', () {
    final im = img.Image(width: 640, height: 360);
    img.fill(im, color: img.ColorRgb8(12, 12, 12));
    final out = smartSquare(im);
    expect(out.width, 360);
    expect(out.height, 360);
  });
}

int smartSquareOffsetOf(img.Image im) {
  final box = contentBox(jpegRoundTrip(im));
  return box.x + bestSquareOffset(im, box);
}
