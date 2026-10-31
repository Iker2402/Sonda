import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../models/song.dart';

/// "Calidad real": what a file really holds, whatever its name or its
/// bitrate say.
///
/// Lossy encoders (mp3, AAC, Vorbis, Opus) throw away everything above a
/// cut-off that depends on the bitrate: about 16 kHz at 128 kbps, 19-20 kHz
/// at 256-320 kbps. Above it the spectrum falls off a cliff. Re-encoding
/// never brings that back, so a "320 kbps" mp3 made from a 128 kbps YouTube
/// stream is still cut at 16 kHz: a fake 320.

/// Highest frequency (Hz) the audio really carries. Returns the Nyquist
/// frequency for full-band audio and `null` when there is too little sound
/// to tell. [mono] is 16-bit PCM at the file's own sample rate.
int? detectCutoff(Int16List mono, int sampleRate) {
  const n = 4096;
  const hop = 2048;
  final frames = (mono.length - n) ~/ hop;
  if (frames < 8) return null;
  final window = Float64List(n);
  for (var i = 0; i < n; i++) {
    window[i] = 0.5 - 0.5 * cos(2 * pi * i / (n - 1));
  }
  final power = Float64List(n ~/ 2 + 1);
  final re = Float64List(n), im = Float64List(n);
  var used = 0;
  for (var f = 0; f < frames; f++) {
    final start = f * hop;
    var sumSq = 0.0;
    for (var i = 0; i < n; i++) {
      final s = mono[start + i] / 32768;
      sumSq += s * s;
      re[i] = s * window[i];
      im[i] = 0;
    }
    if (sumSq / n < 1e-5) continue; // quieter than -50 dBFS: says nothing
    _fft(re, im);
    for (var k = 0; k <= n ~/ 2; k++) {
      power[k] += re[k] * re[k] + im[k] * im[k];
    }
    used++;
  }
  if (used < 8) return null;

  // 100 Hz bands, in dB.
  final binHz = sampleRate / n;
  final nyquist = sampleRate / 2;
  final bandCount = (nyquist / 100).floor();
  final db = Float64List(bandCount);
  for (var b = 0; b < bandCount; b++) {
    final k0 = (b * 100 / binHz).floor();
    final k1 = max(k0 + 1, ((b + 1) * 100 / binHz).floor());
    var sum = 0.0;
    for (var k = k0; k < k1 && k <= n ~/ 2; k++) {
      sum += power[k];
    }
    db[b] = 10 * log(sum / (k1 - k0) / used + 1e-20) / ln10;
  }

  double mean(int from, int to) {
    var s = 0.0;
    var c = 0;
    for (var i = max(0, from); i <= min(bandCount - 1, to); i++) {
      s += db[i];
      c++;
    }
    return c == 0 ? -200 : s / c;
  }

  // The first cliff above 5 kHz: a fall of 25 dB or more within a few
  // hundred hertz, after which nothing comes back up. Natural roll-off of
  // real instruments is never that steep.
  final lastUsable = bandCount - 3;
  for (var b = 50; b < lastUsable; b++) {
    final below = mean(b - 6, b - 2);
    final above = mean(b + 2, b + 6);
    if (below - above < 25) continue;
    var highest = -200.0;
    for (var i = b + 2; i <= min(bandCount - 1, b + 30); i++) {
      if (db[i] > highest) highest = db[i];
    }
    if (highest > below - 20) continue;
    // The exact edge: the first band that fell 12 dB under the level below.
    var edge = b;
    for (var i = b - 2; i <= b + 2; i++) {
      if (db[i] < below - 12) {
        edge = i;
        break;
      }
    }
    return edge * 100;
  }
  return nyquist.round();
}

/// [detectCutoff] on a decoded file: raw 16-bit PCM or a WAV (any header).
int? detectCutoffInFile(String path, int sampleRate) {
  final raw = File(path).readAsBytesSync();
  return detectCutoff(pcmFromBytes(raw), sampleRate);
}

/// 16-bit samples from raw PCM bytes or from a WAV file.
Int16List pcmFromBytes(Uint8List raw) {
  var offset = 0;
  if (raw.length > 12 &&
      raw[0] == 0x52 &&
      raw[1] == 0x49 &&
      raw[2] == 0x46 &&
      raw[3] == 0x46) {
    var pos = 12;
    offset = raw.length;
    while (pos + 8 <= raw.length) {
      final id = String.fromCharCodes(raw.sublist(pos, pos + 4));
      final size =
          raw[pos + 4] |
          raw[pos + 5] << 8 |
          raw[pos + 6] << 16 |
          raw[pos + 7] << 24;
      if (id == 'data') {
        offset = pos + 8;
        break;
      }
      pos += 8 + size + (size & 1);
    }
  }
  final count = (raw.length - offset) ~/ 2;
  final out = Int16List(count);
  final bd = ByteData.sublistView(raw, offset, offset + count * 2);
  for (var i = 0; i < count; i++) {
    out[i] = bd.getInt16(i * 2, Endian.little);
  }
  return out;
}

/// The bitrate the file claims (kbps), from its size and length. Only for
/// audio files: a video's size is mostly picture.
int? declaredKbps(File file, int durationMs) {
  if (durationMs < 5000) return null;
  final ext = p.extension(file.path).toLowerCase();
  if (videoExtensions.contains(ext)) return null;
  try {
    var size = file.lengthSync();
    if (ext == '.mp3') {
      // Leave out the ID3v2 tag (it can hold a big cover picture).
      final raf = file.openSync();
      try {
        final h = raf.readSync(10);
        if (h.length == 10 && h[0] == 0x49 && h[1] == 0x44 && h[2] == 0x33) {
          final tag =
              (h[6] & 0x7f) << 21 |
              (h[7] & 0x7f) << 14 |
              (h[8] & 0x7f) << 7 |
              (h[9] & 0x7f);
          size -= tag + 10;
        }
      } finally {
        raf.closeSync();
      }
    }
    if (size <= 0) return null;
    return (size * 8 / (durationMs / 1000) / 1000).round();
  } catch (_) {
    return null;
  }
}

const losslessExtensions = {'.flac', '.wav', '.alac', '.aiff', '.aif'};

/// How [cutHz] reads as a bitrate class (the usual encoder settings).
String bitrateClassFor(int cutHz) {
  if (cutHz >= 19500) return '320 kbps o más';
  if (cutHz >= 18500) return 'unos 192-256 kbps';
  if (cutHz >= 17200) return 'unos 160 kbps';
  if (cutHz >= 15500) return 'unos 128 kbps';
  if (cutHz >= 13500) return 'unos 96 kbps';
  return '64 kbps o menos';
}

enum QualityLevel { excelente, muyAlta, alta, media, baja, muyBaja }

class QualityReport {
  const QualityReport({
    required this.level,
    required this.title,
    required this.detail,
    this.fake = false,
  });

  final QualityLevel level;

  /// e.g. "Calidad real: media".
  final String title;

  /// One or two sentences explaining it.
  final String detail;

  /// The file says more than it holds ("320 falso", "FLAC falso").
  final bool fake;

  /// 1-5 for a small meter.
  int get stars => 5 - level.index.clamp(0, 4);
}

String _khz(int hz) =>
    '${(hz / 1000).toStringAsFixed(1).replaceAll('.', ',')} kHz';

/// Plain-language report for the song's info page, or `null` while the
/// song has not been checked yet.
QualityReport? describeQuality(Song s) {
  final cut = s.cutoffHz;
  if (cut == null) return null;
  if (cut <= 0) {
    return const QualityReport(
      level: QualityLevel.media,
      title: 'Calidad real: no se pudo medir',
      detail: 'La canción es demasiado silenciosa para medirla.',
    );
  }
  final ext = p.extension(s.fileName).toLowerCase();
  final lossless = losslessExtensions.contains(ext);
  final declared = s.bitrateKbps;
  final full = cut >= 19500;
  final cls = bitrateClassFor(cut);
  final byCut = full
      ? (lossless ? QualityLevel.excelente : QualityLevel.muyAlta)
      : cut >= 18500
      ? QualityLevel.alta
      : cut >= 15500
      ? QualityLevel.media
      : cut >= 13500
      ? QualityLevel.baja
      : QualityLevel.muyBaja;
  // Few kbps lose detail everywhere, not only in the treble: the file is
  // only as good as the worse of the two.
  final equivalent = declared == null || lossless
      ? null
      : (declared * (_codecEfficiency[ext] ?? 1.0)).round();
  final byKbps = equivalent == null
      ? QualityLevel.excelente
      : equivalent >= 256
      ? QualityLevel.muyAlta
      : equivalent >= 190
      ? QualityLevel.alta
      : equivalent >= 120
      ? QualityLevel.media
      : equivalent >= 90
      ? QualityLevel.baja
      : QualityLevel.muyBaja;
  final level = byKbps.index > byCut.index ? byKbps : byCut;
  final name = switch (level) {
    QualityLevel.excelente => 'excelente',
    QualityLevel.muyAlta => 'muy alta',
    QualityLevel.alta => 'alta',
    QualityLevel.media => 'media',
    QualityLevel.baja => 'baja',
    QualityLevel.muyBaja => 'muy baja',
  };

  if (lossless && !full) {
    return QualityReport(
      level: level,
      fake: true,
      title: '${ext.substring(1).toUpperCase()} falso',
      detail:
          'El archivo es sin pérdida, pero el sonido se corta a ${_khz(cut)}: '
          'viene de un archivo comprimido de $cls. Ocupa mucho sin sonar mejor.',
    );
  }
  if (!lossless && declared != null && declared >= 256 && cut < 17200) {
    return QualityReport(
      level: level,
      fake: true,
      title: '$declared kbps falso',
      detail:
          'Dice $declared kbps, pero el sonido se corta a ${_khz(cut)}: viene '
          'de un archivo de $cls (lo típico de los convertidores de YouTube). '
          'Convertirlo a más kbps no le devolvió lo que perdió.',
    );
  }
  final source = s.isVideo ? 'El audio del vídeo' : 'El sonido';
  final String detail;
  if (byKbps.index > byCut.index) {
    detail =
        '$source llega hasta ${_khz(cut)}, pero el archivo es de solo '
        '$declared kbps: con tan pocos datos pierde detalle (lo normal en '
        'música es de 192 a 320 kbps).';
  } else if (full && lossless) {
    detail = 'Sin pérdida y sin recortes: la calidad de un CD.';
  } else if (full) {
    detail =
        '$source llega hasta arriba (${_khz(cut)}), como un archivo de 256-320 '
        'kbps. A la altura de Spotify Premium.';
  } else {
    detail =
        '$source se corta a ${_khz(cut)}: equivale a $cls'
        '${declared != null ? ' (el archivo dice $declared kbps)' : ''}.'
        '${cut < 17200 ? ' El Realce puede devolverle parte de los agudos.' : ''}';
  }
  return QualityReport(
    level: level,
    title: 'Calidad real: $name',
    detail: detail,
  );
}

/// How many mp3 kbps one kbps of each codec is worth, roughly (AAC and
/// Opus sound the same as mp3 with fewer bits).
const _codecEfficiency = {
  '.m4a': 1.4,
  '.aac': 1.4,
  '.ogg': 1.3,
  '.opus': 1.8,
  '.webm': 1.8,
};

/// In-place iterative radix-2 FFT.
void _fft(Float64List re, Float64List im) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      final tr = re[i];
      re[i] = re[j];
      re[j] = tr;
      final ti = im[i];
      im[i] = im[j];
      im[j] = ti;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = -2 * pi / len;
    final wr = cos(ang), wi = sin(ang);
    for (var i = 0; i < n; i += len) {
      var cr = 1.0, ci = 0.0;
      for (var k = 0; k < len ~/ 2; k++) {
        final a = i + k, b = a + len ~/ 2;
        final xr = re[b] * cr - im[b] * ci;
        final xi = re[b] * ci + im[b] * cr;
        re[b] = re[a] - xr;
        im[b] = im[a] - xi;
        re[a] += xr;
        im[a] += xi;
        final t = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = t;
      }
    }
  }
}
