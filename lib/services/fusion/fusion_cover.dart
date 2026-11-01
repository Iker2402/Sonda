import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// The cover of a fusion: the base's cover on the left and the second's on
/// the right, split by a slanted line of light. With only one of them, that
/// one; with none, null. Returns JPEG bytes.
Uint8List? fusionCoverBytes(Uint8List? a, Uint8List? b, {int size = 640}) {
  img.Image? load(Uint8List? bytes) {
    if (bytes == null) return null;
    try {
      final im = img.decodeImage(bytes);
      if (im == null) return null;
      return img.copyResizeCropSquare(
        im.numChannels == 3 && im.format == img.Format.uint8
            ? im
            : im.convert(format: img.Format.uint8, numChannels: 3),
        size: size,
        interpolation: img.Interpolation.average,
      );
    } catch (_) {
      return null;
    }
  }

  final ia = load(a), ib = load(b);
  if (ia == null && ib == null) return null;
  if (ia == null || ib == null) {
    return Uint8List.fromList(img.encodeJpg((ia ?? ib)!, quality: 92));
  }
  final out = img.Image(width: size, height: size);
  final half = size / 2;
  // The line goes from a bit right of the middle at the top to a bit left
  // at the bottom.
  const slant = 0.28;
  final glow = size * 0.035;
  for (var y = 0; y < size; y++) {
    final edge = half + (half - y) * slant;
    for (var x = 0; x < size; x++) {
      // Signed distance to the line, in pixels (perpendicular).
      final d = (x - edge) / sqrt(1 + slant * slant);
      // Soft edge over two pixels.
      final t = ((d + 1) / 2).clamp(0.0, 1.0);
      final pa = ia.getPixel(x, y), pb = ib.getPixel(x, y);
      var r = pa.r * (1 - t) + pb.r * t;
      var g = pa.g * (1 - t) + pb.g * t;
      var bl = pa.b * (1 - t) + pb.b * t;
      // The light: a thin bright core and a soft glow around it.
      final ad = d.abs();
      final light = ad < 1.5 ? 0.9 : 0.55 * exp(-pow((ad - 1.5) / glow, 2) * 2);
      if (light > 0.002) {
        r = r + (255 - r) * light;
        g = g + (255 - g) * light;
        bl = bl + (255 - bl) * light;
      }
      out.setPixelRgb(x, y, r.round(), g.round(), bl.round());
    }
  }
  return Uint8List.fromList(img.encodeJpg(out, quality: 92));
}
