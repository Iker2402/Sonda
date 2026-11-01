import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// A rectangle inside a picture, in pixels.
typedef Box = ({int x, int y, int width, int height});

/// The best square of any picture, for a cover:
///  1. Bars added around the real picture are cut off first: the black
///     bands of a film (letterbox), the sides of a 4:3 or vertical video
///     inside a 16:9 frame, or the plain background of an album cover
///     shown in the middle of a video thumbnail.
///  2. If what is left is not square, the square window goes where the
///     picture has most to see (detail, colour that stands out, skin), with
///     a gentle preference for the centre (for vertical pictures, the upper
///     part, where faces usually are).
img.Image smartSquare(img.Image src) {
  final c = contentBox(src);
  final w = c.width, h = c.height;
  final side = math.min(w, h);
  int x = c.x, y = c.y;
  if (w != h) {
    final o = bestSquareOffset(src, c);
    if (w > h) {
      x += o;
    } else {
      y += o;
    }
  }
  if (x == 0 && y == 0 && side == src.width && side == src.height) return src;
  return img.copyCrop(src, x: x, y: y, width: side, height: side);
}

/// Where the real picture is, without the bars around it (the whole
/// picture when it has none). Bars are rows or columns of one plain colour
/// at opposite edges, of similar size (one dark edge alone is usually the
/// picture itself: a night sky, a wall).
Box contentBox(img.Image src) {
  final whole = (x: 0, y: 0, width: src.width, height: src.height);
  if (src.width < 16 || src.height < 16) return whole;
  final scale = math.min(1.0, 240 / math.max(src.width, src.height));
  final sw = math.max(8, (src.width * scale).round());
  final sh = math.max(8, (src.height * scale).round());
  final small = scale < 1
      ? img.copyResize(
          src,
          width: sw,
          height: sh,
          interpolation: img.Interpolation.average,
        )
      : src;
  final rgb = _rgb(small);
  final w = small.width, h = small.height;

  // The colour of the bars: the corners (all four are bar in every case:
  // letterbox, pillarbox and both).
  final corners = [
    _px(rgb, w, 0, 0),
    _px(rgb, w, w - 1, 0),
    _px(rgb, w, 0, h - 1),
    _px(rgb, w, w - 1, h - 1),
  ];
  final ref = [0, 1, 2].map((k) {
    final v = corners.map((c) => c[k]).toList()..sort();
    return (v[1] + v[2]) / 2;
  }).toList();

  // Share of a row or column that is not the bar colour.
  double farShare(bool row, int i) {
    final n = row ? w : h;
    var far = 0;
    for (var j = 0; j < n; j++) {
      final o = row ? (i * w + j) * 3 : (j * w + i) * 3;
      final d = math.max(
        (rgb[o] - ref[0]).abs(),
        math.max((rgb[o + 1] - ref[1]).abs(), (rgb[o + 2] - ref[2]).abs()),
      );
      if (d > 26) far++;
    }
    return far / n;
  }

  // How many lines from one edge are bar: plain (JPEG noise and a small
  // logo allowed) and ending in a straight edge, where the picture starts
  // across the whole line. A plain studio background around a person has
  // no such edge, so it is kept.
  int run(bool row, bool fromStart, int limit) {
    final size = row ? h : w;
    int at(int k) => fromStart ? k : size - 1 - k;
    var k = 0;
    while (k < limit && farShare(row, at(k)) <= 0.04) {
      k++;
    }
    if (k == 0 || k >= limit) return 0;
    // The first line or two after the bar may be the soft edge.
    final edge = math.max(
      farShare(row, at(k)),
      k + 1 < size ? farShare(row, at(k + 1)) : 0.0,
    );
    return edge >= 0.5 ? k : 0;
  }

  // Up to 40 % per side (a vertical video inside a 16:9 frame has 34 %).
  var top = run(true, true, (h * 0.4).floor());
  var bottom = run(true, false, (h * 0.4).floor());
  var left = run(false, true, (w * 0.4).floor());
  var right = run(false, false, (w * 0.4).floor());

  bool paired(int a, int b) {
    if (a == 0 || b == 0) return false;
    // One line of difference is rounding; otherwise similar sizes.
    return (a - b).abs() <= 1 || math.min(a, b) >= 0.6 * math.max(a, b);
  }

  if (!paired(top, bottom)) top = bottom = 0;
  if (!paired(left, right)) left = right = 0;
  if (top + bottom + left + right == 0) return whole;

  // Back to full size: the small picture only says roughly where the bars
  // end; the exact line is found on the full picture, near there. One
  // more pixel inwards hides the soft edge that compression leaves.
  final full = src.format == img.Format.uint8 && !src.hasPalette
      ? src
      : src.convert(format: img.Format.uint8, numChannels: 3);
  bool flatFull(bool row, int i) {
    final n = row ? full.width : full.height;
    final step = math.max(1, n ~/ 400);
    var far = 0, count = 0;
    for (var j = 0; j < n; j += step) {
      final px = row ? full.getPixel(j, i) : full.getPixel(i, j);
      final d = math.max(
        (px.r - ref[0]).abs(),
        math.max((px.g - ref[1]).abs(), (px.b - ref[2]).abs()),
      );
      if (d > 26) far++;
      count++;
    }
    return far <= count * 0.04;
  }

  // Lines of bar from one edge, at full size, starting a little before the
  // rough estimate [k] (in small pixels).
  int exact(bool row, bool fromStart, int k, double f) {
    if (k == 0) return 0;
    final size = row ? full.height : full.width;
    int at(int i) => fromStart ? i : size - 1 - i;
    var i = math.max(0, ((k - 1) * f).floor());
    final limit = math.min(size ~/ 2, ((k + 2) * f).ceil());
    while (i < limit && flatFull(row, at(i))) {
      i++;
    }
    return i + 1;
  }

  final fx = src.width / w, fy = src.height / h;
  final x0 = exact(false, true, left, fx);
  final x1 = src.width - exact(false, false, right, fx);
  final y0 = exact(true, true, top, fy);
  final y1 = src.height - exact(true, false, bottom, fy);
  if (x1 - x0 < 8 || y1 - y0 < 8) return whole;
  return (x: x0, y: y0, width: x1 - x0, height: y1 - y0);
}

/// Offset (in pixels of [src], from the left or top of [area]) of the
/// square of side min(width, height) inside [area] that shows most.
int bestSquareOffset(img.Image src, Box area) {
  final aw = area.width, ah = area.height;
  final wide = aw > ah;
  final side = math.min(aw, ah);
  final room = (wide ? aw : ah) - side;
  if (room <= 0) return 0;

  final scale = math.min(1.0, 128 / math.max(aw, ah));
  final sw = math.max(4, (aw * scale).round());
  final sh = math.max(4, (ah * scale).round());
  final region = img.copyCrop(src, x: area.x, y: area.y, width: aw, height: ah);
  final small = scale < 1
      ? img.copyResize(
          region,
          width: sw,
          height: sh,
          interpolation: img.Interpolation.average,
        )
      : region;
  final sal = saliencyMap(small);
  final w = small.width, h = small.height;

  // Saliency per column (wide) or per row (tall), then a sliding window.
  final n = wide ? w : h;
  final line = Float64List(n);
  for (var yy = 0; yy < h; yy++) {
    for (var xx = 0; xx < w; xx++) {
      line[wide ? xx : yy] += sal[yy * w + xx];
    }
  }
  final total = line.fold<double>(0, (a, b) => a + b);
  final win = math.max(1, (side * n / (wide ? aw : ah)).round());
  if (win >= n || total <= 1e-9) {
    return wide ? room ~/ 2 : (room * 0.4).round();
  }
  // Faces sit in the upper part of vertical pictures.
  final ideal = wide ? 0.5 : 0.4;
  var sum = 0.0;
  for (var i = 0; i < win; i++) {
    sum += line[i];
  }
  var best = 0;
  var bestScore = -1.0;
  for (var o = 0; o + win <= n; o++) {
    if (o > 0) sum += line[o + win - 1] - line[o - 1];
    final t = (n - win) == 0 ? ideal : o / (n - win);
    final d = (t - ideal).abs() / math.max(ideal, 1 - ideal);
    final score = sum / total * (1 - 0.22 * d * d);
    if (score > bestScore) {
      bestScore = score;
      best = o;
    }
  }
  final maxSmall = n - win;
  return maxSmall == 0 ? 0 : (best / maxSmall * room).round().clamp(0, room);
}

/// How much each pixel draws the eye (0..1): edges and texture, colour that
/// differs from the picture's average, and skin tones.
Float64List saliencyMap(img.Image small) {
  final w = small.width, h = small.height;
  final rgb = _rgb(small);
  final lum = Float64List(w * h);
  double mr = 0, mg = 0, mb = 0;
  for (var i = 0; i < w * h; i++) {
    final r = rgb[i * 3], g = rgb[i * 3 + 1], b = rgb[i * 3 + 2];
    lum[i] = 0.299 * r + 0.587 * g + 0.114 * b;
    mr += r;
    mg += g;
    mb += b;
  }
  mr /= w * h;
  mg /= w * h;
  mb /= w * h;

  final grad = Float64List(w * h);
  final colour = Float64List(w * h);
  final skin = Float64List(w * h);
  double maxGrad = 1e-9, maxColour = 1e-9;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      final l = lum[i];
      final gx = (x + 1 < w ? lum[i + 1] : l) - (x > 0 ? lum[i - 1] : l);
      final gy = (y + 1 < h ? lum[i + w] : l) - (y > 0 ? lum[i - w] : l);
      final g = gx.abs() + gy.abs();
      grad[i] = g;
      if (g > maxGrad) maxGrad = g;
      final r = rgb[i * 3].toDouble(),
          gg = rgb[i * 3 + 1].toDouble(),
          b = rgb[i * 3 + 2].toDouble();
      final dc = math.sqrt(
        (r - mr) * (r - mr) + (gg - mg) * (gg - mg) + (b - mb) * (b - mb),
      );
      colour[i] = dc;
      if (dc > maxColour) maxColour = dc;
      // Skin in YCbCr (works for every skin colour; not too dark).
      final cb = 128 - 0.168736 * r - 0.331264 * gg + 0.5 * b;
      final cr = 128 + 0.5 * r - 0.418688 * gg - 0.081312 * b;
      if (l > 45 && cb > 77 && cb < 127 && cr > 135 && cr < 173) skin[i] = 1;
    }
  }
  final out = Float64List(w * h);
  for (var i = 0; i < w * h; i++) {
    // Square root: a few very sharp edges (text) should not outweigh a
    // whole face.
    out[i] =
        0.45 * math.sqrt(grad[i] / maxGrad) +
        0.3 * (colour[i] / maxColour) +
        0.35 * skin[i];
  }
  return out;
}

Uint8List _rgb(img.Image im) {
  // 16-bit and float pictures (some PNGs) to 0..255.
  if (im.format != img.Format.uint8 || im.hasPalette) {
    im = im.convert(format: img.Format.uint8, numChannels: 3);
  }
  final out = Uint8List(im.width * im.height * 3);
  var i = 0;
  for (final px in im) {
    out[i++] = px.r.toInt();
    out[i++] = px.g.toInt();
    out[i++] = px.b.toInt();
  }
  return out;
}

List<int> _px(Uint8List rgb, int w, int x, int y) {
  final o = (y * w + x) * 3;
  return [rgb[o], rgb[o + 1], rgb[o + 2]];
}
