import 'dart:math';
import 'dart:typed_data';

/// The studio effects of the mashup, on whole stereo buffers (one list per
/// channel) at 44.1 kHz.
const fxRate = 44100;

/// A two-pole Butterworth filter (RBJ biquad) that keeps its state, so its
/// frequency can move from one block to the next (sweeps).
class Biquad {
  Biquad.lowPass(double hz) : _low = true {
    setFrequency(hz);
  }
  Biquad.highPass(double hz) : _low = false {
    setFrequency(hz);
  }

  final bool _low;
  double _b0 = 1, _b1 = 0, _b2 = 0, _a1 = 0, _a2 = 0;
  final _x1 = Float64List(2), _x2 = Float64List(2);
  final _y1 = Float64List(2), _y2 = Float64List(2);

  void setFrequency(double hz) {
    final f = hz.clamp(10.0, fxRate * 0.45);
    final w = 2 * pi * f / fxRate;
    final cw = cos(w), alpha = sin(w) / (2 * sqrt1_2);
    final a0 = 1 + alpha;
    if (_low) {
      _b0 = (1 - cw) / 2 / a0;
      _b1 = (1 - cw) / a0;
    } else {
      _b0 = (1 + cw) / 2 / a0;
      _b1 = -(1 + cw) / a0;
    }
    _b2 = _b0;
    _a1 = -2 * cw / a0;
    _a2 = (1 - alpha) / a0;
  }

  /// Filters [from]..[to] of both channels in place.
  void run(List<Float32List> x, [int from = 0, int? to]) {
    final end = to ?? x[0].length;
    for (var c = 0; c < x.length && c < 2; c++) {
      final d = x[c];
      var x1 = _x1[c], x2 = _x2[c], y1 = _y1[c], y2 = _y2[c];
      for (var i = from; i < end; i++) {
        final v = d[i];
        final y = _b0 * v + _b1 * x1 + _b2 * x2 - _a1 * y1 - _a2 * y2;
        x2 = x1;
        x1 = v;
        y2 = y1;
        y1 = y;
        d[i] = y;
      }
      _x1[c] = x1;
      _x2[c] = x2;
      _y1[c] = y1;
      _y2[c] = y2;
    }
  }
}

/// Feed-forward compressor (hard knee, on the louder channel).
void compress(
  List<Float32List> x, {
  required double thresholdDb,
  required double ratio,
  required double attackMs,
  required double releaseMs,
}) {
  final n = x[0].length;
  final att = exp(-1 / (attackMs * 0.001 * fxRate));
  final rel = exp(-1 / (releaseMs * 0.001 * fxRate));
  final slope = 1 - 1 / ratio;
  var env = 0.0; // gain reduction in dB (>= 0)
  for (var i = 0; i < n; i++) {
    final peak = max(x[0][i].abs(), x[1][i].abs());
    final db = 20 * log(peak + 1e-9) / ln10;
    final want = db > thresholdDb ? (db - thresholdDb) * slope : 0.0;
    env = want > env
        ? att * env + (1 - att) * want
        : rel * env + (1 - rel) * want;
    if (env > 1e-4) {
      final g = pow(10, -env / 20).toDouble();
      x[0][i] *= g;
      x[1][i] *= g;
    }
  }
}

void gain(List<Float32List> x, double g, [int from = 0, int? to]) {
  final end = to ?? x[0].length;
  for (final d in x) {
    for (var i = from; i < end; i++) {
      d[i] *= g;
    }
  }
}

/// Freeverb (Jezar, as in JUCE's reverb): returns only the reverb of [x].
List<Float32List> reverb(
  List<Float32List> x, {
  double roomSize = 0.45,
  double damping = 0.5,
  double width = 1,
}) {
  const combs = [1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617];
  const allpasses = [556, 441, 341, 225];
  const spread = 23;
  final n = x[0].length;
  final feedback = roomSize * 0.28 + 0.7;
  final damp = damping * 0.4;
  const wet = 3.0; // wetLevel 1 x JUCE's scale
  final wet1 = 0.5 * wet * (1 + width), wet2 = 0.5 * wet * (1 - width);
  final out = [Float32List(n), Float32List(n)];
  final chans =
      <
        (
          List<Float32List>,
          List<int>,
          List<double>,
          List<Float32List>,
          List<int>,
        )
      >[];
  for (var c = 0; c < 2; c++) {
    final s = c * spread;
    chans.add((
      [for (final l in combs) Float32List(l + s)],
      List.filled(combs.length, 0),
      List.filled(combs.length, 0.0),
      [for (final l in allpasses) Float32List(l + s)],
      List.filled(allpasses.length, 0),
    ));
  }
  final rev = [Float32List(n), Float32List(n)];
  for (var c = 0; c < 2; c++) {
    final (cb, ci, cf, ab, ai) = chans[c];
    final o = rev[c];
    for (var i = 0; i < n; i++) {
      final input = (x[0][i] + x[1][i]) * 0.015;
      var acc = 0.0;
      for (var k = 0; k < cb.length; k++) {
        final buf = cb[k];
        final y = buf[ci[k]];
        cf[k] = y * (1 - damp) + cf[k] * damp;
        buf[ci[k]] = input + cf[k] * feedback;
        if (++ci[k] >= buf.length) ci[k] = 0;
        acc += y;
      }
      for (var k = 0; k < ab.length; k++) {
        final buf = ab[k];
        final b = buf[ai[k]];
        buf[ai[k]] = acc + b * 0.5;
        if (++ai[k] >= buf.length) ai[k] = 0;
        acc = b - acc;
      }
      o[i] = acc;
    }
  }
  for (var i = 0; i < n; i++) {
    out[0][i] = rev[0][i] * wet1 + rev[1][i] * wet2;
    out[1][i] = rev[1][i] * wet1 + rev[0][i] * wet2;
  }
  return out;
}

/// Integrated loudness (ITU-R BS.1770-4) in LUFS.
double loudness(List<Float32List> x) {
  final n = x[0].length;
  // K-weighting: a high shelf then a high pass (pyloudnorm's coefficients
  // for any rate).
  (List<double>, List<double>) shelf() {
    const g = 3.999843853973347, q = 0.7071752369554196, fc = 1681.974450955533;
    final a = pow(10, g / 40).toDouble();
    final w = 2 * pi * fc / fxRate;
    final alpha = sin(w) / (2 * q);
    final cw = cos(w);
    final b0 = a * ((a + 1) + (a - 1) * cw + 2 * sqrt(a) * alpha);
    final b1 = -2 * a * ((a - 1) + (a + 1) * cw);
    final b2 = a * ((a + 1) + (a - 1) * cw - 2 * sqrt(a) * alpha);
    final a0 = (a + 1) - (a - 1) * cw + 2 * sqrt(a) * alpha;
    final a1 = 2 * ((a - 1) - (a + 1) * cw);
    final a2 = (a + 1) - (a - 1) * cw - 2 * sqrt(a) * alpha;
    return ([b0 / a0, b1 / a0, b2 / a0], [1, a1 / a0, a2 / a0]);
  }

  (List<double>, List<double>) highPass() {
    const q = 0.5003270373253953, fc = 38.13547087613982;
    final w = 2 * pi * fc / fxRate;
    final alpha = sin(w) / (2 * q);
    final cw = cos(w);
    final a0 = 1 + alpha;
    return (
      [(1 + cw) / 2 / a0, -(1 + cw) / a0, (1 + cw) / 2 / a0],
      [1, -2 * cw / a0, (1 - alpha) / a0],
    );
  }

  final stages = [shelf(), highPass()];
  final sq = Float64List(n);
  for (var c = 0; c < 2; c++) {
    final y = Float64List.fromList(x[c]);
    for (final (b, a) in stages) {
      var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0;
      for (var i = 0; i < n; i++) {
        final v = y[i];
        final o = b[0] * v + b[1] * x1 + b[2] * x2 - a[1] * y1 - a[2] * y2;
        x2 = x1;
        x1 = v;
        y2 = y1;
        y1 = o;
        y[i] = o;
      }
    }
    for (var i = 0; i < n; i++) {
      sq[i] += y[i] * y[i];
    }
  }
  final block = (0.4 * fxRate).round(), step = (0.1 * fxRate).round();
  final z = <double>[];
  final prefix = Float64List(n + 1);
  for (var i = 0; i < n; i++) {
    prefix[i + 1] = prefix[i] + sq[i];
  }
  for (var s = 0; s + block <= n; s += step) {
    z.add((prefix[s + block] - prefix[s]) / block);
  }
  double lufs(double ms) => -0.691 + 10 * log(ms + 1e-20) / ln10;
  final abs = z.where((v) => lufs(v) > -70).toList();
  if (abs.isEmpty) return -70;
  final relGate = lufs(abs.reduce((a, b) => a + b) / abs.length) - 10;
  final gated = abs.where((v) => lufs(v) > relGate).toList();
  if (gated.isEmpty) return -70;
  return lufs(gated.reduce((a, b) => a + b) / gated.length);
}

/// Look-ahead peak limiter: the gain reaches its floor 5 ms before each
/// peak and recovers smoothly, so nothing passes [ceiling].
void limit(List<Float32List> x, {double ceiling = 0.89}) {
  final n = x[0].length;
  final la = (0.005 * fxRate).round();
  final a = exp(-1 / (0.12 * fxRate));
  final need = Float64List(n);
  for (var i = 0; i < n; i++) {
    final p = max(x[0][i].abs(), x[1][i].abs());
    need[i] = p > ceiling ? ceiling / p : 1;
  }
  // Floor over the window around each sample (reached la samples early),
  // then held, then released slowly.
  final g = _slidingMin(need, la);
  final inv = Float64List(n);
  for (var i = 0; i < n; i++) {
    inv[i] = 1 - g[i];
  }
  final held = _slidingMax(inv, la ~/ 2);
  var sm = 0.0;
  for (var i = 0; i < n; i++) {
    sm = (1 - a) * held[i] + a * sm;
    final gg = 1 - max(held[i], sm);
    for (final d in x) {
      d[i] = (d[i] * gg).clamp(-ceiling, ceiling);
    }
  }
}

/// Minimum over i-r..i+r of [v].
Float64List _slidingMin(Float64List v, int r) {
  final n = v.length;
  final out = Float64List(n);
  final q = Int32List(n + 2 * r + 1);
  var h = 0, t = 0;
  var next = 0;
  for (var i = 0; i < n; i++) {
    while (next < n && next <= i + r) {
      while (t > h && v[q[t - 1]] >= v[next]) {
        t--;
      }
      q[t++] = next++;
    }
    while (q[h] < i - r) {
      h++;
    }
    out[i] = v[q[h]];
  }
  return out;
}

Float64List _slidingMax(Float64List v, int r) {
  final neg = Float64List(v.length);
  for (var i = 0; i < v.length; i++) {
    neg[i] = -v[i];
  }
  final m = _slidingMin(neg, r);
  for (var i = 0; i < m.length; i++) {
    m[i] = -m[i];
  }
  return m;
}
