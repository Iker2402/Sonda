import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'fusion_engine.dart' show wavHeader;
import 'mashup_analysis.dart';
import 'mashup_fx.dart';
import 'mashup_plan.dart';
import 'stretch.dart';

/// One song's parts on disk (16-bit stereo raw at 44.1 kHz) and its map.
class MashupSource {
  MashupSource({
    required this.voicePath,
    required this.musicPath,
    required this.drumsPath,
    required this.map,
  });
  final String voicePath, musicPath, drumsPath;
  final MashupMap map;
}

/// Mixes [plan] into a 16-bit stereo WAV at [outPath], in its own isolate.
/// False if [cancelMark] appeared. [busDir]: also writes each bus (voice,
/// drums, music, effects) there, for tests.
Future<bool> renderMashup({
  required List<MashupSource> songs,
  required MashupPlan plan,
  required String outPath,
  String? cancelMark,
  String? busDir,
  void Function(double done)? onProgress,
}) async {
  final port = ReceivePort();
  final sub = port.listen((m) {
    if (m is double) onProgress?.call(m);
  });
  try {
    return await _renderInIsolate(
      songs,
      plan,
      outPath,
      cancelMark,
      busDir,
      port.sendPort,
      dspLibPath,
    );
  } finally {
    await sub.cancel();
    port.close();
  }
}

// In a function of its own: a closure takes every variable of the function
// it is written in, and [renderMashup]'s callback (the UI's) cannot go to
// another isolate.
Future<bool> _renderInIsolate(
  List<MashupSource> songs,
  MashupPlan plan,
  String outPath,
  String? cancelMark,
  String? busDir,
  SendPort send,
  String? lib,
) => Isolate.run(() {
  dspLibPath = lib;
  return renderMashupNow(
    songs: songs,
    plan: plan,
    outPath: outPath,
    cancelMark: cancelMark,
    busDir: busDir,
    onProgress: send.send,
  );
});

const _sr = fxRate;
const _pre = 0.08, _post = 0.25; // seconds read around each part

/// [renderMashup] in the calling isolate.
bool renderMashupNow({
  required List<MashupSource> songs,
  required MashupPlan plan,
  required String outPath,
  String? cancelMark,
  String? busDir,
  void Function(double done)? onProgress,
}) {
  bool cancelled() => cancelMark != null && File(cancelMark).existsSync();
  final l = plan.barSec;
  final total = plan.totalBars;
  final n = ((total * l + 4) * _sr).round();
  List<Float32List> bus() => [Float32List(n), Float32List(n)];
  final voc = bus(), drums = bus(), harm = bus(), fx = bus();
  final readers = [for (final s in songs) _Parts(s)];
  try {
    // Same loudness for both songs.
    final loud = [for (final r in readers) r.loudness()];
    final songGain = [1.0, loud[1] > 0 ? loud[0] / loud[1] : 1.0];
    final layersTotal = plan.slots.fold<int>(0, (t, s) => t + s.layers.length);
    var layersDone = 0;
    var o = 0;
    for (final slot in plan.slots) {
      final nb = slot.bars;
      final t0 = o * l;
      final dur = nb * l;
      for (final MapEntry(key: layer, value: src) in slot.layers.entries) {
        if (cancelled()) return false;
        final map = songs[src.song].map;
        final bars = map.bars;
        final srcBars = max(1, (nb / plan.mult(src.song)).round());
        var a = src.bar;
        if (a + srcBars >= bars.length) a = max(0, bars.length - 1 - srcBars);
        final part = switch (layer) {
          MashupLayer.vocals || MashupLayer.vocals2 => _Part.voice,
          MashupLayer.drums => _Part.drums,
          MashupLayer.harmony => _Part.harmony,
        };
        final (y, lead) = _layerAudio(
          readers[src.song],
          part,
          bars,
          a,
          srcBars,
          dur,
          plan.shift[src.song].toDouble(),
          songGain[src.song],
          map.steady,
        );
        final len = y[0].length;
        final env = Float32List(len)..fillRange(0, len, 1);
        // Fade in over the pre-roll, out over the tail.
        final fi = max(1, lead);
        for (var i = 0; i < min(fi, len); i++) {
          final t = i / fi;
          env[i] = t * t;
        }
        final body = lead + (dur * _sr).round();
        if (len > body) {
          final fo = len - body;
          for (var i = body; i < len; i++) {
            final t = 1 - (i - body) / fo;
            env[i] = t * t;
          }
        }
        int at(double bars) => lead + (bars * l * _sr).round();
        final isVoice = part == _Part.voice;
        if (layer == MashupLayer.drums && slot.drumsFrom != null) {
          final k = at(slot.drumsFrom!.toDouble());
          for (var i = 0; i < min(k, len); i++) {
            env[i] = 0;
          }
          for (var i = k; i < min(len, k + 2000); i++) {
            env[i] *= (i - k) / 2000;
          }
        }
        if (layer == MashupLayer.drums && slot.drumsUntil != null) {
          for (var i = at(slot.drumsUntil!.toDouble()); i < len; i++) {
            env[i] = 0;
          }
        }
        if (layer == MashupLayer.drums && slot.build) {
          // The drums stop for the last two beats.
          for (var i = at(nb - 0.5); i < min(body, len); i++) {
            env[i] = 0;
          }
        }
        if (slot.answer && isVoice) {
          // Each voice takes every other two-bar line.
          final mine = layer == MashupLayer.vocals ? 0 : 1;
          for (var q = 0; q < nb; q += 2) {
            if ((q ~/ 2) % 2 == mine) continue;
            for (var i = at(q.toDouble()); i < min(len, at(q + 2.0)); i++) {
              env[i] = 0;
            }
          }
        }
        if (slot.fade) {
          for (var i = lead; i < len; i++) {
            env[i] *= pow(1 - (i - lead) / (len - lead), 1.5).toDouble();
          }
        }
        final target = switch (part) {
          _Part.voice => voc,
          _Part.drums => drums,
          _Part.harmony => harm,
        };
        final start = (t0 * _sr).round() - lead;
        for (var c = 0; c < 2; c++) {
          final d = target[c], s = y[c];
          for (var i = max(0, -start); i < len && start + i < n; i++) {
            d[start + i] += s[i] * env[i];
          }
        }
        // Vocal throw: the last beat echoes into the next part.
        if (isVoice && !slot.answer) {
          final k = at(nb - 0.25);
          final dl = (0.75 * l / 4 * _sr).round();
          for (var r = 1; r <= 4; r++) {
            final g = pow(0.45, r).toDouble();
            for (var i = k; i < min(body, len); i++) {
              final p = start + i + r * dl;
              if (p < 0 || p >= n) continue;
              for (var c = 0; c < 2; c++) {
                fx[c][p] += y[c][i] * env[i] * g;
              }
            }
          }
        }
        layersDone++;
        onProgress?.call(0.85 * layersDone / layersTotal);
      }
      // Transitions into the next part.
      if (slot.riser || slot.build) {
        final nbr = slot.riser ? 2 : 1;
        final r0 = ((t0 + (nb - nbr) * l) * _sr).round();
        final r1 = min(n, ((t0 + nb * l) * _sr).round());
        _riser(fx, r0, r1, slot.riser ? 0.06 : 0.03);
      }
      if (slot.introSweep) {
        final r0 = (t0 * _sr).round(), r1 = min(n, ((t0 + dur) * _sr).round());
        for (final b in [harm, drums]) {
          final f = Biquad.lowPass(350);
          for (var s = r0; s < r1; s += 2048) {
            final x = (s - r0) / (r1 - r0);
            f.setFrequency(min(18000.0, 350 * pow(50, pow(x, 1.5)).toDouble()));
            f.run(b, s, min(r1, s + 2048));
          }
        }
      }
      o += nb;
    }
    // A low hit on the first beat of each chorus.
    final boomLen = (0.6 * _sr).round();
    final boom = Float32List(boomLen);
    for (var i = 0; i < boomLen; i++) {
      final t = i / _sr;
      boom[i] = sin(2 * pi * (45 + 60 * exp(-t * 18)) * t) * exp(-t * 6) * 0.25;
    }
    o = 0;
    for (final slot in plan.slots) {
      if (slot.impact) {
        final p0 = (o * l * _sr).round();
        for (var i = 0; i < boomLen && p0 + i < n; i++) {
          fx[0][p0 + i] += boom[i];
          fx[1][p0 + i] += boom[i];
        }
      }
      o += slot.bars;
    }
    if (cancelled()) return false;
    if (busDir != null) {
      _writeBuses(busDir, {
        'vocals': voc,
        'drums': drums,
        'harmony': harm,
        'fx': fx,
      });
    }

    // The voice: cleaned, compressed and set in a room.
    Biquad.highPass(110).run(voc);
    compress(voc, thresholdDb: -22, ratio: 3, attackMs: 5, releaseMs: 120);
    gain(voc, pow(10, 2 / 20).toDouble());
    final send = [
      for (var c = 0; c < 2; c++)
        Float32List.fromList([
          for (var i = 0; i < n; i++) voc[c][i] + 0.6 * fx[c][i],
        ]),
    ];
    final room = reverb(send);
    Biquad.highPass(250).run(room);
    Biquad.lowPass(8000).run(room);
    onProgress?.call(0.92);
    // The chords step back a little while the voice sings (not the bass).
    final duck = _duck(voc);
    final lows = [Float32List.fromList(harm[0]), Float32List.fromList(harm[1])];
    Biquad.lowPass(150).run(lows);
    final mix = bus();
    for (var c = 0; c < 2; c++) {
      final m = mix[c], h = harm[c], lo = lows[c];
      for (var i = 0; i < n; i++) {
        m[i] =
            voc[c][i] +
            lo[i] +
            (h[i] - lo[i]) * duck[i] +
            drums[c][i] +
            0.8 * fx[c][i] +
            0.16 * room[c][i];
      }
    }
    compress(mix, thresholdDb: -16, ratio: 2, attackMs: 15, releaseMs: 200);
    final lufs = loudness(mix);
    gain(mix, pow(10, (-11 - lufs) / 20).toDouble());
    limit(mix);
    onProgress?.call(0.97);
    // Cut after the last echo, with a short fade.
    final end = min(n, ((total * l + 2.5) * _sr).round());
    final fade = (1.5 * _sr).round();
    final out = Int16List(end * 2);
    for (var i = 0; i < end; i++) {
      final g = i >= end - fade ? (end - i) / fade : 1.0;
      out[2 * i] = (mix[0][i] * g * 32767).round().clamp(-32768, 32767);
      out[2 * i + 1] = (mix[1][i] * g * 32767).round().clamp(-32768, 32767);
    }
    final f = File(outPath).openSync(mode: FileMode.write);
    try {
      f.writeFromSync(wavHeader(end, rate: _sr));
      f.writeFromSync(out.buffer.asUint8List());
    } finally {
      f.closeSync();
    }
    onProgress?.call(1);
    return true;
  } finally {
    for (final r in readers) {
      r.close();
    }
  }
}

enum _Part { voice, drums, harmony }

/// Reads stretches of one song's parts; the music without its drums is the
/// harmony.
class _Parts {
  _Parts(this.src)
    : _voice = File(src.voicePath).openSync(),
      _music = File(src.musicPath).openSync(),
      _drums = File(src.drumsPath).openSync();
  final MashupSource src;
  final RandomAccessFile _voice, _music, _drums;

  int get frames =>
      min(_voice.lengthSync(), min(_music.lengthSync(), _drums.lengthSync())) ~/
      4;

  Int16List _read(RandomAccessFile f, int from, int count) {
    final out = Int16List(count * 2);
    if (count <= 0) return out;
    f.setPositionSync(from * 4);
    f.readIntoSync(out.buffer.asUint8List());
    return out;
  }

  /// Frames [from]..[from]+[count] of [part] as floats, one list a channel.
  List<Float32List> read(_Part part, int from, int count, double g) {
    final out = [Float32List(count), Float32List(count)];
    final a = max(0, from), b = min(frames, from + count);
    if (b <= a) return out;
    final skip = a - from;
    final s = g / 32768;
    if (part == _Part.harmony) {
      final m = _read(_music, a, b - a), d = _read(_drums, a, b - a);
      for (var i = 0; i < b - a; i++) {
        out[0][skip + i] = (m[2 * i] - d[2 * i]) * s;
        out[1][skip + i] = (m[2 * i + 1] - d[2 * i + 1]) * s;
      }
    } else {
      final v = _read(part == _Part.voice ? _voice : _drums, a, b - a);
      for (var i = 0; i < b - a; i++) {
        out[0][skip + i] = v[2 * i] * s;
        out[1][skip + i] = v[2 * i + 1] * s;
      }
    }
    return out;
  }

  /// RMS of the whole song (voice and music), on every 8th frame.
  double loudness() {
    final n = frames;
    var sum = 0.0;
    var count = 0;
    const block = 1 << 16;
    for (var a = 0; a < n; a += block) {
      final c = min(block, n - a);
      final v = _read(_voice, a, c), m = _read(_music, a, c);
      for (var i = 0; i < c; i += 8) {
        final l = (v[2 * i] + m[2 * i]) / 32768;
        final r = (v[2 * i + 1] + m[2 * i + 1]) / 32768;
        sum += l * l + r * r;
        count += 2;
      }
    }
    return count > 0 ? sqrt(sum / count) : 0;
  }

  void close() {
    _voice.closeSync();
    _music.closeSync();
    _drums.closeSync();
  }
}

/// Source bars [a]..[a]+[nsrc] of a part, stretched onto [dur] seconds with
/// the downbeats on the grid, and where the first downbeat lands. Steady
/// songs are stretched in one piece; songs that drift, bar by bar, joined
/// with short crossfades on the bar lines.
(List<Float32List>, int) _layerAudio(
  _Parts parts,
  _Part part,
  List<double> bars,
  int a,
  int nsrc,
  double dur,
  double semis,
  double g,
  bool steady,
) {
  final formants = part == _Part.voice;
  final transpose = part == _Part.drums ? 0.0 : semis;
  if (steady) {
    final s0 = bars[a], s1 = bars[min(a + nsrc, bars.length - 1)];
    final f = (s1 - s0) / dur;
    final i0 = max(0, ((s0 - _pre) * _sr).round());
    final i1 = ((s1 + _post) * _sr).round();
    final x = parts.read(part, i0, i1 - i0, g);
    final outFrames = ((i1 - i0) / f).round();
    final y = stretchChannels(
      x,
      outFrames,
      semitones: transpose,
      formants: formants,
    );
    return (y, ((s0 - i0 / _sr) / f * _sr).round());
  }
  final per = dur / nsrc;
  final lead = (_pre * _sr).round();
  final n = lead + (dur * _sr).round() + (_post * 1.5 * _sr).round();
  final out = [Float32List(n), Float32List(n)];
  final xf = (0.015 * _sr).round();
  for (var k = 0; k < nsrc; k++) {
    if (a + k + 1 >= bars.length) break;
    final s0 = bars[a + k], s1 = bars[a + k + 1];
    final f = (s1 - s0) / per;
    final i0 = max(0, ((s0 - _pre) * _sr).round());
    final i1 = ((s1 + _post) * _sr).round();
    final x = parts.read(part, i0, i1 - i0, g);
    final y = stretchChannels(
      x,
      ((i1 - i0) / f).round(),
      semitones: transpose,
      formants: formants,
    );
    final len = y[0].length;
    final ylead = ((s0 - i0 / _sr) / f * _sr).round();
    final at = lead + (k * per * _sr).round();
    final w = Float32List(len)..fillRange(0, len, 1);
    if (k > 0) {
      for (var i = 0; i < len; i++) {
        if (i < ylead - xf) {
          w[i] = 0;
        } else if (i < ylead + xf) {
          w[i] = (i - (ylead - xf)) / (2 * xf);
        }
      }
    } else {
      for (var i = 0; i < min(ylead, len); i++) {
        final t = i / ylead;
        w[i] = t * t;
      }
    }
    if (k < nsrc - 1) {
      final c = ylead + (per * _sr).round();
      for (var i = max(0, c - xf); i < len; i++) {
        w[i] *= i < c + xf ? 1 - (i - (c - xf)) / (2 * xf) : 0;
      }
    }
    final b0 = at - ylead;
    for (var ch = 0; ch < 2; ch++) {
      for (var i = max(0, -b0); i < len && b0 + i < n; i++) {
        out[ch][b0 + i] += y[ch][i] * w[i];
      }
    }
  }
  return (out, lead);
}

/// Rising noise (a high pass sweeping up) over [r0]..[r1].
void _riser(List<Float32List> fx, int r0, int r1, double level) {
  if (r1 <= r0) return;
  final rnd = Random(1);
  final len = r1 - r0;
  final noise = [Float32List(len), Float32List(len)];
  for (var c = 0; c < 2; c++) {
    for (var i = 0; i < len; i++) {
      // Roughly normal: the sum of three uniforms.
      noise[c][i] =
          (rnd.nextDouble() + rnd.nextDouble() + rnd.nextDouble() - 1.5) * 2;
    }
  }
  final f = Biquad.highPass(300);
  for (var s = 0; s < len; s += 2048) {
    f.setFrequency(min(15000.0, 300 * pow(40, s / len).toDouble()));
    f.run(noise, s, min(len, s + 2048));
  }
  for (var i = 0; i < len; i++) {
    final t = i / len;
    final g = t * t * level;
    fx[0][r0 + i] += noise[0][i] * g;
    fx[1][r0 + i] += noise[1][i] * g;
  }
}

/// How much the chords give way to the voice, sample by sample (0.7..1).
Float32List _duck(List<Float32List> v) {
  final n = v[0].length;
  const w = 2205;
  final out = Float32List(n);
  final pw = Float64List(n + 1);
  for (var i = 0; i < n; i++) {
    pw[i + 1] = pw[i] + 0.5 * (v[0][i] * v[0][i] + v[1][i] * v[1][i]);
  }
  final env = Float32List(n);
  for (var i = 0; i < n; i++) {
    final a = max(0, i - w ~/ 2), b = min(n, i + w ~/ 2 + 1);
    env[i] = sqrt((pw[b] - pw[a]) / w);
  }
  final sample = [for (var i = 0; i < n; i += 97) env[i]]..sort();
  final top =
      (sample.isEmpty
          ? 0.0
          : sample[(sample.length * 0.98).floor().clamp(
              0,
              sample.length - 1,
            )]) +
      1e-9;
  for (var i = 0; i < n; i++) {
    out[i] = 1 - 0.3 * min(1.0, env[i] / top);
  }
  return out;
}

void _writeBuses(String dir, Map<String, List<Float32List>> buses) {
  Directory(dir).createSync(recursive: true);
  for (final MapEntry(:key, :value) in buses.entries) {
    final n = value[0].length;
    final pcm = Int16List(n * 2);
    for (var i = 0; i < n; i++) {
      pcm[2 * i] = (value[0][i] * 16384).round().clamp(-32768, 32767);
      pcm[2 * i + 1] = (value[1][i] * 16384).round().clamp(-32768, 32767);
    }
    final f = File('$dir/$key.wav').openSync(mode: FileMode.write);
    f.writeFromSync(wavHeader(n, rate: _sr));
    f.writeFromSync(pcm.buffer.asUint8List());
    f.closeSync();
  }
}
