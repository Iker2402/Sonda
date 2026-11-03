import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:sonda/services/media_processing.dart';

img.Image _solid(int r, int g, int b, {int w = 48, int h = 48}) =>
    img.Image(width: w, height: h)..clear(img.ColorRgb8(r, g, b));

/// A frame full of saturated colour bands, like a music video scene.
img.Image _colourful({int w = 48, int h = 48}) {
  final im = img.Image(width: w, height: h);
  const colours = [
    [230, 40, 120],
    [40, 200, 230],
    [250, 200, 30],
    [120, 40, 230],
  ];
  for (final px in im) {
    final c = colours[(px.x * 4 ~/ w + px.y * 2 ~/ h) % colours.length];
    px
      ..r = c[0]
      ..g = c[1]
      ..b = c[2];
  }
  return im;
}

/// A close-up like a music video frame: a big face-like shape with a few
/// sharp features over a coloured background with some texture.
img.Image _scene({int side = 192, int hue = 0, double at = 0.5}) {
  final im = img.Image(width: side, height: side);
  final bg = hue == 0 ? [120, 40, 160] : [30, 120, 170];
  for (final px in im) {
    final n = ((px.x * 7 + px.y * 13) % 17) - 8;
    px
      ..r = (bg[0] + n * 2).clamp(0, 255)
      ..g = (bg[1] + n * 2).clamp(0, 255)
      ..b = (bg[2] + n * 2).clamp(0, 255);
  }
  final c = (side * at).round(), r = side * 0.36;
  img.fillCircle(
    im,
    x: c,
    y: c,
    radius: r.round(),
    color: hue == 0
        ? img.ColorRgb8(240, 170, 200)
        : img.ColorRgb8(250, 210, 60),
  );
  for (final dx in [-1, 1]) {
    img.fillCircle(
      im,
      x: c + dx * (r * 0.4).round(),
      y: c - (r * 0.15).round(),
      radius: (r * 0.18).round(),
      color: img.ColorRgb8(250, 250, 255),
    );
    img.fillCircle(
      im,
      x: c + dx * (r * 0.4).round(),
      y: c - (r * 0.15).round(),
      radius: (r * 0.08).round(),
      color: img.ColorRgb8(20, 20, 60),
    );
  }
  img.fillRect(
    im,
    x1: c - (r * 0.4).round(),
    y1: c + (r * 0.35).round(),
    x2: c + (r * 0.4).round(),
    y2: c + (r * 0.45).round(),
    color: img.ColorRgb8(150, 20, 50),
  );
  return im;
}

void main() {
  test('colourful frames beat black, grey and washed-out ones', () {
    final colourful = videoFrameScore(_colourful());
    expect(colourful, greaterThan(videoFrameScore(_solid(0, 0, 0)) + 10));
    expect(colourful, greaterThan(videoFrameScore(_solid(120, 120, 120)) + 10));
    expect(colourful, greaterThan(videoFrameScore(_solid(250, 250, 250)) + 10));
    // A dark fade of the same scene is a worse cover than the scene itself.
    final dark = img.adjustColor(_colourful(), brightness: 0.12);
    expect(colourful, greaterThan(videoFrameScore(dark)));
  });

  test('the cover comes from the most colourful frame and square', () async {
    final dir = await Directory.systemTemp.createTemp('sonda_cover');
    addTearDown(() => dir.delete(recursive: true));
    // Wide frames: a grey one, and one whose colour is only on the right.
    final grey = _solid(90, 90, 90, w: 160, h: 90);
    final rightColour = _solid(20, 20, 20, w: 160, h: 90);
    img.compositeImage(rightColour, _colourful(w: 90, h: 90), dstX: 70);
    final result = await coverFromVideoFrames(
      frames: [
        Uint8List.fromList(img.encodeJpg(grey)),
        Uint8List.fromList(img.encodeJpg(rightColour)),
      ],
      coversDir: dir.path,
      id: 'v1',
    );
    expect(result, isNotNull);
    final cover = img.decodeJpg(
      await File(p.join(dir.path, result!.fileName)).readAsBytes(),
    )!;
    expect(cover.width, cover.height);
    // The chosen square is the colourful right part, not the dark rest.
    expect(videoFrameScore(cover), greaterThan(20));
  });

  test('a sharp frame beats the same frame with motion blur', () {
    final sharp = _scene();
    final blurred = img.gaussianBlur(_scene(), radius: 5);
    expect(videoFrameScore(sharp), greaterThan(videoFrameScore(blurred) * 1.5));
  });

  test('a frame beats a dark fade and a cross-fade of it', () {
    final scene = _scene();
    final fade = img.adjustColor(_scene(), brightness: 0.35);
    final mix = _scene();
    final other = _scene(hue: 1, at: 0.3);
    for (final px in mix) {
      final o = other.getPixel(px.x, px.y);
      px
        ..r = (px.r + o.r) / 2
        ..g = (px.g + o.g) / 2
        ..b = (px.b + o.b) / 2;
    }
    expect(videoFrameScore(scene), greaterThan(videoFrameScore(fade)));
    expect(videoFrameScore(scene), greaterThan(videoFrameScore(mix)));
  });

  test('a close-up beats a wide shot and a title card', () {
    final close = _scene();
    final wide = img.gaussianBlur(_scene(), radius: 12);
    img.compositeImage(
      wide,
      img.copyResize(_scene(), width: 60),
      dstX: 66,
      dstY: 66,
    );
    final card = _solid(0, 0, 0, w: 192, h: 192);
    for (var line = 0; line < 3; line++) {
      for (var ch = 0; ch < 10; ch++) {
        img.fillRect(
          card,
          x1: 30 + ch * 13,
          y1: 80 + line * 16,
          x2: 38 + ch * 13,
          y2: 90 + line * 16,
          color: img.ColorRgb8(240, 240, 240),
        );
      }
    }
    expect(videoFrameScore(close), greaterThan(videoFrameScore(wide)));
    expect(videoFrameScore(close), greaterThan(videoFrameScore(card) + 20));
  });
}
