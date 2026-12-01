import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import '../spectrum.dart' show fft;
import 'fusion_engine.dart' show StereoPcm;
import 'ort.dart';
import 'stem_stats.dart';

/// Demucs v4 (HT-Demucs, MIT licence) splits a song into drums, bass,
/// vocals and everything else, far cleaner than Spleeter. The model file is
/// the export with the spectrogram outside the network (input 1: the
/// waveform, input 2: its spectrogram; output 1: the spectral branch,
/// output 2: the waveform branch): the transforms are done here, which
/// keeps the model at 170 MB.
///
/// Reads the song (16-bit stereo raw at [rate], or WAV) and writes, as
/// they are finished, the voice to [voicePath], the rest (drums, bass and
/// chords) to [musicPath] and the drums alone to [drumsPath], 16-bit
/// stereo at 44.1 kHz: the same parts as the other separators, plus the
/// drums. Runs in its own isolate. Null if [cancelMark] appeared.
Future<StemStats?> separateDemucs({
  required String modelPath,
  required String pcmPath,
  required int rate,
  required String voicePath,
  required String musicPath,
  required String drumsPath,
  String? cancelMark,
  int threads = 4,
  bool gpu = false,
  void Function(double done)? onProgress,
}) async {
  if (gpu) {
    try {
      return await _separateDemucsOnce(
        modelPath: modelPath,
        pcmPath: pcmPath,
        rate: rate,
        voicePath: voicePath,
        musicPath: musicPath,
        drumsPath: drumsPath,
        cancelMark: cancelMark,
        threads: threads,
        onProgress: onProgress,
        gpu: true,
      );
    } catch (e) {
      // The card could not (an old driver, too little memory): the
      // processor does it, as before.
      stderr.writeln(
        'Demucs en la tarjeta gráfica: $e; sigue en el procesador',
      );
    }
  }
  return _separateDemucsOnce(
    modelPath: modelPath,
    pcmPath: pcmPath,
    rate: rate,
    voicePath: voicePath,
    musicPath: musicPath,
    drumsPath: drumsPath,
    cancelMark: cancelMark,
    threads: threads,
    onProgress: onProgress,
  );
}

/// One attempt of [separateDemucs], on the card or on the processor.
Future<StemStats?> _separateDemucsOnce({
  required String modelPath,
  required String pcmPath,
  required int rate,
  required String voicePath,
  required String musicPath,
  required String drumsPath,
  String? cancelMark,
  int threads = 4,
  bool gpu = false,
  void Function(double done)? onProgress,
}) async {
  final port = ReceivePort();
  final sub = port.listen((m) {
    if (m is double) onProgress?.call(m);
  });
  try {
    final j = await _inIsolate(
      modelPath,
      pcmPath,
      rate,
      [voicePath, musicPath, drumsPath],
      cancelMark,
      threads,
      gpu,
      port.sendPort,
    );
    return j == null ? null : StemStats.fromJson(j);
  } finally {
    await sub.cancel();
    port.close();
  }
}

Future<Map<String, dynamic>?> _inIsolate(
  String model,
  String pcm,
  int rate,
  List<String> outs,
  String? cancel,
  int threads,
  bool gpu,
  SendPort progress,
) => Isolate.run(
  () => separateDemucsNow(
    modelPath: model,
    pcm: StereoPcm.read(pcm, rate),
    voicePath: outs[0],
    musicPath: outs[1],
    drumsPath: outs[2],
    cancelMark: cancel,
    threads: threads,
    gpu: gpu,
    onProgress: progress.send,
  )?.toJson(),
);

const demucsRate = 44100;
const _seg = 343980; // 7.8 s: the length the model was exported for
const _nfft = 4096, _hop = 1024;
const _bins = _nfft ~/ 2; // the model drops the last bin
final _frames = (_seg / _hop).ceil(); // 336
const _overlap = 0.25;

/// [separateDemucs] in the calling isolate.
StemStats? separateDemucsNow({
  required String modelPath,
  required StereoPcm pcm,
  required String voicePath,
  required String musicPath,
  required String drumsPath,
  String? cancelMark,
  int threads = 4,
  bool gpu = false,
  void Function(double done)? onProgress,
}) {
  if (pcm.rate != demucsRate) pcm = resampleStereo(pcm, demucsRate);
  final model = OrtModel.load(modelPath, threads: threads, gpu: gpu);
  final paths = [voicePath, musicPath, drumsPath];
  final outs = <RandomAccessFile>[];
  var ok = false;
  try {
    for (final path in paths) {
      File(path).parent.createSync(recursive: true);
      outs.add(File(path).openSync(mode: FileMode.write));
    }
    final n = pcm.frames;
    final d = pcm.data;
    // Like Demucs: the whole song normalised by the mean and spread of its
    // mono mix, and the parts scaled back at the end.
    var sum = 0.0, sum2 = 0.0;
    for (var i = 0; i < n; i++) {
      final m = (d[2 * i] + d[2 * i + 1]) / 65536;
      sum += m;
      sum2 += m * m;
    }
    final mean = n > 0 ? sum / n : 0.0;
    final std = n > 1 ? sqrt(max(0.0, sum2 / n - mean * mean)) + 1e-8 : 1.0;

    final stride = ((1 - _overlap) * _seg).toInt();
    final keep = _seg - stride; // samples shared with the next chunk
    // Triangle weights (Demucs' transition_power 1).
    final w = Float64List(_seg);
    for (var i = 0; i < _seg; i++) {
      w[i] = i < _seg ~/ 2 ? (i + 1) / (_seg ~/ 2) : (_seg - i) / (_seg ~/ 2);
    }
    // The part of the previous chunk under this one, already weighted.
    final pend = List.generate(4, (_) => Float64List(2 * keep));
    var havePend = false;
    final x = Float32List(2 * _seg);
    final chunks = n <= _seg ? 1 : ((n - _seg) / stride).ceil() + 1;
    // Statistics, as the other separators give them.
    final step = (stemStepSec * demucsRate).round();
    final levels = Float32List(n ~/ step + 2);
    var stepIdx = 0, stepFill = 0;
    var stepAcc = 0.0, musicEnergy = 0.0;
    for (var c = 0; c < chunks; c++) {
      if (cancelMark != null && File(cancelMark).existsSync()) return null;
      final off = c * stride;
      final len = min(_seg, n - off);
      x.fillRange(0, x.length, 0);
      for (var i = 0; i < len; i++) {
        x[i] = ((d[2 * (off + i)] / 32768) - mean) / std;
        x[_seg + i] = ((d[2 * (off + i) + 1] / 32768) - mean) / std;
      }
      final y = _segment(model, x); // [4][2][_seg]: drums, bass, other, vocals
      final last = c == chunks - 1;
      // Final samples: from off to off + stride (or to the end).
      final upto = last ? len : min(stride, len);
      final parts = List.generate(4, (_) => Float64List(2 * upto));
      for (var s = 0; s < 4; s++) {
        for (var i = 0; i < upto; i++) {
          for (var ch = 0; ch < 2; ch++) {
            var v = y[s][ch][i];
            if (havePend && i < keep) {
              v = (pend[s][ch * keep + i] + v * w[i]) / (w[i + stride] + w[i]);
            }
            parts[s][2 * i + ch] = v * std + mean / 4;
          }
        }
        if (!last) {
          for (var ch = 0; ch < 2; ch++) {
            for (var i = 0; i < keep; i++) {
              pend[s][ch * keep + i] = i + stride < len
                  ? y[s][ch][i + stride] * w[i + stride]
                  : 0;
            }
          }
        }
      }
      final voice = Int16List(2 * upto), music = Int16List(2 * upto);
      final drums = Int16List(2 * upto);
      for (var i = 0; i < 2 * upto; i++) {
        final v = parts[3][i], dr = parts[0][i];
        final m = dr + parts[1][i] + parts[2][i];
        voice[i] = _s16(v);
        music[i] = _s16(m);
        drums[i] = _s16(dr);
        musicEnergy += m * m / 2;
      }
      for (var i = 0; i < upto; i++) {
        final mono = (parts[3][2 * i] + parts[3][2 * i + 1]) * 0.5;
        stepAcc += mono * mono;
        if (++stepFill == step) {
          levels[stepIdx++] = sqrt(stepAcc / step);
          stepAcc = 0;
          stepFill = 0;
        }
      }
      outs[0].writeFromSync(voice.buffer.asUint8List());
      outs[1].writeFromSync(music.buffer.asUint8List());
      outs[2].writeFromSync(drums.buffer.asUint8List());
      havePend = true;
      onProgress?.call((c + 1) / chunks);
    }
    if (stepFill > 0 && stepIdx < levels.length) {
      levels[stepIdx++] = sqrt(stepAcc / stepFill);
    }
    final used = Float32List.fromList(levels.sublist(0, stepIdx));
    final sorted = Float32List.fromList(used)..sort();
    final p90 = sorted.isEmpty
        ? 0.0
        : sorted[(sorted.length * 0.9).floor().clamp(0, sorted.length - 1)];
    ok = true;
    return StemStats(
      frames: n,
      voiceLevel: used,
      voiceDb: sorted.isEmpty ? -90 : 20 * log(p90 + 1e-9) / ln10,
      musicDb: 10 * log(musicEnergy / max(1, n) + 1e-12) / ln10,
    );
  } finally {
    model.close();
    for (final f in outs) {
      f.closeSync();
    }
    if (!ok) {
      for (final path in paths) {
        try {
          File(path).deleteSync();
        } catch (_) {}
      }
    }
  }
}

int _s16(double v) => (v.clamp(-1.0, 1.0) * 32767).round();

/// [p] at [rate] (windowed sinc, 32 taps, cut just under the lower
/// Nyquist).
StereoPcm resampleStereo(StereoPcm p, int rate) {
  final from = p.rate;
  if (from == rate) return p;
  final n = p.frames;
  final out = (n * rate / from).floor();
  final data = Int16List(out * 2);
  final ratio = from / rate;
  final cutoff = 0.95 * min(1.0, rate / from); // of the input's Nyquist
  const half = 16;
  final reach = (half / cutoff).ceil();
  final src = p.data;
  for (var j = 0; j < out; j++) {
    final pos = j * ratio;
    final c = pos.floor();
    var l = 0.0, r = 0.0, wsum = 0.0;
    for (var k = c - reach + 1; k <= c + reach; k++) {
      if (k < 0 || k >= n) continue;
      final t = (pos - k) * cutoff;
      if (t.abs() >= half) continue;
      final sinc = t == 0 ? 1.0 : sin(pi * t) / (pi * t);
      final win = 0.5 + 0.5 * cos(pi * t / half);
      final wk = sinc * win;
      l += src[2 * k] * wk;
      r += src[2 * k + 1] * wk;
      wsum += wk;
    }
    if (wsum != 0) {
      l /= wsum;
      r /= wsum;
    }
    data[2 * j] = l.round().clamp(-32768, 32767);
    data[2 * j + 1] = r.round().clamp(-32768, 32767);
  }
  return StereoPcm(data, rate);
}

// ----------------------------------------------------------- one segment

final _window = Float64List.fromList([
  for (var i = 0; i < _nfft; i++) 0.5 - 0.5 * cos(2 * pi * i / _nfft),
]);

/// The model on one 7.8 s segment (x: left then right, normalised).
List<List<Float64List>> _segment(OrtModel model, Float32List x) {
  final spec = _spec(x);
  final outs = model.run(
    [
      (x, [1, 2, _seg]),
      (spec, [1, 4, _bins, _frames]),
    ],
    [4 * 4 * _bins * _frames, 4 * 2 * _seg],
  );
  final zs = outs[0], xt = outs[1];
  return [
    for (var s = 0; s < 4; s++)
      [
        for (var ch = 0; ch < 2; ch++)
          () {
            final wave = _ispec(zs, s, ch);
            final base = (s * 2 + ch) * _seg;
            for (var i = 0; i < _seg; i++) {
              wave[i] += xt[base + i];
            }
            return wave;
          }(),
      ],
  ];
}

double _reflect(Float32List x, int base, int len, int i) {
  // numpy/torch "reflect" padding (the edge sample is not repeated).
  while (i < 0 || i >= len) {
    if (i < 0) i = -i;
    if (i >= len) i = 2 * (len - 1) - i;
  }
  return x[base + i];
}

/// HTDemucs' spectrogram of both channels: [L re, L im, R re, R im] x
/// 2048 bins x 336 frames.
Float32List _spec(Float32List x) {
  final out = Float32List(4 * _bins * _frames);
  final pad = _hop ~/ 2 * 3; // Demucs pads, then torch.stft pads again
  final re = Float64List(_nfft), im = Float64List(_nfft);
  final norm = 1 / sqrt(_nfft);
  // First padding (reflect): pad on the left, pad + le*hop - seg on the right.
  final total = _seg + pad + pad + _frames * _hop - _seg;
  final padded = Float32List(total);
  for (var ch = 0; ch < 2; ch++) {
    for (var i = 0; i < total; i++) {
      padded[i] = _reflect(x, ch * _seg, _seg, i - pad);
    }
    // Frames 2 .. 2+336 of torch.stft(center=True) on the padded signal.
    for (var t = 0; t < _frames; t++) {
      final start = (t + 2) * _hop - _nfft ~/ 2;
      for (var k = 0; k < _nfft; k++) {
        final idx = start + k;
        re[k] = _reflect(padded, 0, total, idx) * _window[k];
        im[k] = 0;
      }
      fft(re, im);
      for (var f = 0; f < _bins; f++) {
        out[((ch * 2) * _bins + f) * _frames + t] = re[f] * norm;
        out[((ch * 2 + 1) * _bins + f) * _frames + t] = im[f] * norm;
      }
    }
  }
  return out;
}

/// Inverse of [_spec] for source [s], channel [ch] of the spectral output.
Float64List _ispec(Float32List z, int s, int ch) {
  const pad = _hop ~/ 2 * 3;
  final le = _hop * (_seg / _hop).ceil() + 2 * pad;
  final frames = _frames + 4; // two empty frames on each side
  final n = _nfft + _hop * (frames - 1);
  final acc = Float64List(n), wsum = Float64List(n);
  final re = Float64List(_nfft), im = Float64List(_nfft);
  final scale = sqrt(_nfft) / _nfft;
  final reBase = ((s * 4) + ch * 2) * _bins * _frames;
  final imBase = reBase + _bins * _frames;
  for (var t = 0; t < frames; t++) {
    final tt = t - 2;
    re.fillRange(0, _nfft, 0);
    im.fillRange(0, _nfft, 0);
    if (tt >= 0 && tt < _frames) {
      for (var f = 0; f < _bins; f++) {
        final a = z[reBase + f * _frames + tt],
            b = z[imBase + f * _frames + tt];
        re[f] = a;
        im[f] = -b; // conjugate for the inverse through the forward FFT
        if (f > 0) {
          re[_nfft - f] = a;
          im[_nfft - f] = b;
        }
      }
    }
    fft(re, im);
    for (var k = 0; k < _nfft; k++) {
      final v = re[k] * scale * _window[k];
      acc[t * _hop + k] += v;
      wsum[t * _hop + k] += _window[k] * _window[k];
    }
  }
  // torch.istft(center=True, length=le), then Demucs keeps pad .. pad+seg.
  const c = _nfft ~/ 2;
  final out = Float64List(_seg);
  for (var i = 0; i < _seg; i++) {
    final j = c + pad + i;
    out[i] = j < n && j - c < le ? acc[j] / max(wsum[j], 1e-11) : 0;
  }
  return out;
}
