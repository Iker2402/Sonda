import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sonda/services/spectrum.dart';

void main() {
  test('loudness of a half-scale tone is about -9 dB', () {
    const sr = 22050;
    final n = sr * 4;
    final pcm = Int16List(n);
    for (var i = 0; i < n; i++) {
      pcm[i] = (sin(2 * pi * 440 * i / sr) * 32767 * 0.5).round();
    }
    final d = analyzePcm(pcm, sampleRate: sr);
    // 0.5 amplitude sine: RMS = 0.354 -> -9.0 dB.
    expect(d.loudnessDb, isNotNull);
    expect(d.loudnessDb!, closeTo(-9.0, 1.0));
    final back = SpectrumData.decode(d.encode())!;
    expect(back.loudnessDb!, closeTo(d.loudnessDb!, 0.01));
  });

  test('silence has no loudness', () {
    final d = analyzePcm(Int16List(22050 * 2), sampleRate: 22050);
    expect(d.loudnessDb, isNull);
    expect(SpectrumData.decode(d.encode())!.loudnessDb, isNull);
  });

  test(
    'a 440 Hz tone lights the right band and round-trips through encode',
    () {
      const sr = 22050;
      final samples = Int16List(sr * 2); // 2 seconds
      for (var i = 0; i < samples.length; i++) {
        samples[i] = (sin(2 * pi * 440 * i / sr) * 20000).round();
      }
      final spec = analyzePcm(samples, sampleRate: sr, fps: 25, bands: 24);
      expect(spec.frameCount, 50);
      final out = Float32List(24);
      spec.bandsAt(const Duration(seconds: 1), out);
      // Band edges are log-spaced 40 Hz..11025 Hz: 440 Hz falls in band ~10.
      var best = 0;
      for (var b = 1; b < 24; b++) {
        if (out[b] > out[best]) best = b;
      }
      expect(best, inInclusiveRange(9, 11));
      expect(out[best], greaterThan(0.9));
      expect(out[23], lessThan(0.3));
      expect(spec.levelAt(const Duration(seconds: 1)), greaterThan(0.9));

      final again = SpectrumData.decode(spec.encode())!;
      expect(again.frameCount, spec.frameCount);
      final out2 = Float32List(24);
      again.bandsAt(const Duration(seconds: 1), out2);
      expect(out2, out);
      // Outside the song: silence.
      again.bandsAt(const Duration(seconds: 10), out2);
      expect(out2.every((v) => v == 0), isTrue);
    },
  );

  group('where the music really starts and ends (smart crossfade)', () {
    // 25 frames a second, 2 bands + the level of each frame (0..255).
    SpectrumData song(List<int> levels) {
      final frames = Uint8List(levels.length * 3);
      for (var i = 0; i < levels.length; i++) {
        frames[i * 3 + 2] = levels[i];
      }
      return SpectrumData.fromFrames(fps: 25, bands: 2, frames: frames);
    }

    test('a song that plays to the end has no early end', () {
      final d = song(List.filled(25 * 30, 180));
      expect(d.musicalEnd, isNull);
      expect(d.musicalStart, isNull);
    });

    test('a long silent tail ends where the music does', () {
      // 25 s of music, then 6 s of silence (a hidden track after it...).
      final d = song([...List.filled(25 * 25, 180), ...List.filled(25 * 6, 2)]);
      expect(d.musicalEnd!.inMilliseconds, closeTo(25300, 80));
    });

    test('a silent start is skipped, a short one is not', () {
      final late = song([
        ...List.filled(25 * 2, 0),
        ...List.filled(25 * 30, 180),
      ]);
      expect(late.musicalStart!.inMilliseconds, closeTo(1850, 80));
      final soon = song([...List.filled(5, 0), ...List.filled(25 * 30, 180)]);
      expect(soon.musicalStart, isNull);
    });
  });
}
