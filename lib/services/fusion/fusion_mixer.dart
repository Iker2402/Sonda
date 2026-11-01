import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'fusion_plan.dart';

/// Output sample rate of every fusion.
const fusionRate = 44100;

/// Stereo 16-bit PCM of a song: interleaved L/R samples at [rate].
class StereoPcm {
  StereoPcm(this.data, this.rate);
  final Int16List data;
  final int rate;

  int get frames => data.length ~/ 2;
  double get seconds => frames / rate;

  /// Reads raw interleaved stereo 16-bit PCM or a 16-bit stereo WAV,
  /// straight into one buffer (a song is tens of MB).
  static StereoPcm read(String path, int rate) {
    final f = File(path).openSync();
    try {
      final length = f.lengthSync();
      final head = f.readSync(min(length, 4096));
      var offset = 0;
      var dataSize = length;
      var r = rate;
      if (head.length > 44 &&
          String.fromCharCodes(head.sublist(0, 4)) == 'RIFF') {
        final bd = ByteData.sublistView(head);
        var p = 12;
        offset = 44;
        while (p + 8 <= head.length) {
          final id = String.fromCharCodes(head.sublist(p, p + 4));
          final size = bd.getUint32(p + 4, Endian.little);
          if (id == 'fmt ') {
            r = bd.getUint32(p + 12, Endian.little);
          } else if (id == 'data') {
            offset = p + 8;
            // Writers that stream may leave the size unset.
            if (size > 0 && size != 0xFFFFFFFF) dataSize = offset + size;
            break;
          }
          p += 8 + size + (size & 1);
        }
      }
      final usable = (min(dataSize, length) - offset) & ~3;
      final data = Int16List(max(0, usable) ~/ 2);
      f.setPositionSync(offset);
      final bytes = data.buffer.asUint8List();
      var got = 0;
      while (got < bytes.length) {
        final n = f.readIntoSync(bytes, got);
        if (n <= 0) break;
        got += n;
      }
      return StereoPcm(data, r);
    } finally {
      f.closeSync();
    }
  }
}

/// A second-order filter (RBJ cookbook), one state per channel.
class _Biquad {
  _Biquad(this.b0, this.b1, this.b2, this.a1, this.a2);

  factory _Biquad.highPass(double f, double q, double fs) {
    final w = 2 * pi * f / fs, c = cos(w), al = sin(w) / (2 * q);
    final a0 = 1 + al;
    return _Biquad(
      (1 + c) / 2 / a0,
      -(1 + c) / a0,
      (1 + c) / 2 / a0,
      -2 * c / a0,
      (1 - al) / a0,
    );
  }

  factory _Biquad.peak(double f, double q, double db, double fs) {
    final a = pow(10, db / 40).toDouble();
    final w = 2 * pi * f / fs, c = cos(w), al = sin(w) / (2 * q);
    final a0 = 1 + al / a;
    return _Biquad(
      (1 + al * a) / a0,
      -2 * c / a0,
      (1 - al * a) / a0,
      -2 * c / a0,
      (1 - al / a) / a0,
    );
  }

  final double b0, b1, b2, a1, a2;
  final _x1 = Float64List(2), _x2 = Float64List(2);
  final _y1 = Float64List(2), _y2 = Float64List(2);

  double run(int ch, double x) {
    final y =
        b0 * x + b1 * _x1[ch] + b2 * _x2[ch] - a1 * _y1[ch] - a2 * _y2[ch];
    _x2[ch] = _x1[ch];
    _x1[ch] = x;
    _y2[ch] = _y1[ch];
    _y1[ch] = y;
    return y;
  }
}

/// Cubic (Catmull-Rom) read of channel [ch] at fractional frame [pos].
double _read(Int16List d, int frames, int ch, double pos) {
  final i = pos.floor();
  if (i < -1 || i > frames) return 0;
  final t = pos - i;
  final p0 = (i - 1 < 0 || i - 1 >= frames) ? 0.0 : d[(i - 1) * 2 + ch] / 32768;
  final p1 = (i < 0 || i >= frames) ? 0.0 : d[i * 2 + ch] / 32768;
  final p2 = (i + 1 < 0 || i + 1 >= frames) ? 0.0 : d[(i + 1) * 2 + ch] / 32768;
  final p3 = (i + 2 < 0 || i + 2 >= frames) ? 0.0 : d[(i + 2) * 2 + ch] / 32768;
  return p1 +
      0.5 *
          t *
          (p2 -
              p0 +
              t *
                  (2 * p0 -
                      5 * p1 +
                      4 * p2 -
                      p3 +
                      t * (3 * (p1 - p2) + p3 - p0)));
}

/// The voice made faster or slower and higher or lower at once:
/// grains of 46 ms, each read at the new pitch, laid every 23 ms where the
/// new tempo wants them, each one nudged (up to ±6 ms) to where it best
/// continues the previous one (WSOLA), so the sound stays smooth.
class _Stretcher {
  _Stretcher(this.src, this.plan, this.regionStart) {
    for (var i = 0; i < _n; i++) {
      _win[i] = 0.5 - 0.5 * cos(2 * pi * i / _n); // periodic Hann
    }
    _q = plan.pitchRatio * src.rate / fusionRate;
  }

  static const _n = 2048;
  static const _hop = _n ~/ 2;
  static const _search = 256;

  final StereoPcm src;
  final FusionPlan plan;

  /// Result frame where grain 0 starts.
  final int regionStart;
  final _win = Float64List(_n);
  late final double _q;

  /// Overlap-add buffer (interleaved stereo) from result frame [_base].
  var _acc = Float64List(0);
  int _base = 0;
  bool _started = false;
  int _nextGrain = 0; // result frame of the next grain
  double? _prevStart; // source frame where the previous grain started

  /// Source frame (fractional) the plan puts at result frame [f].
  double _nominal(int f) => plan.bSourceAt(f / fusionRate) * src.rate;

  /// Makes room in the buffer up to result frame [upTo].
  void _ensure(int upTo) {
    final need = (upTo - _base) * 2;
    if (need <= _acc.length) return;
    final grown = Float64List(max(need, _acc.length * 2));
    grown.setRange(0, _acc.length, _acc);
    _acc = grown;
  }

  /// Fills [outL]/[outR] with result frames [from]..[from]+count.
  void render(int from, Float64List outL, Float64List outR, int count) {
    if (!_started) {
      _started = true;
      // Start on the grain grid at or before [from].
      final k = ((from - regionStart) / _hop).floor();
      _nextGrain = regionStart + k * _hop;
      _base = _nextGrain;
    }
    final end = from + count;
    while (_nextGrain < end) {
      _grain(_nextGrain);
      _nextGrain += _hop;
    }
    for (var i = 0; i < count; i++) {
      final j = (from + i - _base) * 2;
      if (j < 0 || j + 1 >= _acc.length) {
        outL[i] = 0;
        outR[i] = 0;
      } else {
        outL[i] = _acc[j];
        outR[i] = _acc[j + 1];
      }
    }
    // Forget what is done: move the rest to the front (forward copy, the
    // destination is always before the source).
    final drop = (end - _base) * 2;
    if (drop > 0 && drop <= _acc.length) {
      final keep = _acc.length - drop;
      for (var i = 0; i < keep; i++) {
        _acc[i] = _acc[i + drop];
      }
      _acc.fillRange(keep, _acc.length, 0);
      _base = end;
    }
  }

  void _grain(int at) {
    final frames = src.frames;
    final data = src.data;
    var start = _nominal(at);
    final prev = _prevStart;
    if (prev != null) {
      // Where the previous grain would naturally go on; the new grain
      // starts at the nearby point that looks most like it.
      final natural = prev + _hop * _q;
      double corr(int d) {
        final s = start + d;
        var c = 0.0;
        for (var j = 0; j < _n ~/ 2; j += 12) {
          final ia = (natural + j * _q).round();
          final ib = (s + j * _q).round();
          if (ia < 0 || ib < 0 || ia >= frames || ib >= frames) continue;
          c +=
              (data[ia * 2] + data[ia * 2 + 1]) *
              (data[ib * 2] + data[ib * 2 + 1]).toDouble();
        }
        return c;
      }

      // Staying on time wins ties (silence, or nothing that matches).
      var best = 0;
      var bestCorr = corr(0);
      for (var d = -_search; d <= _search; d += 6) {
        if (d == 0) continue;
        final c = corr(d);
        if (c > bestCorr * 1.0001 + 1e-3) {
          bestCorr = c;
          best = d;
        }
      }
      start += best;
    }
    _prevStart = start;
    if (at < _base) return;
    _ensure(at + _n);
    final o = (at - _base) * 2;
    for (var j = 0; j < _n; j++) {
      final pos = start + j * _q;
      if (pos < -2 || pos > frames + 2) continue;
      final w = _win[j];
      _acc[o + j * 2] += w * _read(data, frames, 0, pos);
      _acc[o + j * 2 + 1] += w * _read(data, frames, 1, pos);
    }
  }
}

/// Mixes the fusion described by [plan] (the music part [a], the voice
/// part [b]) and writes it to [sink] as 16-bit stereo frames at
/// [fusionRate], from result time [from] for [length] seconds (to the end
/// when null). [onProgress] gets 0..1.
void mixFusion({
  required StereoPcm a,
  required StereoPcm b,
  required FusionPlan plan,
  required void Function(Int16List frames) sink,
  double from = 0,
  double? length,
  void Function(double done)? onProgress,
}) {
  const fs = fusionRate;
  final first = (from * fs).round().clamp(0, (plan.durationSec * fs).round());
  final last = length == null
      ? (plan.durationSec * fs).round()
      : min((plan.durationSec * fs).round(), first + (length * fs).round());
  final total = max(1, last - first);

  final qa = a.rate / fs;
  // Music: a gentle dip where voices sit, only while the voice sings, so
  // it comes through without turning the music down.
  final dip = _Biquad.peak(2500, 0.8, -3.5, fs.toDouble());
  // Voice: nothing below 90 Hz (24 dB/octave), where only the hum of what
  // leaked from its own bass and kick would be.
  final hp1 = _Biquad.highPass(90, 0.5412, fs.toDouble());
  final hp2 = _Biquad.highPass(90, 1.3066, fs.toDouble());
  final regionStart = (plan.bStart * fs).round();
  final stretch = _Stretcher(b, plan, regionStart);

  // Gate: under [plan.gateDb] the voice part is mostly what leaked from
  // the other instruments; it goes down (1:3 expansion, at most -30 dB),
  // opening in 2 ms and closing in 120 ms, so words keep their tails.
  final gateOn = plan.gateDb > -150;
  final gateLevel = pow(10, plan.gateDb / 20).toDouble();
  const gateFloor = 0.0316;
  final follow = 1 - exp(-1 / (0.010 * fs));
  final gateOpen = 1 - exp(-1 / (0.002 * fs));
  final gateClose = 1 - exp(-1 / (0.120 * fs));
  var level = 0.0, gate = gateOn ? 0.0 : 1.0;
  // How much the music dips: fully once the voice is near its singing
  // level (20 dB over the gate), following it 20 ms in, 300 ms out.
  final singingLevel = gateOn ? gateLevel * 10 : 0.05;
  final duckIn = 1 - exp(-1 / (0.020 * fs));
  final duckOut = 1 - exp(-1 / (0.300 * fs));
  var duck = 0.0;

  // Limiter: 5 ms look-ahead, peaks kept under -0.5 dBFS. The frame
  // leaving the delay gets the smallest gain any frame in the window ahead
  // needs (a running minimum over a queue of candidates).
  const look = 221;
  const ceiling = 0.944;
  final delayL = Float64List(look), delayR = Float64List(look);
  final delayNeed = Float64List(look)..fillRange(0, look, 1);
  var dPos = 0;
  const qCap = look + 2;
  final qIdx = Int64List(qCap), qVal = Float64List(qCap);
  var qHead = 0, qLen = 0;
  var n = 0; // frames entered
  var gain = 1.0;
  final attack = 1 - exp(-1 / (0.0015 * fs));
  final release = 1 - exp(-1 / (0.12 * fs));
  final rnd = Random(7);

  const block = 4096;
  final bl = Float64List(block), br = Float64List(block);
  final out = Int16List(block * 2);
  var written = 0;
  var lastReport = -1.0;

  for (var f0 = first; f0 < last; f0 += block) {
    final count = min(block, last - f0);
    final t0 = f0 / fs, t1 = (f0 + count) / fs;
    final bActive = t0 < plan.bEnd && t1 > plan.bStart;
    if (bActive) {
      stretch.render(f0, bl, br, count);
    }
    for (var i = 0; i < count; i++) {
      final f = f0 + i;
      final t = f / fs;
      final env = bActive ? plan.bEnvelope(t) : 0.0;
      // Voice (the filters run always, so they never click).
      var xl = bActive ? bl[i] : 0.0, xr = bActive ? br[i] : 0.0;
      xl = hp2.run(0, hp1.run(0, xl));
      xr = hp2.run(1, hp1.run(1, xr));
      level += (max(xl.abs(), xr.abs()) - level) * follow;
      if (gateOn) {
        final ratio = level / gateLevel;
        final want = ratio >= 1
            ? 1.0
            : max(gateFloor, ratio * ratio).toDouble();
        gate += (want - gate) * (want > gate ? gateOpen : gateClose);
        xl *= gate;
        xr *= gate;
      }
      final sings = env * min(1.0, level * gate / singingLevel);
      duck += (sings - duck) * (sings > duck ? duckIn : duckOut);
      // Music.
      final pa = f * qa;
      var l = _read(a.data, a.frames, 0, pa);
      var r = _read(a.data, a.frames, 1, pa);
      final dl = dip.run(0, l), dr = dip.run(1, r);
      l = (l + (dl - l) * duck) * plan.gainA;
      r = (r + (dr - r) * duck) * plan.gainA;
      l += xl * env * plan.gainB;
      r += xr * env * plan.gainB;

      // Limiter: the gain the frame entering now needs; the frame leaving
      // the delay gets the smallest gain needed in the window ahead.
      final peak = max(l.abs(), r.abs());
      final needed = peak > ceiling ? ceiling / peak : 1.0;
      while (qLen > 0 && qVal[(qHead + qLen - 1) % qCap] >= needed) {
        qLen--;
      }
      qIdx[(qHead + qLen) % qCap] = n;
      qVal[(qHead + qLen) % qCap] = needed;
      qLen++;
      while (qIdx[qHead] <= n - look - 1) {
        qHead = (qHead + 1) % qCap;
        qLen--;
      }
      n++;
      final target = qVal[qHead];
      gain += (target - gain) * (target < gain ? attack : release);
      // Never more than the leaving frame itself allows.
      final g = min(gain, delayNeed[dPos]);
      final ol = delayL[dPos] * g, or = delayR[dPos] * g;
      delayL[dPos] = l;
      delayR[dPos] = r;
      delayNeed[dPos] = needed;
      dPos = (dPos + 1) % look;
      // 16 bits with a whisper of dither.
      final dither = (rnd.nextDouble() - rnd.nextDouble()) / 32768;
      out[i * 2] = ((ol.clamp(-1.0, 1.0) + dither) * 32767).round().clamp(
        -32768,
        32767,
      );
      out[i * 2 + 1] = ((or.clamp(-1.0, 1.0) + dither) * 32767).round().clamp(
        -32768,
        32767,
      );
    }
    // The first frames out are the limiter's empty delay: skip them so
    // the result is not shifted.
    var startAt = 0;
    if (written == 0) startAt = min(look, count);
    if (written == 0 && startAt >= count) {
      written += count;
      continue;
    }
    sink(Int16List.sublistView(out, startAt * 2, count * 2));
    written += count;
    final done = (f0 + count - first) / total;
    if (onProgress != null && done - lastReport >= 0.01) {
      lastReport = done;
      onProgress(done);
    }
  }
  // Flush what is still in the limiter's delay.
  final tail = Int16List(look * 2);
  for (var k = 0; k < look; k++) {
    final i = (dPos + k) % look;
    final g = min(gain, delayNeed[i]);
    tail[k * 2] = (delayL[i] * g * 32767).round().clamp(-32768, 32767);
    tail[k * 2 + 1] = (delayR[i] * g * 32767).round().clamp(-32768, 32767);
  }
  sink(tail);
  onProgress?.call(1);
}

/// WAV header for [frames] stereo 16-bit frames at [rate].
Uint8List wavHeader(int frames, {int rate = fusionRate}) {
  final dataBytes = frames * 4;
  final h = ByteData(44);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      h.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  h.setUint32(4, 36 + dataBytes, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, 2, Endian.little);
  h.setUint32(24, rate, Endian.little);
  h.setUint32(28, rate * 4, Endian.little);
  h.setUint16(32, 4, Endian.little);
  h.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  h.setUint32(40, dataBytes, Endian.little);
  return h.buffer.asUint8List();
}

/// Mixes the fusion to a WAV file in a background isolate. [onProgress]
/// gets 0..1 on the calling isolate.
Future<void> mixFusionToWav({
  required String pcmA,
  required int rateA,
  required String pcmB,
  required int rateB,
  required FusionPlan plan,
  required String outPath,
  double from = 0,
  double? length,
  void Function(double done)? onProgress,
}) async {
  final port = ReceivePort();
  final sub = port.listen((m) {
    if (m is double) onProgress?.call(m);
  });
  try {
    await _mixInIsolate(
      pcmA,
      rateA,
      pcmB,
      rateB,
      plan.toJson(),
      outPath,
      from,
      length,
      port.sendPort,
    );
  } finally {
    await sub.cancel();
    port.close();
  }
}

/// Its own function so the isolate's closure holds only these values (a
/// closure takes the variables of the whole function it is written in).
Future<void> _mixInIsolate(
  String pcmA,
  int rateA,
  String pcmB,
  int rateB,
  Map<String, dynamic> planJson,
  String outPath,
  double from,
  double? length,
  SendPort send,
) => Isolate.run(() {
  final a = StereoPcm.read(pcmA, rateA);
  final b = StereoPcm.read(pcmB, rateB);
  final p = FusionPlan.fromJson(planJson);
  final file = File(outPath).openSync(mode: FileMode.write);
  try {
    file.writeFromSync(Uint8List(44));
    var frames = 0;
    mixFusion(
      a: a,
      b: b,
      plan: p,
      from: from,
      length: length,
      sink: (chunk) {
        file.writeFromSync(
          chunk.buffer.asUint8List(chunk.offsetInBytes, chunk.lengthInBytes),
        );
        frames += chunk.length ~/ 2;
      },
      onProgress: send.send,
    );
    file.setPositionSync(0);
    file.writeFromSync(wavHeader(frames));
  } finally {
    file.closeSync();
  }
});
