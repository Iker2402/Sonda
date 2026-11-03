import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// What makes a video frame a good cover, each from 0 to 1 (see
/// [frameFeatures]).
typedef FrameFeatures = ({
  double colour,
  double exposure,
  double sharpness,
  double boldness,
  double punch,
  double flat,
  double skin,
});

/// How good a (square) picture is as a cover, 0 to about 100.
///
/// A cover is seen small, next to others, so the frame that wins is the
/// one that reads at a glance, like the official artwork of a single:
///  - colourful (Hasler and Süsstrunk's colourfulness) and well exposed:
///    black frames, fades and washed-out ones score near zero;
///  - sharp: no motion blur, no half-done cross-fade, no out-of-focus shot;
///  - bold: big shapes that still read as a thumbnail (a close-up of a
///    face or a character) beat wide shots full of tiny detail and lines
///    of text;
///  - with punch: strong edges, not the washed-out middle of a
///    cross-fade;
///  - not mostly plain background (title cards, credits, lyrics on black).
/// Skin in a sensible amount (a face, not a wall) adds a little.
double videoFrameScore(img.Image picture) {
  final f = frameFeatures(picture);
  return 100 *
      f.exposure *
      (0.25 + 0.75 * f.colour) *
      (0.25 + 0.75 * f.sharpness) *
      (0.45 + 0.55 * f.boldness) *
      (0.5 + 0.5 * f.punch) *
      (1 - 0.65 * f.flat) *
      (1 + 0.12 * f.skin);
}

/// The measures behind [videoFrameScore].
FrameFeatures frameFeatures(img.Image picture) {
  final src = picture.format != img.Format.uint8 || picture.hasPalette
      ? picture.convert(format: img.Format.uint8, numChannels: 3)
      : picture;
  // Sharpness needs some resolution; everything else is judged smaller,
  // closer to the size the cover is seen at.
  final big = _resized(src, 192);
  final mid = _resized(big, 96);
  final tiny = _resized(big, 24);

  final lumBig = _luma(big);
  final lumMid = _luma(mid);
  final lumTiny = _luma(tiny);

  // Colour and exposure.
  var n = 0;
  double sRg = 0, sYb = 0, sRg2 = 0, sYb2 = 0, sL = 0, sL2 = 0;
  var skinCount = 0;
  for (final px in mid) {
    final r = px.r.toDouble(), g = px.g.toDouble(), b = px.b.toDouble();
    final rg = r - g;
    final yb = 0.5 * (r + g) - b;
    final l = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
    sRg += rg;
    sYb += yb;
    sRg2 += rg * rg;
    sYb2 += yb * yb;
    sL += l;
    sL2 += l * l;
    n++;
    final y = 0.299 * r + 0.587 * g + 0.114 * b;
    final cb = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b;
    final cr = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b;
    if (y > 45 && cb > 77 && cb < 127 && cr > 135 && cr < 173) skinCount++;
  }
  final mRg = sRg / n, mYb = sYb / n;
  final vRg = math.max(0.0, sRg2 / n - mRg * mRg);
  final vYb = math.max(0.0, sYb2 / n - mYb * mYb);
  final colourful =
      math.sqrt(vRg + vYb) + 0.3 * math.sqrt(mRg * mRg + mYb * mYb);
  final mL = sL / n;
  final stdL = math.sqrt(math.max(0.0, sL2 / n - mL * mL));
  final exposure =
      _smooth(0.06, 0.4, mL) *
      (1 - _smooth(0.82, 0.97, mL)) *
      (0.5 + 0.5 * _smooth(0.03, 0.12, stdL));
  // Hasler's scale: 15 "slightly", 33 "moderately", 59 "quite" colourful.
  final colour = colourful / (colourful + 28);

  // Sharpness: how much detail a light blur takes away (Crété-Roffet's
  // no-reference blur measure). A sharp frame loses a lot; a blurry one
  // has little left to lose. Independent of how much there is to see.
  final blur = _blurAmount(lumBig, big.width, big.height);
  final sharpness = 1 - _smooth(0.38, 0.68, blur);

  // Boldness: contrast that survives at thumbnail size, compared with the
  // fine detail. Big shapes keep their edges when shrunk; text, crowds and
  // leaves average out to grey.
  final gTiny = _meanGradient(lumTiny, tiny.width, tiny.height);
  final gMid = _meanGradient(lumMid, mid.width, mid.height);
  final stdTiny = _std(lumTiny);
  final ratio = gMid <= 1e-6 ? 0.0 : gTiny / gMid;
  final boldness =
      0.5 * _smooth(1.0, 2.4, ratio) + 0.5 * _smooth(0.08, 0.26, stdTiny / 255);

  // Punch: how strong the strongest edges are. A cross-fade between two
  // shots halves them, a fade to black or a soft focus too.
  final small = _resized(big, 48);
  final p95 = _percentileGradient(
    _luma(small),
    small.width,
    small.height,
    0.95,
  );
  final punch = _smooth(55, 110, p95);

  // Plain background: pixels with no edge around them and the colour of
  // the picture's background (its most common colour).
  final flatShare = _flatShare(mid, lumMid);
  final flat = _smooth(0.55, 0.85, flatShare);

  final skinShare = skinCount / n;
  final skin =
      _smooth(0.03, 0.1, skinShare) * (1 - _smooth(0.45, 0.7, skinShare));

  return (
    colour: colour,
    exposure: exposure,
    sharpness: sharpness,
    boldness: boldness,
    punch: punch,
    flat: flat,
    skin: skin,
  );
}

double _percentileGradient(Float64List l, int w, int h, double q) {
  final v = <double>[];
  for (var y = 0; y < h - 1; y++) {
    for (var x = 0; x < w - 1; x++) {
      final i = y * w + x;
      v.add((l[i + 1] - l[i]).abs() + (l[i + w] - l[i]).abs());
    }
  }
  v.sort();
  return v.isEmpty ? 0 : v[(q * (v.length - 1)).round()];
}

double _smooth(double a, double b, double x) {
  final t = ((x - a) / (b - a)).clamp(0.0, 1.0);
  return t * t * (3 - 2 * t);
}

img.Image _resized(img.Image src, int side) {
  if (src.width <= side && src.height <= side) return src;
  final s = side / math.max(src.width, src.height);
  return img.copyResize(
    src,
    width: math.max(1, (src.width * s).round()),
    height: math.max(1, (src.height * s).round()),
    interpolation: img.Interpolation.average,
  );
}

Float64List _luma(img.Image im) {
  final out = Float64List(im.width * im.height);
  var i = 0;
  for (final px in im) {
    out[i++] = 0.299 * px.r + 0.587 * px.g + 0.114 * px.b;
  }
  return out;
}

double _std(Float64List v) {
  if (v.isEmpty) return 0;
  var s = 0.0, s2 = 0.0;
  for (final x in v) {
    s += x;
    s2 += x * x;
  }
  final m = s / v.length;
  return math.sqrt(math.max(0.0, s2 / v.length - m * m));
}

double _meanGradient(Float64List l, int w, int h) {
  if (w < 2 || h < 2) return 0;
  var sum = 0.0;
  var count = 0;
  for (var y = 0; y < h - 1; y++) {
    for (var x = 0; x < w - 1; x++) {
      final i = y * w + x;
      sum += (l[i + 1] - l[i]).abs() + (l[i + w] - l[i]).abs();
      count++;
    }
  }
  return sum / count;
}

/// 0 (sharp) to 1 (all blur): Crété-Roffet et al., 2007.
double _blurAmount(Float64List f, int w, int h) {
  if (w < 12 || h < 12) return 0.5;
  const k = 9;
  const half = k ~/ 2;
  double along(bool horizontal) {
    var sF = 0.0, sV = 0.0;
    final lines = horizontal ? h : w;
    final len = horizontal ? w : h;
    final blurred = Float64List(len);
    final line = Float64List(len);
    for (var a = 0; a < lines; a++) {
      for (var b = 0; b < len; b++) {
        line[b] = horizontal ? f[a * w + b] : f[b * w + a];
      }
      // Box blur of the line (clamped at the ends).
      var acc = 0.0;
      for (var b = -half; b <= half; b++) {
        acc += line[b.clamp(0, len - 1)];
      }
      for (var b = 0; b < len; b++) {
        blurred[b] = acc / k;
        acc +=
            line[(b + half + 1).clamp(0, len - 1)] -
            line[(b - half).clamp(0, len - 1)];
      }
      for (var b = 1; b < len; b++) {
        final dF = (line[b] - line[b - 1]).abs();
        final dB = (blurred[b] - blurred[b - 1]).abs();
        sF += dF;
        sV += math.max(0.0, dF - dB);
      }
    }
    return sF <= 1e-9 ? 1.0 : (sF - sV) / sF;
  }

  return math.max(along(true), along(false));
}

/// Share of the picture that is plain background: no edge nearby and
/// close to the most common colour.
double _flatShare(img.Image im, Float64List lum) {
  final w = im.width, h = im.height;
  if (w < 3 || h < 3) return 0;
  // Most common colour, roughly (4 bits per channel).
  final rgb = Uint8List(w * h * 3);
  final counts = <int, int>{};
  var i = 0;
  for (final px in im) {
    final r = px.r.toInt(), g = px.g.toInt(), b = px.b.toInt();
    rgb[i * 3] = r;
    rgb[i * 3 + 1] = g;
    rgb[i * 3 + 2] = b;
    final key = (r >> 4) << 8 | (g >> 4) << 4 | (b >> 4);
    counts[key] = (counts[key] ?? 0) + 1;
    i++;
  }
  var bestKey = 0, best = -1;
  counts.forEach((k, c) {
    if (c > best) {
      best = c;
      bestKey = k;
    }
  });
  final br = ((bestKey >> 8) & 15) * 16 + 8;
  final bg = ((bestKey >> 4) & 15) * 16 + 8;
  final bb = (bestKey & 15) * 16 + 8;
  var flat = 0;
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final j = y * w + x;
      final g =
          (lum[j + 1] - lum[j - 1]).abs() + (lum[j + w] - lum[j - w]).abs();
      if (g > 10) continue;
      final d = math.max(
        (rgb[j * 3] - br).abs(),
        math.max((rgb[j * 3 + 1] - bg).abs(), (rgb[j * 3 + 2] - bb).abs()),
      );
      if (d <= 28) flat++;
    }
  }
  return flat / ((w - 2) * (h - 2));
}
