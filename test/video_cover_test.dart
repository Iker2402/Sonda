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
    expect(videoFrameScore(img.copyResize(cover, width: 48)), greaterThan(20));
  });
}
