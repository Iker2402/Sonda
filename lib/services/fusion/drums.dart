import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import '../spectrum.dart' show fft;

/// Takes the drums out of a song's music (16-bit stereo raw, the music
/// part of a split song) into [drumsPath], same format and length. What
/// is left (music minus drums) is the harmony: bass, chords, melodies.
///
/// Harmonic/percussive separation with median filters: in a spectrogram
/// a held note is a horizontal line and a hit a vertical one, so the
/// median along time keeps the notes and the median along frequency keeps
/// the hits; each bin goes to the drums as much as the second outweighs
/// the first. Runs in its own isolate. False if [cancelMark] appeared.
Future<bool> separateDrums({
  required String musicPath,
  required String drumsPath,
  String? cancelMark,
  void Function(double done)? onProgress,
}) async {
  final port = ReceivePort();
  final sub = port.listen((m) {
    if (m is double) onProgress?.call(m);
  });
  try {
    return await _drumsInIsolate(
      musicPath,
      drumsPath,
      cancelMark,
      port.sendPort,
    );
  } finally {
    await sub.cancel();
    port.close();
  }
}

Future<bool> _drumsInIsolate(
  String music,
  String drums,
  String? cancel,
  SendPort progress,
) => Isolate.run(
  () => splitDrumsNow(
    musicPath: music,
    drumsPath: drums,
    cancelMark: cancel,
    onProgress: progress.send,
  ),
);

const _n = 2048, _hop = 1024;
const _bins = _n ~/ 2 + 1;

/// Frames on each side for the median along time (about 0.1 s) and bins
/// on each side for the one along frequency (about 170 Hz).
const _kt = 4, _kf = 8;

/// [separateDrums] in the calling isolate.
bool splitDrumsNow({
  required String musicPath,
  required String drumsPath,
  String? cancelMark,
  void Function(double done)? onProgress,
}) {
  final input = File(musicPath).openSync();
  final out = File(drumsPath).openSync(mode: FileMode.write);
  var ok = false;
  try {
    final totalFrames = input.lengthSync() ~/ 4;
    // sqrt-Hann on both sides: at half overlap the squares add up to one.
    final window = Float64List(_n);
    for (var i = 0; i < _n; i++) {
      window[i] = sin(pi * i / _n);
    }
    const ring = 2 * _kt + 1;
    final mags = List.generate(ring, (_) => Float64List(_bins));
    final zre = List.generate(ring, (_) => Float64List(_n));
    final zim = List.generate(ring, (_) => Float64List(_n));
    final re = Float64List(_n), im = Float64List(_n);
    final harm = Float64List(_bins), perc = Float64List(_bins);
    final sortT = Float64List(ring), sortF = Float64List(2 * _kf + 1);
    // Output overlap-add: two channels, one frame long.
    final accL = Float64List(_n), accR = Float64List(_n);
    // Input: the frame's samples (it starts one hop before its centre).
    final inL = Float64List(_n), inR = Float64List(_n);
    final readBuf = Uint8List(_hop * 4);
    final writeBuf = Int16List(_hop * 2);
    var written = 0;

    // Frame f covers samples (f - 1) * hop .. (f + 1) * hop.
    final frames = (totalFrames / _hop).ceil() + 1;
    for (var f = 0; f < frames + _kt; f++) {
      if (cancelMark != null && f % 64 == 0 && File(cancelMark).existsSync()) {
        return false;
      }
      // Slide the input by one hop and read the next one.
      for (var i = 0; i < _hop; i++) {
        inL[i] = inL[i + _hop];
        inR[i] = inR[i + _hop];
      }
      final got = f < frames ? input.readIntoSync(readBuf) ~/ 4 : 0;
      final bd = ByteData.sublistView(readBuf);
      for (var i = 0; i < _hop; i++) {
        if (i < got) {
          inL[_hop + i] = bd.getInt16(i * 4, Endian.little) / 32768;
          inR[_hop + i] = bd.getInt16(i * 4 + 2, Endian.little) / 32768;
        } else {
          inL[_hop + i] = 0;
          inR[_hop + i] = 0;
        }
      }
      // Both channels in one transform: left real, right imaginary.
      final slot = f % ring;
      final sr = zre[slot], si = zim[slot], mg = mags[slot];
      for (var i = 0; i < _n; i++) {
        sr[i] = inL[i] * window[i];
        si[i] = inR[i] * window[i];
      }
      fft(sr, si);
      for (var k = 0; k < _bins; k++) {
        final m = k == 0 ? 0 : _n - k;
        final zr = sr[k], zi = si[k], cr = sr[m], ci = -si[m];
        final lr = (zr + cr) / 2, li = (zi + ci) / 2;
        final rr = (zi - ci) / 2, ri = -(zr - cr) / 2;
        mg[k] = sqrt(lr * lr + li * li) + sqrt(rr * rr + ri * ri);
      }
      if (f < _kt) continue;

      // The frame in the middle of the ring.
      final c = f - _kt;
      final cs = c % ring;
      final cm = mags[cs];
      for (var k = 0; k < _bins; k++) {
        for (var t = 0; t < ring; t++) {
          sortT[t] = mags[t][k];
        }
        harm[k] = _median(sortT, ring);
      }
      for (var k = 0; k < _bins; k++) {
        var cnt = 0;
        for (var d = -_kf; d <= _kf; d++) {
          final b = k + d;
          if (b >= 0 && b < _bins) sortF[cnt++] = cm[b];
        }
        perc[k] = _median(sortF, cnt);
      }
      final cr = zre[cs], ci = zim[cs];
      for (var k = 0; k < _bins; k++) {
        final p2 = perc[k] * perc[k], h2 = harm[k] * harm[k];
        final mask = p2 / (p2 + h2 + 1e-18);
        re[k] = cr[k] * mask;
        im[k] = ci[k] * mask;
        if (k > 0 && k < _n ~/ 2) {
          re[_n - k] = cr[_n - k] * mask;
          im[_n - k] = ci[_n - k] * mask;
        }
      }
      // Inverse transform: conjugate, forward, conjugate, scale.
      for (var i = 0; i < _n; i++) {
        im[i] = -im[i];
      }
      fft(re, im);
      for (var i = 0; i < _n; i++) {
        accL[i] += re[i] / _n * window[i];
        accR[i] += -im[i] / _n * window[i];
      }
      // The first hop of the accumulator is complete: frame c started at
      // (c - 1) * hop.
      final start = (c - 1) * _hop;
      for (var i = 0; i < _hop; i++) {
        writeBuf[i * 2] = _s16(accL[i]);
        writeBuf[i * 2 + 1] = _s16(accR[i]);
      }
      if (start >= 0 && written < totalFrames) {
        final take = min(_hop, totalFrames - written);
        out.writeFromSync(writeBuf.buffer.asUint8List(0, take * 4));
        written += take;
      }
      for (var i = 0; i < _hop; i++) {
        accL[i] = accL[i + _hop];
        accR[i] = accR[i + _hop];
        accL[i + _hop] = 0;
        accR[i + _hop] = 0;
      }
      if (onProgress != null && c % 200 == 0) {
        onProgress(min(1.0, c / frames));
      }
    }
    // Whatever is missing (a very short file): silence.
    while (written < totalFrames) {
      final take = min(_hop, totalFrames - written);
      out.writeFromSync(Uint8List(take * 4));
      written += take;
    }
    onProgress?.call(1);
    ok = true;
    return true;
  } finally {
    input.closeSync();
    out.closeSync();
    if (!ok) {
      try {
        File(drumsPath).deleteSync();
      } catch (_) {}
    }
  }
}

/// Median of the first [n] values of [v] (sorted in place).
double _median(Float64List v, int n) {
  for (var i = 1; i < n; i++) {
    final x = v[i];
    var j = i - 1;
    while (j >= 0 && v[j] > x) {
      v[j + 1] = v[j];
      j--;
    }
    v[j + 1] = x;
  }
  return n.isOdd ? v[n ~/ 2] : (v[n ~/ 2 - 1] + v[n ~/ 2]) / 2;
}

int _s16(double v) => (v.clamp(-1.0, 1.0) * 32767).round();
