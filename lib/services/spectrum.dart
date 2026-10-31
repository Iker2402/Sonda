import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

/// Pre-computed spectrum of a song: for every frame (1/[fps] s) the level of
/// each frequency band (0-255) plus the overall loudness. It is calculated
/// once when the song is imported, so showing it while playing costs nothing.
///
/// File layout (little endian): "SPEC", version u8, fps u8, bands u8,
/// frames u32, then frames x (bands + 1) bytes (last byte = loudness).
class SpectrumData {
  SpectrumData._(
    this.fps,
    this.bands,
    this.frameCount,
    this._data, {
    this.loudnessDb,
  });

  final int fps;
  final int bands;
  final int frameCount;
  final Uint8List _data;

  /// Integrated loudness of the song in dB (gated RMS, 0 dB = full scale),
  /// or `null` for silence / files analysed by an older version.
  final double? loudnessDb;

  static const _magic = [0x53, 0x50, 0x45, 0x43]; // SPEC
  static const version = 2;

  /// Value stored when the song is silent (no loudness could be measured).
  static const silentDb = -100.0;

  int get _stride => bands + 1;

  /// Band levels (0..1) at [position], linearly interpolated between frames.
  /// Returns `null` outside the song.
  void bandsAt(Duration position, Float32List out) {
    final f = position.inMilliseconds * fps / 1000;
    final i0 = f.floor();
    if (i0 < 0 || i0 >= frameCount) {
      out.fillRange(0, out.length, 0);
      return;
    }
    final i1 = min(i0 + 1, frameCount - 1);
    final t = f - i0;
    final a = i0 * _stride, b = i1 * _stride;
    for (var k = 0; k < bands && k < out.length; k++) {
      out[k] = (_data[a + k] * (1 - t) + _data[b + k] * t) / 255;
    }
  }

  /// Overall loudness (0..1) at [position].
  double levelAt(Duration position) {
    final i = (position.inMilliseconds * fps / 1000).floor();
    if (i < 0 || i >= frameCount) return 0;
    return _data[i * _stride + bands] / 255;
  }

  Uint8List encode() {
    final b = BytesBuilder();
    b.add(_magic);
    b.addByte(version);
    b.addByte(fps);
    b.addByte(bands);
    final head = ByteData(8)
      ..setUint32(0, frameCount, Endian.little)
      ..setFloat32(4, loudnessDb ?? silentDb, Endian.little);
    b.add(head.buffer.asUint8List());
    b.add(_data);
    return b.toBytes();
  }

  static SpectrumData? decode(Uint8List bytes) {
    if (bytes.length < 11) return null;
    for (var i = 0; i < 4; i++) {
      if (bytes[i] != _magic[i]) return null;
    }
    final v = bytes[4];
    if (v != 1 && v != 2) return null;
    final fps = bytes[5], bands = bytes[6];
    final bd = ByteData.sublistView(bytes);
    final frames = bd.getUint32(7, Endian.little);
    double? loudness;
    var offset = 11;
    if (v == 2) {
      if (bytes.length < 15) return null;
      final l = bd.getFloat32(11, Endian.little);
      loudness = l <= silentDb + 1 ? null : l;
      offset = 15;
    }
    final need = offset + frames * (bands + 1);
    if (bytes.length < need) return null;
    return SpectrumData._(
      fps,
      bands,
      frames,
      bytes.sublist(offset, need),
      loudnessDb: loudness,
    );
  }

  static Future<SpectrumData?> load(String path) async {
    final f = File(path);
    if (!await f.exists()) return null;
    return decode(await f.readAsBytes());
  }
}

/// Analyses mono 16-bit little-endian PCM (optionally with a WAV header) and
/// writes the spectrum file. Runs in a background isolate. Returns the
/// measured loudness in dB (`null` when the file is silent).
Future<double?> analyzePcmFile({
  required String pcmPath,
  required int sampleRate,
  required String outPath,
  int fps = 25,
  int bands = 24,
}) {
  return Isolate.run(() async {
    final raw = await File(pcmPath).readAsBytes();
    final pcm = _stripWavHeader(raw);
    final data = analyzePcm(
      pcm,
      sampleRate: sampleRate,
      fps: fps,
      bands: bands,
    );
    await File(outPath).writeAsBytes(data.encode(), flush: true);
    return data.loudnessDb;
  });
}

/// Pure function so it can be unit-tested.
SpectrumData analyzePcm(
  Int16List samples, {
  required int sampleRate,
  int fps = 25,
  int bands = 24,
}) {
  const n = 2048;
  final hop = sampleRate / fps;
  final frameCount = max(0, (samples.length / hop).floor());
  final stride = bands + 1;
  final out = Uint8List(frameCount * stride);
  if (frameCount == 0) return SpectrumData._(fps, bands, 0, out);

  // Log-spaced band edges between 40 Hz and 16 kHz (or Nyquist).
  final fMax = min(16000.0, sampleRate / 2);
  const fMin = 40.0;
  final edges = List<int>.generate(bands + 1, (i) {
    final f = fMin * pow(fMax / fMin, i / bands);
    return (f * n / sampleRate).round().clamp(1, n ~/ 2);
  });
  for (var i = 1; i <= bands; i++) {
    if (edges[i] <= edges[i - 1]) edges[i] = edges[i - 1] + 1;
  }

  final window = Float64List(n);
  for (var i = 0; i < n; i++) {
    window[i] = 0.5 - 0.5 * cos(2 * pi * i / (n - 1));
  }
  final re = Float64List(n), im = Float64List(n);
  final dbFrames = Float32List(frameCount * bands);
  final levels = Float32List(frameCount);
  var maxDb = -200.0;

  for (var f = 0; f < frameCount; f++) {
    final start = (f * hop).round() - n ~/ 2;
    var sumSq = 0.0;
    for (var i = 0; i < n; i++) {
      final idx = start + i;
      final s = (idx < 0 || idx >= samples.length) ? 0.0 : samples[idx] / 32768;
      re[i] = s * window[i];
      im[i] = 0;
      sumSq += s * s;
    }
    _fft(re, im);
    levels[f] = sqrt(sumSq / n);
    for (var b = 0; b < bands; b++) {
      var peak = 0.0;
      for (var k = edges[b]; k < edges[b + 1]; k++) {
        final m = re[k] * re[k] + im[k] * im[k];
        if (m > peak) peak = m;
      }
      // Magnitude in dB, with a gentle tilt so highs are not always tiny.
      final db = 10 * log(peak / (n * n) + 1e-12) / ln10 + b * 0.9;
      dbFrames[f * bands + b] = db;
      if (db > maxDb) maxDb = db;
    }
  }

  // Normalise per song: the loudest band of the song maps to 255.
  const range = 48.0;
  final floor = maxDb - range;
  var maxLevel = 1e-6;
  for (final l in levels) {
    if (l > maxLevel) maxLevel = l;
  }
  for (var f = 0; f < frameCount; f++) {
    for (var b = 0; b < bands; b++) {
      final v = ((dbFrames[f * bands + b] - floor) / range).clamp(0.0, 1.0);
      out[f * stride + b] = (v * 255).round();
    }
    out[f * stride + bands] = (sqrt(levels[f] / maxLevel) * 255).round().clamp(
      0,
      255,
    );
  }
  return SpectrumData._(
    fps,
    bands,
    frameCount,
    out,
    loudnessDb: integratedLoudness(levels, fps),
  );
}

/// Loudness of a song from its per-frame RMS values: the mean power of
/// 400 ms blocks, ignoring silence (below -60 dB) and anything more than
/// 10 dB quieter than the average (a simplified EBU R128 gate). Returns dB
/// relative to full scale, or `null` when everything is silent.
double? integratedLoudness(Float32List rmsPerFrame, int fps) {
  final block = max(1, (fps * 0.4).round());
  final powers = <double>[];
  for (var i = 0; i + block <= rmsPerFrame.length; i += block ~/ 2) {
    var sum = 0.0;
    for (var k = i; k < i + block; k++) {
      sum += rmsPerFrame[k] * rmsPerFrame[k];
    }
    final pw = sum / block;
    if (pw > 1e-6) powers.add(pw); // -60 dB absolute gate
  }
  if (powers.isEmpty) return null;
  final mean = powers.reduce((a, b) => a + b) / powers.length;
  final gate = mean / 10; // -10 dB relative gate
  final kept = powers.where((pw) => pw >= gate).toList();
  final m = kept.reduce((a, b) => a + b) / kept.length;
  return 10 * log(m) / ln10;
}

/// In-place iterative radix-2 FFT.
void _fft(Float64List re, Float64List im) {
  final n = re.length;
  // Bit reversal.
  var j = 0;
  for (var i = 1; i < n; i++) {
    var bit = n >> 1;
    while (j & bit != 0) {
      j ^= bit;
      bit >>= 1;
    }
    j |= bit;
    if (i < j) {
      var t = re[i];
      re[i] = re[j];
      re[j] = t;
      t = im[i];
      im[i] = im[j];
      im[j] = t;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = -2 * pi / len;
    final wr = cos(ang), wi = sin(ang);
    for (var i = 0; i < n; i += len) {
      var cr = 1.0, ci = 0.0;
      final half = len >> 1;
      for (var k = 0; k < half; k++) {
        final a = i + k, b = i + k + half;
        final tr = re[b] * cr - im[b] * ci;
        final ti = re[b] * ci + im[b] * cr;
        re[b] = re[a] - tr;
        im[b] = im[a] - ti;
        re[a] += tr;
        im[a] += ti;
        final ncr = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = ncr;
      }
    }
  }
}

/// Accepts raw s16le or a WAV file (RIFF) and returns the samples.
Int16List _stripWavHeader(Uint8List raw) {
  var offset = 0;
  if (raw.length > 12 &&
      raw[0] == 0x52 &&
      raw[1] == 0x49 &&
      raw[2] == 0x46 &&
      raw[3] == 0x46) {
    // Walk RIFF chunks until "data".
    var p = 12;
    while (p + 8 <= raw.length) {
      final id = String.fromCharCodes(raw.sublist(p, p + 4));
      final size = ByteData.sublistView(
        raw,
        p + 4,
        p + 8,
      ).getUint32(0, Endian.little);
      if (id == 'data') {
        offset = p + 8;
        break;
      }
      p += 8 + size + (size & 1);
    }
  }
  final usable = (raw.length - offset) & ~1;
  return Int16List.view(raw.buffer, raw.offsetInBytes + offset, usable ~/ 2);
}
