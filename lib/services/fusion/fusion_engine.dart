import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'fusion_arrange.dart';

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

/// Where one song's sound is: its own decoded sound ([full], at
/// [fullRate]) and its parts (16-bit stereo raw at [fusionRate]).
class SongSources {
  const SongSources({
    required this.full,
    required this.fullRate,
    this.voice,
    this.music,
    this.drums,
  });

  final String full;
  final int fullRate;
  final String? voice, music, drums;
}

/// Plays [arr] into a 16-bit stereo WAV at [outPath], from [from] seconds
/// for [length] (to the end when null), in a background isolate.
Future<void> renderArrangementToWav({
  required Arrangement arr,
  required List<SongSources> sources,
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
    await _renderInIsolate(arr, sources, outPath, from, length, port.sendPort);
  } finally {
    await sub.cancel();
    port.close();
  }
}

Future<void> _renderInIsolate(
  Arrangement arr,
  List<SongSources> sources,
  String out,
  double from,
  double? length,
  SendPort progress,
) => Isolate.run(
  () => renderArrangementNow(
    arr: arr,
    sources: sources,
    outPath: out,
    from: from,
    length: length,
    onProgress: progress.send,
  ),
);

/// [renderArrangementToWav] in the calling isolate.
void renderArrangementNow({
  required Arrangement arr,
  required List<SongSources> sources,
  required String outPath,
  double from = 0,
  double? length,
  void Function(double done)? onProgress,
}) {
  const fs = fusionRate;
  final first = (max(0.0, from) * fs).round();
  final last = length == null
      ? (arr.duration * fs).round()
      : min((arr.duration * fs).round(), ((from + length) * fs).round());
  final total = max(1, last - first);
  final file = File(outPath).openSync(mode: FileMode.write);
  try {
    file.writeFromSync(wavHeader(total));
    final readers = [for (final s in sources) _Reader(s)];
    final clips = [...arr.clips]
      ..sort((a, b) => a.outStart.compareTo(b.outStart));
    // Clips rendered whole when first needed, forgotten once passed.
    final ready = <Clip, Float32List>{};
    final limiter = _Limiter();
    const block = 8192;
    final l = Float64List(block), r = Float64List(block);
    final out = Int16List(block * 2);
    final rnd = Random(7);
    var written = 0;
    var lastReport = -1.0;
    for (var f0 = first; f0 < last; f0 += block) {
      final count = min(block, last - f0);
      l.fillRange(0, count, 0);
      r.fillRange(0, count, 0);
      for (final c in clips) {
        final cs = (c.outStart * fs).round() - _pre(c);
        final ce = (c.end * fs).round() + _pre(c);
        if (ce <= f0 || cs >= f0 + count) continue;
        final buf = ready[c] ??= _renderClip(c, readers);
        final a = max(f0, cs), b = min(f0 + count, ce);
        for (var f = a; f < b; f++) {
          final j = (f - cs) * 2;
          if (j + 1 >= buf.length) break;
          l[f - f0] += buf[j];
          r[f - f0] += buf[j + 1];
        }
      }
      ready.removeWhere((c, _) => (c.end * fs).round() + _pre(c) <= f0 + count);
      for (var i = 0; i < count; i++) {
        limiter.push(l[i], r[i]);
        final dither = (rnd.nextDouble() - rnd.nextDouble()) / 32768;
        out[i * 2] = _s16(limiter.outL + dither);
        out[i * 2 + 1] = _s16(limiter.outR + dither);
      }
      // The limiter's delay: its first frames out are silence.
      final skip = written == 0 ? min(_Limiter.look, count) : 0;
      if (count > skip) {
        file.writeFromSync(
          out.buffer.asUint8List(skip * 4, (count - skip) * 4),
        );
      }
      written += count;
      final done = (f0 + count - first) / total;
      if (onProgress != null && done - lastReport >= 0.01) {
        lastReport = done;
        onProgress(done);
      }
    }
    // What is still in the limiter's delay.
    final tail = Int16List(_Limiter.look * 2);
    for (var k = 0; k < _Limiter.look; k++) {
      limiter.push(0, 0);
      tail[k * 2] = _s16(limiter.outL);
      tail[k * 2 + 1] = _s16(limiter.outR);
    }
    file.writeFromSync(tail.buffer.asUint8List());
    for (final rd in readers) {
      rd.close();
    }
    onProgress?.call(1);
  } finally {
    file.closeSync();
  }
}

int _s16(double v) => (v.clamp(-1.0, 1.0) * 32767).round().clamp(-32768, 32767);

/// Reads pieces of one song's files without loading them whole.
class _Reader {
  _Reader(this.src);
  final SongSources src;
  final _open = <String, RandomAccessFile>{};

  RandomAccessFile? _file(String? path) {
    if (path == null) return null;
    return _open[path] ??= File(path).openSync();
  }

  void close() {
    for (final f in _open.values) {
      f.closeSync();
    }
    _open.clear();
  }

  /// [frames] frames of [stem] at [fusionRate] from frame [start] (may be
  /// negative or past the end: silence there), as interleaved floats.
  Float32List read(Stem stem, int start, int frames) {
    switch (stem) {
      case Stem.full:
        if (src.fullRate == fusionRate) {
          return _raw(_file(src.full), start, frames, src.full);
        }
        // Another rate: read the span at its rate and resample.
        final q = src.fullRate / fusionRate;
        final s0 = (start * q).floor() - 2;
        final n = (frames * q).ceil() + 5;
        final raw = _raw(_file(src.full), s0, n, src.full);
        final out = Float32List(frames * 2);
        for (var i = 0; i < frames; i++) {
          final pos = (start + i) * q - s0;
          out[i * 2] = _cubic(raw, n, 0, pos);
          out[i * 2 + 1] = _cubic(raw, n, 1, pos);
        }
        return out;
      case Stem.voice:
        return _raw(_file(src.voice), start, frames, src.voice);
      case Stem.music:
        return _raw(_file(src.music ?? src.full), start, frames, src.music);
      case Stem.drums:
        return _raw(_file(src.drums), start, frames, src.drums);
      case Stem.harmony:
        final m = _raw(_file(src.music), start, frames, src.music);
        if (src.drums == null) return m;
        final d = _raw(_file(src.drums), start, frames, src.drums);
        for (var i = 0; i < m.length; i++) {
          m[i] -= d[i];
        }
        return m;
      case Stem.noise:
        final rnd = Random(start);
        final out = Float32List(frames * 2);
        for (var i = 0; i < out.length; i++) {
          out[i] = rnd.nextDouble() * 2 - 1;
        }
        return out;
    }
  }

  Float32List _raw(RandomAccessFile? f, int start, int frames, String? path) {
    final out = Float32List(max(0, frames) * 2);
    if (f == null || frames <= 0) return out;
    final total = f.lengthSync() ~/ 4;
    final a = max(0, start), b = min(total, start + frames);
    if (b <= a) return out;
    final bytes = Uint8List((b - a) * 4);
    f.setPositionSync(a * 4);
    var got = 0;
    while (got < bytes.length) {
      final n = f.readIntoSync(bytes, got);
      if (n <= 0) break;
      got += n;
    }
    final s = Int16List.view(bytes.buffer, 0, bytes.length ~/ 2);
    final o = (a - start) * 2;
    for (var i = 0; i < s.length; i++) {
      out[o + i] = s[i] / 32768;
    }
    return out;
  }
}

/// Cubic (Catmull-Rom) read of channel [ch] of interleaved [d] ([frames]
/// long) at fractional frame [pos].
double _cubic(Float32List d, int frames, int ch, double pos) {
  final i = pos.floor();
  final t = pos - i;
  double at(int k) => k < 0 || k >= frames ? 0.0 : d[k * 2 + ch];
  final p0 = at(i - 1), p1 = at(i), p2 = at(i + 1), p3 = at(i + 2);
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

/// Frames a clip's sound reaches before its start and after its end: its
/// fades are centred on its ends, so two clips that meet cross-fade (and
/// one piece of a song cut in two plays on unbroken).
int _pre(Clip c) => max(1, (c.fade / 2 * fusionRate).round());

/// One clip made into sound: its part of the song read (stretched,
/// pitched or slowed to a halt if asked), its gain, its echo and its
/// filters, from half a fade before its start to its end (echo included),
/// as interleaved floats.
Float32List _renderClip(Clip c, List<_Reader> readers) {
  const fs = fusionRate;
  final pre = _pre(c);
  final body = ((c.outEnd - c.outStart) * fs).round();
  if (body <= 0) return Float32List(0);
  final n = body + 2 * pre;
  final total = max(n, ((c.end - c.outStart) * fs).round() + 2 * pre);
  final out = Float32List(total * 2);
  final src0 = (c.srcStart * fs).round();
  final reader = c.song >= 0 ? readers[c.song] : readers.first;
  double timeAt(int i) => c.outStart + (i - pre) / fs;

  // 1. The sound itself.
  if (c.stem == Stem.noise) {
    final x = reader.read(Stem.noise, src0, n);
    out.setRange(0, n * 2, x);
  } else if ((c.speed - 1).abs() < 1e-4 && c.semitones == 0) {
    final stopFrom = c.stopAt == null
        ? n
        : (((c.stopAt! - c.outStart) * fs).round() + pre).clamp(0, n);
    final x = reader.read(c.stem, src0 - pre, stopFrom + 4);
    out.setRange(0, stopFrom * 2, x);
    if (stopFrom < n) {
      // A tape stop: the read speed falls from 1 to 0, the pitch with it.
      final len = n - stopFrom;
      final need = (len / 2).ceil() + 8;
      final y = reader.read(c.stem, src0 - pre + stopFrom - 2, need + 4);
      var pos = 2.0;
      for (var i = 0; i < len; i++) {
        final rate = max(0.0, 1 - i / (len - pre));
        out[(stopFrom + i) * 2] = _cubic(y, need + 4, 0, pos);
        out[(stopFrom + i) * 2 + 1] = _cubic(y, need + 4, 1, pos);
        pos += rate;
      }
    }
  } else {
    // Faster or slower, higher or lower: WSOLA to the right length at a
    // tempo of speed / pitch, then read at the pitch ratio.
    final pitch = pow(2, c.semitones / 12).toDouble();
    final mid = (n * pitch).ceil() + 4;
    final srcFrames = (n * c.speed).ceil() + _Wsola.n * 2;
    final x = reader.read(c.stem, src0 - (pre * c.speed).round(), srcFrames);
    final y = _Wsola.stretch(x, srcFrames, mid, c.speed / pitch);
    if (c.semitones == 0) {
      out.setRange(0, n * 2, y);
    } else {
      for (var i = 0; i < n; i++) {
        out[i * 2] = _cubic(y, mid, 0, i * pitch);
        out[i * 2 + 1] = _cubic(y, mid, 1, i * pitch);
      }
    }
  }

  // 2. Gain over time and short fades at the ends.
  final fade = 2 * pre;
  for (var i = 0; i < n; i++) {
    var g = c.gain.at(timeAt(i));
    if (i < fade) g *= i / fade;
    if (n - i < fade) g *= (n - i) / fade;
    out[i * 2] *= g;
    out[i * 2 + 1] *= g;
  }

  // 3. Echo: from echoAt the sound also goes into a delay that repeats,
  // each time softer and darker, until the clip's tail is over.
  if (c.echoAt != null && c.echoDelay > 0) {
    final d = max(1, (c.echoDelay * fs).round());
    final sendFrom = (((c.echoAt! - c.outStart) * fs).round() + pre).clamp(
      0,
      n,
    );
    final line = Float64List(d * 2);
    var lp0 = 0.0, lp1 = 0.0;
    const feedback = 0.5, wet = 0.7;
    final dark = 1 - exp(-2 * pi * 3500 / fs);
    var p = 0;
    for (var i = sendFrom; i < total; i++) {
      final inL = i < n ? out[i * 2] : 0.0;
      final inR = i < n ? out[i * 2 + 1] : 0.0;
      final dl = line[p * 2], dr = line[p * 2 + 1];
      lp0 += (dl - lp0) * dark;
      lp1 += (dr - lp1) * dark;
      // Ping-pong: each repeat changes side.
      line[p * 2] = inR + lp1 * feedback;
      line[p * 2 + 1] = inL + lp0 * feedback;
      out[i * 2] = (i < n ? inL : 0) + dl * wet;
      out[i * 2 + 1] = (i < n ? inR : 0) + dr * wet;
      p = (p + 1) % d;
    }
    // The tail fades to nothing.
    final tailLen = total - n;
    for (var i = 0; i < tailLen; i++) {
      final g = 1 - i / tailLen;
      out[(n + i) * 2] *= g * g;
      out[(n + i) * 2 + 1] *= g * g;
    }
  }

  // 4. Filters, their cut-off moving over time.
  for (final (env, high) in [(c.highPass, true), (c.lowPass, false)]) {
    if (env == null) continue;
    final f = _Biquad();
    for (var i = 0; i < total; i++) {
      if (i % 64 == 0) {
        final hz = env.at(timeAt(i)).clamp(10.0, fs * 0.45);
        f.set(hz, high, fs.toDouble());
      }
      out[i * 2] = f.run(0, out[i * 2]);
      out[i * 2 + 1] = f.run(1, out[i * 2 + 1]);
    }
  }
  return out;
}

/// A second-order filter (RBJ cookbook) whose cut-off can move.
class _Biquad {
  double b0 = 1, b1 = 0, b2 = 0, a1 = 0, a2 = 0;
  final _x1 = Float64List(2), _x2 = Float64List(2);
  final _y1 = Float64List(2), _y2 = Float64List(2);

  void set(double f, bool high, double fs) {
    const q = 0.7071;
    final w = 2 * pi * f / fs, c = cos(w), al = sin(w) / (2 * q);
    final a0 = 1 + al;
    if (high) {
      b0 = (1 + c) / 2 / a0;
      b1 = -(1 + c) / a0;
      b2 = (1 + c) / 2 / a0;
    } else {
      b0 = (1 - c) / 2 / a0;
      b1 = (1 - c) / a0;
      b2 = (1 - c) / 2 / a0;
    }
    a1 = -2 * c / a0;
    a2 = (1 - al) / a0;
  }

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

/// Time-stretch keeping the pitch: grains of 46 ms laid every 23 ms where
/// the new tempo wants them, each nudged (up to ±6 ms) to where it best
/// continues the one before.
class _Wsola {
  static const n = 2048;
  static const hop = n ~/ 2;
  static const search = 256;

  /// [outFrames] frames from [x] ([frames] long), reading [rate] source
  /// frames per output frame.
  static Float32List stretch(
    Float32List x,
    int frames,
    int outFrames,
    double rate,
  ) {
    final win = Float64List(n);
    for (var i = 0; i < n; i++) {
      win[i] = 0.5 - 0.5 * cos(2 * pi * i / n);
    }
    final acc = Float64List((outFrames + n) * 2);
    double? prev;
    for (var at = 0; at < outFrames; at += hop) {
      var start = at * rate;
      if (prev != null) {
        final natural = prev + hop;
        double corr(int d) {
          var c = 0.0;
          for (var j = 0; j < n ~/ 2; j += 8) {
            final ia = (natural + j).round(), ib = (start + d + j).round();
            if (ia < 0 || ib < 0 || ia >= frames || ib >= frames) continue;
            c += (x[ia * 2] + x[ia * 2 + 1]) * (x[ib * 2] + x[ib * 2 + 1]);
          }
          return c;
        }

        var best = 0;
        var bestCorr = corr(0);
        for (var d = -search; d <= search; d += 4) {
          if (d == 0) continue;
          final c = corr(d);
          if (c > bestCorr * 1.0001 + 1e-6) {
            bestCorr = c;
            best = d;
          }
        }
        start += best;
      }
      prev = start;
      final s = start.round();
      for (var j = 0; j < n; j++) {
        final k = s + j;
        if (k < 0 || k >= frames) continue;
        acc[(at + j) * 2] += win[j] * x[k * 2];
        acc[(at + j) * 2 + 1] += win[j] * x[k * 2 + 1];
      }
    }
    final out = Float32List(outFrames * 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = acc[i];
    }
    return out;
  }
}

/// Peaks kept under -0.5 dBFS with 5 ms of look-ahead: the frame leaving
/// the delay gets the smallest gain any frame in the window ahead needs.
class _Limiter {
  static const look = 221;
  static const ceiling = 0.944;
  final _dl = Float64List(look), _dr = Float64List(look);
  final _need = Float64List(look)..fillRange(0, look, 1);
  var _pos = 0;
  static const _cap = look + 2;
  final _qi = Int64List(_cap), _qv = Float64List(_cap);
  var _qh = 0, _ql = 0, _n = 0;
  var _gain = 1.0;
  final _attack = 1 - exp(-1 / (0.0015 * fusionRate));
  final _release = 1 - exp(-1 / (0.12 * fusionRate));
  double outL = 0, outR = 0;

  void push(double l, double r) {
    final peak = max(l.abs(), r.abs());
    final needed = peak > ceiling ? ceiling / peak : 1.0;
    while (_ql > 0 && _qv[(_qh + _ql - 1) % _cap] >= needed) {
      _ql--;
    }
    _qi[(_qh + _ql) % _cap] = _n;
    _qv[(_qh + _ql) % _cap] = needed;
    _ql++;
    while (_qi[_qh] <= _n - look - 1) {
      _qh = (_qh + 1) % _cap;
      _ql--;
    }
    _n++;
    final target = _qv[_qh];
    _gain += (target - _gain) * (target < _gain ? _attack : _release);
    final g = min(_gain, _need[_pos]);
    outL = _dl[_pos] * g;
    outR = _dr[_pos] * g;
    _dl[_pos] = l;
    _dr[_pos] = r;
    _need[_pos] = needed;
    _pos = (_pos + 1) % look;
  }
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
