import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import '../spectrum.dart' show fft;
import 'fusion_engine.dart' show StereoPcm;
import 'ort.dart';

/// The four parts Demucs gives, in its order, and the file each goes to.
const demucsStems = ['drums', 'bass', 'other', 'vocals'];
const demucsFiles = {
  'drums': 'bateria.raw',
  'bass': 'bajo.raw',
  'other': 'resto.raw',
  'vocals': 'voz.raw',
};

/// Demucs v4 (HT-Demucs, MIT licence) splits a song into drums, bass,
/// vocals and everything else, far cleaner than Spleeter. The model file is
/// the export with the spectrogram outside the network (input 1: the
/// waveform, input 2: its spectrogram; output 1: the spectral branch,
/// output 2: the waveform branch): the transforms are done here, which
/// keeps the model at 170 MB and its memory near 1 GB.
///
/// Reads 16-bit stereo PCM at 44.1 kHz and writes the four parts in the same
/// format, as they are finished, so a long song never sits whole in memory
/// as floats. Runs in its own isolate. False if [cancelMark] appeared.
Future<bool> separateDemucs({
  required String modelPath,
  required String pcmPath,
  required String outDir,
  String? cancelMark,
  int threads = 4,
  void Function(double done)? onProgress,
}) async {
  final port = ReceivePort();
  final sub = port.listen((m) {
    if (m is double) onProgress?.call(m);
  });
  try {
    return await _inIsolate(
      modelPath,
      pcmPath,
      outDir,
      cancelMark,
      threads,
      port.sendPort,
    );
  } finally {
    await sub.cancel();
    port.close();
  }
}

Future<bool> _inIsolate(
  String model,
  String pcm,
  String out,
  String? cancel,
  int threads,
  SendPort progress,
) => Isolate.run(
  () => separateDemucsNow(
    modelPath: model,
    pcm: StereoPcm.read(pcm, demucsRate),
    outDir: out,
    cancelMark: cancel,
    threads: threads,
    onProgress: progress.send,
  ),
);

const demucsRate = 44100;
const _seg = 343980; // 7.8 s: the length the model was exported for
const _nfft = 4096, _hop = 1024;
const _bins = _nfft ~/ 2; // the model drops the last bin
final _frames = (_seg / _hop).ceil(); // 336
const _overlap = 0.25;

/// [separateDemucs] in the calling isolate.
bool separateDemucsNow({
  required String modelPath,
  required StereoPcm pcm,
  required String outDir,
  String? cancelMark,
  int threads = 4,
  void Function(double done)? onProgress,
}) {
  final model = OrtModel.load(modelPath, threads: threads);
  final outs = <RandomAccessFile>[];
  var ok = false;
  try {
    Directory(outDir).createSync(recursive: true);
    for (final s in demucsStems) {
      outs.add(
        File('$outDir/${demucsFiles[s]}').openSync(mode: FileMode.write),
      );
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
    for (var c = 0; c < chunks; c++) {
      if (cancelMark != null && File(cancelMark).existsSync()) return false;
      final off = c * stride;
      final len = min(_seg, n - off);
      x.fillRange(0, x.length, 0);
      for (var i = 0; i < len; i++) {
        x[i] = ((d[2 * (off + i)] / 32768) - mean) / std;
        x[_seg + i] = ((d[2 * (off + i) + 1] / 32768) - mean) / std;
      }
      final y = _segment(model, x); // [4][2][_seg]
      final last = c == chunks - 1;
      // Final samples: from off to off + stride (or to the end).
      final upto = last ? len : min(stride, len);
      for (var s = 0; s < 4; s++) {
        final buf = Int16List(2 * upto);
        for (var i = 0; i < upto; i++) {
          for (var ch = 0; ch < 2; ch++) {
            var v = y[s][ch][i];
            if (havePend && i < keep) {
              v = (pend[s][ch * keep + i] + v * w[i]) / (w[i + stride] + w[i]);
            }
            buf[2 * i + ch] = ((v * std + mean).clamp(-1.0, 1.0) * 32767)
                .round();
          }
        }
        outs[s].writeFromSync(buf.buffer.asUint8List());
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
      havePend = true;
      onProgress?.call((c + 1) / chunks);
    }
    ok = true;
    return true;
  } finally {
    model.close();
    for (final f in outs) {
      f.closeSync();
    }
    if (!ok) {
      for (final s in demucsStems) {
        try {
          File('$outDir/${demucsFiles[s]}').deleteSync();
        } catch (_) {}
      }
    }
  }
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
